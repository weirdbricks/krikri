#!/usr/bin/env crystal

require "big"
require "json"
require "socket"
require "../src/krikri/base_plugin"
require "../src/krikri/python_re_error"
require "../src/krikri/plugin_helpers/proc_net_tcp"

module Krikri
  # wait_for plugin (ansible.builtin.wait_for) - polls until a port becomes
  # connectable/closed, a file appears/disappears, or a regex is found in a
  # file, gating a later task on readiness.
  #
  # Ansible's wait_for has no check-mode support at all (verified
  # against a ansible-playbook --check run, not assumed - same
  # "remote module (wait_for) does not support check mode" skip text this
  # plugin reuses verbatim) and never reports changed - it only ever waits,
  # never mutates anything.
  #
  # The module has THREE independent poll loops whose wording differs:
  # `state: stopped`/`absent` waits for a condition to STOP holding ("Timeout
  # when waiting for HOST:PORT to stop.", "Timeout when waiting for PATH to be
  # absent." - trailing period included, and a search_regex: cannot rename that
  # message because those loops never look at the pattern), while
  # `started`/`present` waits for it to start holding ("Timeout when waiting
  # for HOST:PORT", "...search string RE in HOST:PORT", "...file PATH",
  # "...search string RE in PATH"). Every loop tests its deadline BEFORE the
  # first probe (Python's `while now < end`), so `timeout: 0` reports the
  # timeout without ever probing a condition that already holds.
  #
  # A path that cannot be stat'ed for any reason other than "not there yet"
  # fails immediately with "Failed to stat PATH, STRERROR" (elapsed 0) rather
  # than polling, while a path that stat's fine but cannot be READ (a
  # directory, an ACL-hidden file) is swallowed and polled again - which is
  # why `path: <dir>` with a search_regex: times out with the search-string
  # wording instead of erroring. An unusable search_regex: is compiled before
  # any other check, so it fails straight away with "Invalid regular
  # expression: <python re.error text>" and no elapsed key, whatever else the
  # task asked for.
  #
  # `match_groups`/`match_groupdict` follow Python's MatchObject: groups keep
  # a null for every capture that did not participate, and groupdict carries
  # every named group the pattern declares (null for an unmatched one).
  #
  # state: drained reads /proc/net/tcp AND /proc/net/tcp6 directly, matching
  # Ansible's own `LinuxTCPConnectionInfo` strategy - each table's own hex
  # encoding (byte-reversed words, a plain 4-digit hex port, and a
  # two-digit connection-state code) was verified against this machine's own
  # real /proc output, and the state-code mapping against the Ansible module's
  # own source, not assumed. `host:`/`exclude_hosts:` go through getaddrinfo
  # first (so a hostname, an IPv6 literal, and the IPv4-mapped IPv6 form of
  # every resolved v4 address all match, as Ansible's `_convert_host_to_ip`
  # does), `active_connection_states:` defaults to
  # ESTABLISHED/FIN_WAIT1/FIN_WAIT2/SYN_RECV/SYN_SENT/TIME_WAIT, and a
  # wildcard local address only counts when `host:` is itself the wildcard
  # (Ansible's `match_all_ips` test). An unusable `host:` is an uncaught
  # socket.gaierror in Ansible - a module crash carrying the resolver's own
  # strerror - which this plugin reproduces.
  #
  # `search_regex` also works against an open socket, not just a file -
  # verified against observed behavior:
  # connects, then reads (accumulating bytes) until the regex matches,
  # the connection closes, or the poll iteration's own remaining timeout
  # budget passes - see `#read_port_search`'s own doc comment for the
  # exact behavior matched (and the one simplification: a single read
  # loop per connection attempt bounded by the overall deadline, rather
  # than replicating Ansible's own `select()`-based remaining-time
  # tracking byte-for-byte - functionally equivalent, reconnects via the
  # same outer poll/sleep loop on any timeout/disconnect either way).
  class WaitForPlugin < BasePlugin
    # Raised when the task's search_regex: does not compile, carrying the
    # Python re.error wording Ansible's fail_json prints.
    private class InvalidSearchRegex < Exception
    end

    # wait_for.py's own runtime checks, in its order, all failing with
    # elapsed=0 (main(), before any waiting).
    VALID_CONNECTION_STATES = %w[ESTABLISHED SYN_SENT SYN_RECV FIN_WAIT1 FIN_WAIT2 TIME_WAIT]

    def execute : PluginResult
      if true?(@params["_ansible_check_mode"]?)
        # Ansible's registered wait_for check-mode skip runs skipped, msg,
        # failed, changed (live-verified vs 2.19.11 via `{{ r | to_json }}`;
        # basic.py's module-side skip goes through exit_json with no
        # changed, and the task executor backfills failed, changed at the
        # tail - so the wire omits changed (omit_changed) and
        # normalize_module_result appends the same tail on register).
        # The skip text quotes the spelling the TASK wrote - real builds it
        # from self._task.action - so `ansible.builtin.wait_for:` reports the
        # FQCN while a bare `wait_for:` reports the short name (live-verified
        # against ansible-playbook 2.21.6 with both spellings). _module_name
        # cannot serve: dispatch stores the RESOLVED name there.
        invoked = @params["_ansible_action_name"]? || @params["_module_name"]? || "wait_for"
        return PluginResult.new(changed: false, failed: false, msg: "remote module (#{invoked}) does not support check mode", skipped: true,
          omit_changed: true, key_order: ["skipped", "msg"])
      end

      prepared = prepared_request
      return prepared if prepared.is_a?(PluginResult)

      port, path, state, compiled = prepared
      delay = decimal_int(@params["delay"]? || "0", 0)
      timeout = decimal_int(@params["timeout"]? || "300", 300)
      # Ansible budgets the delay inside the timeout: it sets end = start +
      # timeout before sleeping the delay, so with delay:2 + timeout:3 the
      # wait gives up (elapsed=3) when the 3s are up, not 5s
      started = Time.instant
      sleep(delay.seconds) if delay > 0

      return bare_sleep_result(timeout, started) if bare_sleep?(port, path, state)

      case state
      when "absent", "stopped" then poll_stop_condition(port, path, timeout, started)
      when "drained"           then poll_drained(port, timeout, started)
      else                          poll_start_condition(port, path, timeout, started, compiled)
      end
    end

    # AnsibleModule's type='int' conversion runs through Decimal, so the
    # module sees the Python int for Unicode digits and whitespace (and
    # integral decimal spellings like "3.0") alike.
    private def decimal_int(raw : String, default : Int32) : Int32
      bd = BigDecimal.new(Krikri.python_decimal_text(raw))
      big = bd.to_big_i
      bd == BigDecimal.new(big) ? big.to_i32 : default
    rescue ArgumentError | InvalidBigDecimalException | OverflowError
      default
    end

    # The task's own arguments, or the failure that stops it before any
    # waiting: wait_for.py compiles search_regex BEFORE it checks a single
    # option, then runs its validation checks in this order.
    private def prepared_request : {Int32?, String?, String, Regex?} | PluginResult
      port = @params["port"]?.try { |raw| decimal_int(raw, 0) }
      # AnsibleModule's type='path' runs os.path.expanduser(os.path.expandvars())
      # before the module sees the value, so a `~` and a `$HOME` spelling
      # resolve the same way - and the resolved text is what the timeout
      # message quotes back.
      path = @params["path"]?.try { |raw| expand_tilde(expand_dollar_vars(raw)) }
      state = @params["state"]? || "started"

      compiled = begin
        compile_search_regex(@params["search_regex"]?)
      rescue e : InvalidSearchRegex
        return invalid_regex_failure(e.message || "")
      end

      if failure = validate(port, path, state)
        return failure
      end

      {port, path, state, compiled}
    end

    # wait_for.py's "used without other conditions it is equivalent of just
    # sleeping" branch - matched against a ansible-playbook run, which does not
    # return early.
    private def bare_sleep?(port : Int32?, path : String?, state : String) : Bool
      port.nil? && path.nil? && state != "drained"
    end

    private def bare_sleep_result(timeout : Int32, started : Time::Instant) : PluginResult
      sleep(timeout.seconds)
      success_result(nil, nil, started)
    end

    private def early_failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg, elapsed: 0)
    end

    private def validate(port : Int32?, path : String?, state : String) : PluginResult?
      return early_failure("port and path parameter can not both be passed to wait_for") if port && path
      return early_failure("state=stopped should only be used for checking a port in the wait_for module") if path && state == "stopped"
      return early_failure("state=drained should only be used for checking a port in the wait_for module") if path && state == "drained"
      if list_param("exclude_hosts") && state != "drained"
        return early_failure("exclude_hosts should only be with state=drained")
      end
      if states = list_param("active_connection_states")
        states.each do |candidate|
          return early_failure("unknown active_connection_state (#{candidate}) defined") unless VALID_CONNECTION_STATES.includes?(candidate)
        end
      end

      if failure = validate_drained(port, state)
        return failure
      end

      nil
    end

    # Ansible's own type='list' coercion of a task arg: a YAML list arrives as
    # a native container (krikri hands the plugin its JSON text), a string is
    # split on commas with NO trimming - so `'ESTABLISHED, BOGUS'` reports the
    # offending member as ` BOGUS`, exactly as Ansible does. An absent or
    # explicitly null option is nil, because wait_for's two list options are
    # both tested with `is not None` rather than for emptiness (an EMPTY list
    # is given, and `active_connection_states: []` is a valid task).
    private def list_param(key : String) : Array(String)?
      return nil if !@params.has_key?(key) || explicit_null_param?(key)

      if native = non_string_param(key)
        if members = native.as_a?
          return members.map { |member| member.as_s? || member.to_s }
        end
      end
      raw = @params[key]
      # A literal (or whole-span templated) empty container, and a list with
      # container members, ride the wire as its JSON text so it stays
      # distinguishable from one empty member - the parser's own convention
      # for every plugin (see parse_module_params). Decoding it keeps
      # `active_connection_states: []` an empty list, which Ansible accepts
      # (nothing counts as active), instead of one bogus member named "[]".
      parsed = begin
        raw.starts_with?('[') ? JSON.parse(raw).as_a? : nil
      rescue JSON::ParseException
        nil
      end
      return parsed.map { |member| member.as_s? || member.to_s } if parsed

      raw.split(',')
    end

    # state=drained is the only mode that reads /proc/net/tcp{,6};
    # exclude_hosts belongs to it alone.
    private def validate_drained(port : Int32?, state : String) : PluginResult?
      if state == "drained"
        unless port
          # Ansible does not validate this at all: its TCPConnectionInfo
          # formats the port with "%0.4X" % int(port), so a drained: task with
          # no port: makes int(None) raise TypeError, which AnsibleModule's
          # top-level handler reports as a module crash (live-verified vs
          # 2.21.6 - the registered result's msg is that handler's brief).
          return PluginResult.module_crash("int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
        end
        # Ansible resolves host: and every exclude_hosts: member with
        # getaddrinfo inside TCPConnectionInfo, so an unusable name is an
        # uncaught socket.gaierror - a module crash with the resolver's own
        # strerror, not a validation message.
        ([@params["host"]? || "127.0.0.1"] + (list_param("exclude_hosts") || [] of String)).each do |name|
          if failure = resolve_failure(name)
            return failure
          end
        end
      end

      nil
    end

    # The crash Ansible reports when host: (or an exclude_hosts: member) does
    # not resolve.
    private def resolve_failure(host : String) : PluginResult?
      PluginHelpers::ProcNetTcp.host_addresses(host)
      nil
    rescue e : Socket::Addrinfo::Error
      PluginResult.module_crash(PluginHelpers::ProcNetTcp.resolution_failure(e))
    end

    # The `state: absent` / `state: stopped` loop: an existing path (or a
    # connectable port) keeps it polling, and the deadline is tested first.
    private def poll_stop_condition(port : Int32?, path : String?, timeout : Int32, started : Time::Instant) : PluginResult
      deadline = started + timeout.seconds
      while Time.instant < deadline
        return success_result(path, nil, started) if stop_condition_met?(port, path)
        sleep(sleep_interval)
      end

      timeout_failure(port, path, started)
    end

    # os.access(F_OK) for a path (which never raises: an unsearchable parent
    # reads as "gone"), and for a port a connect attempt capped only by
    # connect_timeout: - Ansible's stop branch does not shrink it to the time
    # left the way the start branch does.
    private def stop_condition_met?(port : Int32?, path : String?) : Bool
      if path
        !File.exists?(path)
      elsif target = port
        # The stop condition is "not connectable", so a successful connect
        # means the port is still up and the poll keeps going.
        !port_open?(target, decimal_int(@params["connect_timeout"]? || "5", 5).seconds)
      else
        false
      end
    end

    # The `state: started` / `state: present` loop.
    private def poll_start_condition(port : Int32?, path : String?, timeout : Int32,
                                     started : Time::Instant, compiled : Regex?) : PluginResult
      deadline = started + timeout.seconds
      while Time.instant < deadline
        if result = start_condition_result(port, path, deadline, started, compiled)
          return result
        end
        sleep(sleep_interval)
      end

      timeout_failure(port, path, started)
    end

    # One probe of the start condition: the result to return when it is met
    # (or when the probe failed terminally - a path whose stat failed for a
    # reason other than "not there yet"), nil to keep polling.
    private def start_condition_result(port : Int32?, path : String?, deadline : Time::Instant,
                                       started : Time::Instant, compiled : Regex?) : PluginResult?
      if path
        present, stat_error = stat_path(path)
        return stat_failure(path, stat_error, started) if stat_error
        return nil unless present
        return success_result(path, nil, started) unless compiled

        if match = file_search(path, compiled)
          success_result(path, match, started)
        end
      elsif target = port
        # With a pattern, ONE connect serves both the probe and the read -
        # Ansible opens the socket once and reads from it. A separate probe
        # connection would break against a server that only accepts one
        # connection at a time (and doubles the connection count either way).
        if compiled
          if read_port_search(target, compiled, deadline)
            # Ansible's socket branch only records `matched`; it never fills
            # match_groups/match_groupdict (which the file branch alone sets),
            # so a socket hit reports the empty pair even when the pattern has
            # captures.
            return success_result(nil, nil, started)
          end
        else
          return success_result(nil, nil, started) if port_open?(target, connect_timeout_for(deadline))
        end
        nil
      end
    end

    # os.stat, telling "not there yet" (keep polling) apart from every other
    # errno, which Ansible fails the task on immediately:
    # "Failed to stat %s, %s" % (path, e.strerror).
    private def stat_path(path : String) : {Bool, String?}
      File.info(path)
      {true, nil}
    rescue e : File::Error
      errno = e.os_error
      return {false, nil} if errno == Errno::ENOENT

      {false, errno.try(&.message) || e.message || "Unknown error"}
    end

    # Ansible mmap's the file (falling back to read()) and matches the raw
    # bytes; any read failure - a directory, a permission the process does not
    # have - is swallowed and the poll just tries again, which is why
    # `path: <dir>` with a search_regex: times out rather than erroring.
    private def file_search(path : String, regex : Regex) : Regex::MatchData?
      regex.match(File.read(path))
    rescue
      nil
    end

    # Polls /proc/net/tcp{,6} until no active connection matches host:/port:
    # (see PluginHelpers::ProcNetTcp's own class doc for the exact matching
    # rules and the address encodings).
    private def poll_drained(port : Int32?, timeout : Int32, started : Time::Instant) : PluginResult
      target = port || 0
      host = @params["host"]? || "127.0.0.1"
      host_addresses = PluginHelpers::ProcNetTcp.host_addresses(host)
      port_hex = PluginHelpers::ProcNetTcp.port_to_hex(target)
      active_states = list_param("active_connection_states") || PluginHelpers::ProcNetTcp::DEFAULT_ACTIVE_STATES
      exclude_addresses = (list_param("exclude_hosts") || [] of String).flat_map do |excluded|
        PluginHelpers::ProcNetTcp.host_addresses(excluded)
      end
      deadline = started + timeout.seconds

      while Time.instant < deadline
        connections = drained_connections
        active = PluginHelpers::ProcNetTcp.count_active(
          connections, host_addresses, port_hex, active_states, exclude_addresses)
        return success_result(nil, nil, started) if active == 0

        sleep(sleep_interval)
      end

      PluginResult.new(
        changed: false, failed: true,
        msg: @params["msg"]? || "Timeout when waiting for #{host}:#{target} to drain",
        elapsed: (Time.instant - started).total_seconds.to_i,
        # Ansible's fail_json puts the elapsed kwarg first: elapsed, failed,
        # msg, changed, exception (live-verified against 2.19.11 on the
        # port-timeout path, same kwargs shape here)
        key_order: %w[elapsed failed msg changed exception]
      )
    end

    # Every connection either /proc table currently holds, tagged with the
    # family it came from (a table the kernel does not expose is skipped, as
    # Ansible's own os.path.isfile check does).
    private def drained_connections : Array(PluginHelpers::ProcNetTcp::Connection)
      connections = [] of PluginHelpers::ProcNetTcp::Connection
      PluginHelpers::ProcNetTcp::SOURCE_FILES.each do |family, file|
        next unless File.exists?(file)

        connections.concat(PluginHelpers::ProcNetTcp.parse(File.read(file), family))
      end
      connections
    end

    private def sleep_interval : Time::Span
      (@params["sleep"]? || "1").to_i.seconds
    end

    private def timeout_failure(port : Int32?, path : String?, started : Time::Instant) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: @params["msg"]? || timeout_message(port, path),
        elapsed: (Time.instant - started).total_seconds.to_i,
        # Ansible's fail_json puts the elapsed kwarg first: elapsed, failed,
        # msg, changed, exception (live-verified against 2.19.11:
        # "Timeout when waiting for 127.0.0.1:59999")
        key_order: %w[elapsed failed msg changed exception]
      )
    end

    private def success_result(path : String?, match : Regex::MatchData?, started : Time::Instant) : PluginResult
      # Ansible's registered wait_for success runs state, port, search_regex,
      # match_groups, match_groupdict, path, elapsed, then (for an
      # existing path) add_path_info's uid/gid/owner/group/mode/size, and
      # ends failed, changed - wait_for.py's exit_json passes no changed
      # and the task executor backfills failed, changed at the tail
      # (live-verified vs 2.19.11 via `{{ r | to_json }}` for the file,
      # port, timeout-only and state=absent variants; the timeout-only
      # one carries path: null and no stat block; the same order list
      # covers all of them since absent keys are skipped). The wire omits
      # changed (omit_changed) so normalize_module_result appends the
      # same failed, changed tail on register.
      result = PluginResult.new(changed: false, failed: false, msg: "", omit_changed: true, path: path, elapsed: (Time.instant - started).total_seconds.to_i,
        key_order: %w[state port search_regex match_groups match_groupdict path elapsed uid gid owner group mode secontext size])
      result.extra["match_groups"] = JSON::Any.new(match_groups(match))
      result.extra["match_groupdict"] = JSON::Any.new(groupdict(match))
      # wait_for.py's exit_json(state=, port=, search_regex=, ...) echoes these
      # three even when null/default (visible through a registered result).
      result.extra["state"] = JSON::Any.new(@params["state"]?.presence || "started")
      result.extra["port"] = (port_value = @params["port"]?.try(&.to_i64?)) ? JSON::Any.new(port_value) : JSON::Any.new(nil)
      result.extra["search_regex"] = (regex = @params["search_regex"]?) ? JSON::Any.new(regex) : JSON::Any.new(nil)
      # exit_json(path=...) runs add_path_info: an existing path's uid/gid/
      # owner/group/mode/size land in the result and `state` becomes the
      # path's own state ("file"/"directory"), overriding the wait state.
      add_path_info(result, path) if path
      result
    end

    # Python's MatchObject.groups(): every capture in the pattern, in order,
    # with null for a group that did not take part in the match (Crystal's own
    # #to_a keeps those nils, so only the type has to change).
    private def match_groups(match : Regex::MatchData?) : Array(JSON::Any)
      groups = [] of JSON::Any
      match.try(&.to_a[1..].each { |group| groups << JSON::Any.new(group) })
      groups
    end

    # Python's MatchObject.groupdict(): every NAMED group the PATTERN declares,
    # in pattern order, null for one that did not take part. Crystal's Regex
    # exposes a capture by name but not the pattern's name list, so the names
    # come off the pattern itself.
    private def groupdict(match : Regex::MatchData?) : Hash(String, JSON::Any)
      dict = Hash(String, JSON::Any).new
      pattern = @params["search_regex"]?
      return dict unless match && pattern

      named_group_names(pattern).each do |name|
        dict[name] = JSON::Any.new(match.try(&.[name]?))
      end
      dict
    end

    # The `(?P<name>...)` / `(?<name>...)` names a pattern declares, in order.
    # A lookbehind's `(?<=`/`(?<!` is not a name, and nothing inside a
    # character class or behind an escape is a group at all.
    private def named_group_names(pattern : String) : Array(String)
      names = [] of String
      group_open_positions(pattern).each do |open|
        next unless name_start = named_group_name_start(pattern, open)
        next unless finish = pattern.index('>', name_start)

        names << pattern[name_start...finish]
      end
      names
    end

    # Every `(` in *pattern* that opens a group - not one inside a character
    # class or behind an escape.
    private def group_open_positions(pattern : String) : Array(Int32)
      positions = [] of Int32
      in_class = false
      class_start = 0
      i = 0
      while i < pattern.size
        char = pattern.char_at(i)
        if char == '\\'
          i += 2
          next
        end
        if in_class
          in_class = false if char == ']' && i > class_start + 1
        elsif char == '['
          in_class = true
          class_start = i
        elsif char == '('
          positions << i
        end
        i += 1
      end
      positions
    end

    # Where a `(?P<name>` / `(?<name>` group's name starts, or nil for any other
    # group form (a lookbehind's `(?<=`/`(?<!` included).
    private def named_group_name_start(pattern : String, open : Int32) : Int32?
      return nil unless char_at?(pattern, open + 1) == '?'
      return open + 4 if char_at?(pattern, open + 2) == 'P' && char_at?(pattern, open + 3) == '<'

      open + 3 if char_at?(pattern, open + 2) == '<' && !char_at?(pattern, open + 3).in?('=', '!')
    end

    private def char_at?(text : String, index : Int32) : Char?
      text.char_at(index) if index < text.size
    end

    private def timeout_message(port : Int32?, path : String?) : String
      host = @params["host"]? || "127.0.0.1"
      search_regex = @params["search_regex"]?
      # The stop/absent loops report the condition that never stopped holding,
      # and never mention the pattern (they do not look at it).
      if (@params["state"]?.presence || "started").in?("absent", "stopped")
        return port ? "Timeout when waiting for #{host}:#{port} to stop." : "Timeout when waiting for #{path} to be absent."
      end

      if port
        if search_regex
          "Timeout when waiting for search string #{search_regex} in #{host}:#{port}"
        else
          "Timeout when waiting for #{host}:#{port}"
        end
      elsif path
        if search_regex
          "Timeout when waiting for search string #{search_regex} in #{path}"
        else
          "Timeout when waiting for file #{path}"
        end
      else
        "Timeout when waiting for condition"
      end
    end

    # The failure a probe that cannot stat its path at all reports: Ansible
    # quotes the OS's own strerror and the elapsed time it spent, honoring the
    # same msg: override the timeout paths do.
    private def stat_failure(path : String, detail : String, started : Time::Instant) : PluginResult
      PluginResult.new(
        changed: false, failed: true,
        msg: @params["msg"]? || "Failed to stat #{path}, #{detail}",
        elapsed: (Time.instant - started).total_seconds.to_i,
        key_order: %w[elapsed failed msg changed exception]
      )
    end

    # wait_for.py's fail_json(msg="Invalid regular expression: %s" % e) passes
    # no elapsed - the pattern is compiled before its clock starts.
    private def invalid_regex_failure(detail : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Invalid regular expression: #{detail}",
        key_order: %w[failed msg changed exception])
    end

    # wait_for.py compiles the pattern from bytes and matches it against the
    # file's raw mmap (or read) bytes and against raw socket bytes, so data
    # that is not valid UTF-8 still matches - ansible-verified against a
    # binary file holding "kpg" among 0xfe/0xff bytes. A plain Crystal
    # String match raises "UTF-8 error: illegal byte" on it instead, hence
    # MATCH_INVALID_UTF: it splits the subject into valid segments and never
    # lets an invalid byte match (Python's bytes regex can only differ by
    # spanning one, which a literal ASCII pattern cannot do anyway).
    #
    # Ansible also compiles with re.MULTILINE (wait_for.py) - Python's re.M
    # only moves ^/$ to line boundaries; `.` must NOT cross newlines.
    # Crystal's MULTILINE constant implies DOTALL (regex.cr maps it to PCRE
    # MULTILINE | DOTALL), so MULTILINE_ONLY is the Python-equivalent flag.
    #
    # A pattern Python's re would refuse becomes the same "Invalid regular
    # expression: <re.error text>" failure here, translated out of PCRE2's own
    # wording (see Krikri::PythonReError).
    private def compile_search_regex(regex : String?) : Regex?
      return nil unless regex

      Regex.new(regex, Regex::CompileOptions::MULTILINE_ONLY | Regex::CompileOptions::MATCH_INVALID_UTF)
    rescue e : ArgumentError
      raw = e.message || ""
      pattern = regex || ""
      raise InvalidSearchRegex.new(PythonReError.message(pattern, raw) || raw)
    end

    # ansible's wait_for.py caps every connect attempt at
    # min(connect_timeout, ceil(seconds left to the end deadline))
    # (alt_connect_timeout): against a port whose connect only ever
    # times out (a container port not yet published answers nothing, e.g.
    # 0.0.0.0:6379) an attempt launched close to the deadline would
    # otherwise burn its whole connect_timeout and push the reported
    # elapsed past the timeout by that much - krikri reported elapsed
    # 305 for timeout=300 where ansible reported 300.
    # Ceil of a positive remaining is already >= 1, matching ansible's
    # own attempt loop (which only attempts while time remains); an
    # attempt pitching the deadline keeps 1s too.
    private def connect_timeout_for(deadline : Time::Instant) : Time::Span
      cap = (deadline - Time.instant).total_seconds.ceil.to_i.seconds
      cap = 1.second if cap <= Time::Span.zero
      timeout = (@params["connect_timeout"]? || "5").to_i.seconds
      timeout < cap ? timeout : cap
    end

    # search_regex matched against data read from an open socket, not
    # just a file - verified against the Ansible module's
    # observed behavior: connects, then reads (accumulating bytes) until the
    # regex matches, the connection closes, or *deadline* (this poll
    # iteration's own overall timeout budget, not a fresh per-call one)
    # passes - matching Ansible's own single-connection read loop
    # bounded by its own remaining-time budget, not a fixed per-attempt
    # timeout. A connection refused/reset, a read timeout, or a closed
    # connection with no match all fall through to nil - the
    # outer poll loop (already implemented) reconnects and retries after
    # its own sleep: interval, same as Ansible's outer while loop
    # does on any not-yet-satisfied iteration.
    private def read_port_search(port : Int32, regex : Regex, deadline : Time::Instant) : Bool
      host = @params["host"]? || "127.0.0.1"
      connect_timeout = connect_timeout_for(deadline)

      socket = TCPSocket.new(host, port, connect_timeout: connect_timeout)
      begin
        remaining = deadline - Time.instant
        socket.read_timeout = remaining > Time::Span.zero ? remaining : 1.milliseconds

        data = IO::Memory.new
        buf = Bytes.new(4096)
        loop do
          bytes_read = socket.read(buf)
          break false if bytes_read == 0 # server closed, no match

          data.write(buf[0, bytes_read])
          break true if regex.matches?(String.new(data.to_slice))

          break false if Time.instant >= deadline
        end
      ensure
        socket.close rescue nil
      end
    rescue
      false
    end

    private def port_open?(port : Int32, connect_timeout : Time::Span) : Bool
      host = @params["host"]? || "127.0.0.1"

      socket = TCPSocket.new(host, port, connect_timeout: connect_timeout)
      socket.close
      true
    rescue
      false
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::WaitForPlugin.new(config)
plugin.run
