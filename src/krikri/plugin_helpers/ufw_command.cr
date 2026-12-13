require "../shell"

module Krikri
  module PluginHelpers
    # UfwCommand - pure logic for building the `ufw` command line for a
    # rule/state/default/logging change. No I/O here - the plugin itself
    # runs the resulting command and interprets its output.
    #
    # Rule command shape verified against community.general's actual
    # ufw.py source (the "long format" documented directly in its own
    # comment): `ufw [route] [delete | insert NUM] allow|deny|reject|limit
    # [in|out on INTERFACE] [log] [from ADDRESS [port PORT]]
    # [to ADDRESS [port PORT]] [proto protocol] [app application]
    # [comment COMMENT]`.
    module UfwCommand
      # Real ufw.py runs every command except the `ufw status numbered`
      # position probe through its execute() helper, which passes
      # environ_update={"LANG": "C"} (community.general 12.5.0: LANG only;
      # later releases add LANGUAGE/LC_ALL). ufw is a translated program, so
      # on a target whose locale is not English real still reads English
      # `Status: active` / `Skipping ...` / `Default: ...` lines - the ones
      # its own regexes are written for - while an unpinned invocation gets
      # the translated text and every match (and with it `changed`) flips.
      # The recorded `commands:` string stays BARE, exactly as real records
      # it; only the process environment differs.
      LOCALE_ENV = "LANG=C "

      def self.state_command(state : String) : String?
        case state
        when "enabled"  then "ufw -f enable"
        when "disabled" then "ufw -f disable"
        when "reloaded" then "ufw -f reload"
        when "reset"    then "ufw -f reset"
        end
      end

      def self.logging_command(value : String) : String
        "ufw logging #{value}"
      end

      def self.default_command(value : String, direction : String?) : String
        parts = ["ufw", "default", value]
        parts << direction if direction
        parts.join(" ")
      end

      # params keys read: route, delete, insert, rule, direction,
      # interface, interface_in, interface_out, log, from_ip, from_port,
      # to_ip, to_port, proto, name, comment. `dry_run` inserts ufw's own
      # `--dry-run` flag right after the binary name, matching its real
      # position in the "long format" (`ufw [--dry-run] [route] ...`).
      #
      # `raw: true` leaves ip/port/interface/insert values unquoted - the
      # string real ufw.py records in `commands:` and then shlex.splits
      # before running it, so a value with spaces or quotes (a whole list
      # templated into `port:`) becomes several arguments there, not one.
      def self.rule_command(params : Hash(String, String), dry_run : Bool = false, raw : Bool = false) : String
        parts = ["ufw"]
        parts << "--dry-run" if dry_run
        parts << "route" if truthy?(params["route"]?)
        parts << "delete" if truthy?(params["delete"]?)

        if insert = params["insert"]?
          parts << "insert #{q(insert, raw)}" unless truthy?(params["delete"]?)
        end

        parts << params["rule"].to_s
        # Truthiness, not presence - see #append_interface.
        if (direction = params["direction"]?) && !direction.empty?
          parts << direction
        end
        append_interface(parts, params, raw)
        parts << "log" if truthy?(params["log"]?)
        append_endpoints(parts, params, raw)
        # Ansible checks these with `if p['proto']:`-style TRUTHINESS,
        # not presence: Oefenweb.ufw (round 196) maps missing item keys
        # via `default('')`, so the params carry empty STRINGS - appending
        # "port "/"proto "/"app ''" for those produced malformed commands
        # ("ERROR: Wrong number of arguments") where Ansible skipped
        # the clause entirely.
        append_trailing_clauses(parts, params)

        parts.join(" ")
      end

      private def self.append_trailing_clauses(parts : Array(String), params : Hash(String, String)) : Nil
        parts << "proto #{params["proto"]}" if (v = params["proto"]?) && !v.empty?
        parts << "app #{Shell.single_quote(params["name"])}" if (v = params["name"]?) && !v.empty?
        parts << "comment #{Shell.single_quote(params["comment"])}" if (v = params["comment"]?) && !v.empty?
      end

      # from_ip/from_port/to_ip/to_port are four independent appends in
      # Ansible's source (a plain list of (key, template) pairs each
      # checked on their own), not two ip+port pairs - a port given
      # without its matching ip still gets appended alone. Crucially,
      # from_ip/to_ip default to `'any'` in Ansible's argument spec
      # (`from_ip=dict(..., default='any', ...)`), not unset/None - so
      # "from any"/"to any" is *always* emitted, even when the task only
      # gave a bare `to_port:`/`from_port:` with no ip at all. Omitting it
      # in that case (as this used to) produces a bare `ufw allow out
      # port 22 ...` that real `ufw` itself rejects with "ERROR: Need
      # 'to' or 'from' clause" - found running konstruktoid-hardening's
      # "Allow outgoing specified ports" task, which does exactly this.
      private def self.q(value : String, raw : Bool) : String
        raw ? value : Shell.quote_if_needed(value)
      end

      private def self.append_endpoints(parts : Array(String), params : Hash(String, String), raw : Bool) : Nil
        # from_ip/to_ip are ALWAYS emitted (Ansible's own argument
        # defaults are 'any', so "from any"/"to any" appear even for a
        # bare port rule - omitting them makes real ufw reject the
        # command with "Need 'to' or 'from' clause"). The PORTS are
        # truthiness-gated: empty strings coming from a role's
        # `default('')` mapping (Oefenweb.ufw, round 196) must not emit
        # a dangling "port " clause ("ERROR: Wrong number of arguments").
        # from_ip/to_ip carry an arg-spec default of 'any', so an ABSENT
        # key still emits "from any"/"to any" - without it real ufw
        # rejects a bare port rule with "Need 'to' or 'from' clause"
        # (konstruktoid-hardening's outgoing-ports task). A key that is
        # PRESENT but empty is a different case and skips its clause,
        # like every other one: Ansible gates on the value's
        # truthiness, and a role's own `default('')` mapping produces
        # exactly that.
        parts << "from #{q(params.has_key?("from_ip") ? params["from_ip"] : "any", raw)}" if !params.has_key?("from_ip") || present?(params, "from_ip")
        parts << "port #{q(params["from_port"], raw)}" if present?(params, "from_port")
        parts << "to #{q(params.has_key?("to_ip") ? params["to_ip"] : "any", raw)}" if !params.has_key?("to_ip") || present?(params, "to_ip")
        parts << "port #{q(params["to_port"], raw)}" if present?(params, "to_port")
      end

      # Ansible builds its command as a list of [value, template]
      # pairs and keeps only the entries whose VALUE is truthy
      # (`filter(itemgetter(0), cmd)`), so an empty string skips its
      # clause entirely. Two things followed from getting this wrong
      # here, both found running the real Oefenweb.ufw role, which maps
      # every optional key through `default('')`:
      #
      #   - `interface: ""` is present-but-empty, and Crystal's `if`
      #     treats "" as truthy, so this emitted a dangling `on ` and
      #     real ufw rejected the whole command with "ERROR: Wrong
      #     number of arguments" - every rule in the role failed.
      #   - The three interface forms are INDEPENDENT appends in
      #     Ansible, not an if/elsif chain: a task setting both
      #     interface_in and interface_out emits both clauses there and
      #     only the first here.
      private def self.append_interface(parts : Array(String), params : Hash(String, String), raw : Bool) : Nil
        parts << "on #{q(params["interface"], raw)}" if present?(params, "interface")
        parts << "in on #{q(params["interface_in"], raw)}" if present?(params, "interface_in")
        parts << "out on #{q(params["interface_out"], raw)}" if present?(params, "interface_out")
      end

      private def self.present?(params : Hash(String, String), key : String) : Bool
        (value = params[key]?) ? !value.empty? : false
      end

      private def self.truthy?(value : String?) : Bool
        return false unless value
        ["true", "yes", "1", "on"].includes?(value.downcase)
      end

      # Real ufw.py's ufw_version(): parses the first non-empty line of
      # `ufw --version` ("ufw 0.36.2") for major.minor[.rev]; anything
      # else fails the module with Ansible's own fail_json wording
      # ("Failed to get ufw version.").
      def self.version_parses?(output : String) : Bool
        line = output.lines.find { |text| !text.strip.empty? }
        return false unless line
        /^ufw.+(\d+)\.(\d+)(?:\.(\d+))?.*$/.matches?(line)
      end

      # Real ufw.py's check-mode rule decision over `ufw --dry-run ...`
      # output, ported line-for-line (including its inverted-named
      # filter_line_that_not_start_with, which actually KEEPS the lines
      # that start with the pattern - the module's own bug, and the
      # behavior the pre/post tuple diff silently depends on):
      #
      # - when every line of the dry-run output contains "Skipping",
      #   ufw made no change (e.g. "Skipping adding existing rule") -
      #   changed stays false;
      # - otherwise the dry-run output's `### tuple ...` lines are
      #   compared against the pre-probe grep - filtered to lines
      #   containing an ipv4/ipv6 literal when the rule's from/to ip
      #   STARTS with one of that family (Python re.match, i.e. anchored
      #   at the start), compared whole otherwise.
      def self.check_mode_rule_changed?(dry_run_output : String, pre_rules : String, from_ip : String, to_ip : String) : Bool
        lines = splitlines_keepends(dry_run_output)
        skipping = lines.count(&.includes?("Skipping"))
        return false if skipping > 0 && skipping == lines.size

        dry_tuples = lines.select(&.starts_with?("### tuple")).join
        if starts_by_ip?(IPV4_RE, from_ip) || starts_by_ip?(IPV4_RE, to_ip)
          filter_by_ip(IPV4_RE, pre_rules) != filter_by_ip(IPV4_RE, dry_tuples)
        elsif starts_by_ip?(IPV6_RE, from_ip) || starts_by_ip?(IPV6_RE, to_ip)
          filter_by_ip(IPV6_RE, pre_rules) != filter_by_ip(IPV6_RE, dry_tuples)
        else
          pre_rules != dry_tuples
        end
      end

      # Python str.splitlines(keepends=True) over \n-separated text
      # (ufw/grep output): a trailing newline terminates a line, a final
      # chunk without one is still a line, and "" has no lines.
      def self.splitlines_keepends(s : String) : Array(String)
        return [] of String if s.empty?
        parts = s.split('\n')
        last = parts.pop
        lines = parts.map &.+("\n")
        lines << last unless last.empty?
        lines
      end

      private IPV4_RE = /((25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9])\.){3,3}(25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9])/
      private IPV6_RE = /(([0-9a-fA-F]{1,4}:){7,7}[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,7}:|([0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|([0-9a-fA-F]{1,4}:){1,5}(:[0-9a-fA-F]{1,4}){1,2}|([0-9a-fA-F]{1,4}:){1,4}(:[0-9a-fA-F]{1,4}){1,3}|([0-9a-fA-F]{1,4}:){1,3}(:[0-9a-fA-F]{1,4}){1,4}|([0-9a-fA-F]{1,4}:){1,2}(:[0-9a-fA-F]{1,4}){1,5}|[0-9a-fA-F]{1,4}:((:[0-9a-fA-F]{1,4}){1,6})|:((:[0-9a-fA-F]{1,4}){1,7}|:)|fe80:(:[0-9a-fA-F]{0,4}){0,4}%[0-9a-zA-Z]{1,}|::(ffff(:0{1,4}){0,1}:){0,1}((25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9])\.){3,3}(25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9])|([0-9a-fA-F]{1,4}:){1,4}:((25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9])\.){3,3}(25[0-5]|(2[0-4]|1{0,1}[0-9]){0,1}[0-9]))/

      # Python re.match semantics - anchored at the START of the string
      # (Crystal's Regex#match is unanchored search).
      private def self.starts_by_ip?(regex : Regex, ip : String) : Bool
        /^#{regex.source}/.matches?(ip)
      end

      # Python filter_line_that_match_func(search, content): keep the
      # keepends lines the regex finds ANYWHERE in.
      private def self.filter_by_ip(regex : Regex, content : String) : String
        splitlines_keepends(content).select { |line| regex.matches?(line) }.join
      end

      # Real ufw.py's execute() fails with `module.fail_json(msg=err or
      # out, commands=cmds)` - stderr wins, stdout is the fallback when
      # the failing command wrote nothing to stderr. Every ufw
      # invocation (pre/post status probes, the state/rule command
      # itself) goes through that helper, so this is the failure
      # message Ansible shows whenever the ufw CLI exits non-zero
      # - e.g. a container without CAP_NET_ADMIN, where even `ufw
      # status verbose` dies with iptables' "Permission denied (you
      # must be root)". This engine used to read only the probes'
      # stdout and ignore their exit codes entirely, turning that exact
      # situation into a false "Rules updated" success.
      def self.exec_failure_msg(stdout : String, stderr : String) : String
        stderr.empty? ? stdout : stderr
      end

      # Resolves `insert:`/`insert_relative_to:` into the actual absolute
      # `ufw insert NUM` position, given `ufw status numbered`'s own
      # output. `zero` (the default) is a pure passthrough - the caller
      # only needs this for the other four values. Algorithm (including
      # the "no ipv4/ipv6 rules yet" fallback positions and the
      # insert-past-the-end-means-no-insert-flag-at-all case) copied
      # field-for-field from community.general's actual ufw.py source,
      # not derived from the docs' prose - it's the one piece of this
      # plugin dense enough that reproducing it from the English
      # description alone would very likely have drifted from the real
      # rule-number arithmetic.
      #
      # Returns nil if the resolved position would fall past the last
      # existing rule - real ufw rejects an insert number larger than the
      # maximum rule number, so Ansible drops the `insert` flag
      # entirely in that case (the rule is just appended normally)
      # instead of sending a command ufw would refuse.
      def self.resolve_insert(insert : Int32, relative_to_cmd : String, numbered_status : String) : Int32?
        return insert if relative_to_cmd == "zero"

        lines = numbered_lines(numbered_status)
        last_number = lines.max_of?(&.[0]) || 0
        insert_to = insert + relative_to(relative_to_cmd, lines, last_number)
        insert_to > last_number ? nil : insert_to
      end

      private def self.numbered_lines(numbered_status : String) : Array({Int32, Bool})
        line_re = /^\[\s*(\d+)\]\s/
        numbered_status.lines.compact_map do |line|
          next unless match = line.match(line_re)
          {match[1].to_i, line.includes?("(v6)")}
        end
      end

      private def self.relative_to(relative_to_cmd : String, lines : Array({Int32, Bool}), last_number : Int32) : Int32
        max_ipv4 = lines.select { |(_, ipv6)| !ipv6 }.max_of?(&.[0])
        has_ipv6 = lines.any? { |(_, ipv6)| ipv6 }

        case relative_to_cmd
        when "first-ipv4" then 1
        when "last-ipv4"  then max_ipv4 || 1
        when "first-ipv6" then max_ipv4 ? max_ipv4 + 1 : 1
        when "last-ipv6"  then has_ipv6 ? last_number : last_number + 1
        else                   0
        end
      end
    end
  end
end
