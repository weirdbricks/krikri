#!/usr/bin/env crystal

require "json"
require "socket"
require "../src/krikri/base_plugin"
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
  # state: drained polls /proc/net/tcp (IPv4 only - see
  # PluginHelpers::ProcNetTcp's own class doc for why IPv6 is a scope
  # cut) directly, matching Ansible's own `LinuxTCPConnectionInfo`
  # strategy - the file's own hex encoding (byte-reversed IP octets, a
  # plain 4-digit hex port, and a two-digit connection-state code) was
  # verified against this machine's own real /proc/net/tcp output, and
  # the state-code mapping against the Ansible module's own
  # source, not assumed. `active_connection_states:` (default
  # ESTABLISHED/FIN_WAIT1/FIN_WAIT2/SYN_RECV/SYN_SENT/TIME_WAIT, matching
  # Ansible's own default) and `exclude_hosts:` (IPv4 literals only,
  # same scope cut as `host:` itself - no DNS resolution) are both
  # supported. `host:` must resolve to a literal IPv4 address for
  # `drained:` specifically (this plugin's other states already default
  # `host:` to a literal, so this only matters if a hostname is passed
  # explicitly) - fails clearly rather than silently matching nothing.
  #
  # `search_regex` also works against an open socket, not just a file -
  # verified against observed behavior:
  # connects, then reads (accumulating bytes) until the regex matches,
  # the connection closes, or the poll iteration's own remaining timeout
  # budget passes - see `#check_port_regex`'s own doc comment for the
  # exact behavior matched (and the one simplification: a single read
  # loop per connection attempt bounded by the overall deadline, rather
  # than replicating Ansible's own `select()`-based remaining-time
  # tracking byte-for-byte - functionally equivalent, reconnects via the
  # same outer poll/sleep loop on any timeout/disconnect either way).
  class WaitForPlugin < BasePlugin
    def execute : PluginResult
      if true?(@params["_ansible_check_mode"]?)
        # Ansible's registered wait_for check-mode skip runs skipped, msg,
        # failed, changed (live-verified vs 2.19.11 via `{{ r | to_json }}`;
        # basic.py's module-side skip goes through exit_json with no
        # changed, and the task executor backfills failed, changed at the
        # tail - so the wire omits changed (omit_changed) and
        # normalize_module_result appends the same tail on register).
        return PluginResult.new(changed: false, failed: false, msg: "remote module (wait_for) does not support check mode", skipped: true,
          omit_changed: true, key_order: ["skipped", "msg"])
      end

      port = @params["port"]?.try(&.to_i)
      path = @params["path"]?.try { |raw| expand_tilde(raw) }
      state = @params["state"]? || "started"
      if error = validate(port, path, state)
        return error
      end

      delay = (@params["delay"]? || "0").to_i
      timeout = (@params["timeout"]? || "300").to_i
      started = Time.instant
      sleep(delay.seconds) if delay > 0

      if result = try_drained(port, state, timeout, started)
        return result
      end

      # With no port/path given, wait_for is just a plain sleep for the
      # full timeout - matches Ansible's own documented behavior
      # ("used without other conditions it is equivalent of just
      # sleeping"), verified against a ansible-playbook run (it does
      # not return early).
      if port.nil? && path.nil?
        sleep(timeout.seconds)
        return success_result(nil, nil, started)
      end

      poll_until_satisfied(port, path, timeout, started)
    end

    # Returns nil (fall through to the ordinary port/path polling below)
    # unless state: is drained - #validate already confirmed a drained:
    # request has both a port: and a host: that resolves to a literal
    # IPv4 address, but re-checking here (rather than asserting with
    # `not_nil!`) keeps the compiler's own narrowing doing the work
    # instead. Split out of #execute to keep its own branch count down
    # (ameba's cyclomatic-complexity budget).
    private def try_drained(port : Int32?, state : String, timeout : Int32, started : Time::Instant) : PluginResult?
      return nil unless state == "drained"
      return nil unless (drained_port = port) && (host_hex = PluginHelpers::ProcNetTcp.ipv4_to_hex(@params["host"]? || "127.0.0.1"))

      poll_drained(drained_port, host_hex, timeout, started)
    end

    # wait_for.py's own runtime checks, in its order, all failing with
    # elapsed=0 (main(), before any waiting).
    VALID_CONNECTION_STATES = %w[ESTABLISHED SYN_SENT SYN_RECV FIN_WAIT1 FIN_WAIT2 TIME_WAIT]

    private def early_failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg, elapsed: 0)
    end

    private def validate(port : Int32?, path : String?, state : String) : PluginResult?
      return early_failure("port and path parameter can not both be passed to wait_for") if port && path
      return early_failure("state=stopped should only be used for checking a port in the wait_for module") if path && state == "stopped"
      return early_failure("state=drained should only be used for checking a port in the wait_for module") if path && state == "drained"
      return early_failure("exclude_hosts should only be with state=drained") if @params["exclude_hosts"]? && state != "drained"
      if raw_states = @params["active_connection_states"]?
        raw_states.split(',').map(&.strip).each do |candidate|
          return early_failure("unknown active_connection_state (#{candidate}) defined") unless VALID_CONNECTION_STATES.includes?(candidate)
        end
      end

      if failure = validate_drained(port, state)
        return failure
      end

      nil
    end

    # state=drained is the only mode that polls /proc/net/tcp, and it
    # needs a literal IPv4 port:/host: pair; exclude_hosts belongs to it
    # alone.
    private def validate_drained(port : Int32?, state : String) : PluginResult?
      if state == "drained"
        unless port
          return PluginResult.new(changed: false, failed: true, msg: "state: drained should only be used for checking a port in the wait_for module")
        end
        unless PluginHelpers::ProcNetTcp.ipv4_to_hex(@params["host"]? || "127.0.0.1")
          return PluginResult.new(changed: false, failed: true, msg: "state: drained only supports a literal IPv4 host:")
        end
      elsif @params["exclude_hosts"]?
        return PluginResult.new(changed: false, failed: true, msg: "exclude_hosts should only be with state=drained")
      end

      nil
    end

    # Polls /proc/net/tcp until no active connection matches host:/port:
    # (see PluginHelpers::ProcNetTcp's own class doc for the exact
    # matching rules and IPv4-only scope).
    private def poll_drained(port : Int32, host_hex : String, timeout : Int32, started : Time::Instant) : PluginResult
      host = @params["host"]? || "127.0.0.1"
      port_hex = PluginHelpers::ProcNetTcp.port_to_hex(port)
      active_states = @params["active_connection_states"]?.try { |raw| raw.split(',').map(&.strip) } || PluginHelpers::ProcNetTcp::DEFAULT_ACTIVE_STATES
      exclude_hexes = @params["exclude_hosts"]?.try { |raw| raw.split(',').map(&.strip).compact_map { |excluded| PluginHelpers::ProcNetTcp.ipv4_to_hex(excluded) } } || [] of String
      sleep_interval = (@params["sleep"]? || "1").to_i.seconds
      # Ansible budgets the delay inside the timeout: wait_for.py sets
      # end = start + timeout before sleeping the delay, so with delay:2 +
      # timeout:3 it still gives up (elapsed=3) when the 3s are up, not 5s
      deadline = started + timeout.seconds

      loop do
        connections = PluginHelpers::ProcNetTcp.parse(read_proc_net_tcp)
        active = PluginHelpers::ProcNetTcp.count_active(connections, host_hex, port_hex, active_states, exclude_hexes)
        return success_result(nil, nil, started) if active == 0

        break if Time.instant >= deadline
        sleep(sleep_interval)
      end

      PluginResult.new(
        changed: false, failed: true,
        msg: @params["msg"]? || "Timeout when waiting for #{host}:#{port} to drain",
        elapsed: (Time.instant - started).total_seconds.to_i,
        # Ansible's fail_json puts the elapsed kwarg first: elapsed, failed,
        # msg, changed, exception (live-verified against 2.19.11 on the
        # port-timeout path, same kwargs shape here)
        key_order: %w[elapsed failed msg changed exception]
      )
    end

    private def read_proc_net_tcp : String
      File.exists?("/proc/net/tcp") ? File.read("/proc/net/tcp") : ""
    end

    private def poll_until_satisfied(port : Int32?, path : String?, timeout : Int32, started : Time::Instant) : PluginResult
      up = (@params["state"]? || "started").in?("started", "present")
      sleep_interval = (@params["sleep"]? || "1").to_i.seconds
      # Same budget as wait_for.py: the delay is spent inside the timeout,
      # so a delay+timeout wait still fails at elapsed=timeout
      deadline = started + timeout.seconds

      loop do
        satisfied, match = check_condition(port, path, up, deadline)
        return success_result(path, match, started) if satisfied

        break if Time.instant >= deadline
        sleep(sleep_interval)
      end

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
      groups = match.try(&.to_a[1..].compact.map { |group| JSON::Any.new(group) }) || [] of JSON::Any
      result.extra["match_groups"] = JSON::Any.new(groups)
      result.extra["match_groupdict"] = JSON::Any.new(Hash(String, JSON::Any).new)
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

    private def timeout_message(port : Int32?, path : String?) : String
      if port
        host = @params["host"]? || "127.0.0.1"
        if regex = @params["search_regex"]?
          "Timeout when waiting for search string #{regex} in #{host}:#{port}"
        else
          "Timeout when waiting for #{host}:#{port}"
        end
      elsif path
        if regex = @params["search_regex"]?
          "Timeout when waiting for search string #{regex} in #{path}"
        else
          "Timeout when waiting for file #{path}"
        end
      else
        "Timeout when waiting for condition"
      end
    end

    # Returns {satisfied, match} - match is only ever set for a successful
    # search_regex hit (used to populate match_groups/mch_groupdict).
    # Only called with a port or a path - the no-condition "just sleep"
    # case is handled directly in execute before this is ever reached.
    private def check_condition(port : Int32?, path : String?, up : Bool, deadline : Time::Instant) : {Bool, Regex::MatchData?}
      if port
        if up && (regex = @params["search_regex"]?)
          check_port_regex(port, regex, deadline)
        else
          {port_connectable?(port, deadline) == up, nil}
        end
      elsif path
        check_path(path, up)
      else
        raise "unreachable"
      end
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
    # connection with no match all fall through to {false, nil} - the
    # outer poll loop (already implemented) reconnects and retries after
    # its own sleep: interval, same as Ansible's outer while loop
    # does on any not-yet-satisfied iteration.
    private def check_port_regex(port : Int32, regex : String, deadline : Time::Instant) : {Bool, Regex::MatchData?}
      host = @params["host"]? || "127.0.0.1"
      connect_timeout = connect_timeout_for(deadline)
      compiled = compile_search_regex(regex)

      socket = TCPSocket.new(host, port, connect_timeout: connect_timeout)
      begin
        remaining = deadline - Time.instant
        socket.read_timeout = remaining > Time::Span.zero ? remaining : 1.milliseconds

        data = IO::Memory.new
        buf = Bytes.new(4096)
        loop do
          bytes_read = socket.read(buf)
          break {false, nil} if bytes_read == 0 # server closed, no match

          data.write(buf[0, bytes_read])
          if match = compiled.match(String.new(data.to_slice))
            break {true, match}
          end

          break {false, nil} if Time.instant >= deadline
        end
      ensure
        socket.close rescue nil
      end
    rescue
      {false, nil}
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
    private def compile_search_regex(regex : String) : Regex
      Regex.new(regex, Regex::CompileOptions::MULTILINE_ONLY | Regex::CompileOptions::MATCH_INVALID_UTF)
    end

    private def port_connectable?(port : Int32, deadline : Time::Instant) : Bool
      host = @params["host"]? || "127.0.0.1"
      connect_timeout = connect_timeout_for(deadline)

      socket = TCPSocket.new(host, port, connect_timeout: connect_timeout)
      socket.close
      true
    rescue
      false
    end

    private def check_path(path : String, up : Bool) : {Bool, Regex::MatchData?}
      exists = File.exists?(path)

      if regex = @params["search_regex"]?
        return {false, nil} unless up # search_regex only makes sense for present/started
        return {false, nil} unless exists

        match = compile_search_regex(regex).match(File.read(path))
        {!match.nil?, match}
      else
        {exists == up, nil}
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::WaitForPlugin.new(config)
plugin.run
