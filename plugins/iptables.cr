#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/iptables_command"

module Krikri
  # Iptables plugin - manages a single netfilter rule/chain/policy.
  # Compatible with Ansible's ansible.builtin.iptables module.
  #
  # Idempotency and apply both shell straight to the real `iptables`/
  # `ip6tables` binary, mirroring the Ansible module exactly: `-C` (check)
  # to test whether a rule is already present, `-A`/`-I` to add it,
  # `-D` to remove it - Ansible's own module works the same way
  # (no netlink/library binding, just CLI wrapping), so this matches it
  # rule-construction-flag-for-flag rather than reimplementing netfilter
  # semantics.
  #
  # All parameter flags, the command framing (rule_num only on `-I`,
  # `-w wait` on every operation, `--numeric` on the `-L` probes) and
  # the argument-spec validations (mutually_exclusive / required_if /
  # required_by, including Ansible's exact failure messages) live
  # in `PluginHelpers::IptablesCommand`, mirroring the Ansible module's
  # `construct_rule()`/`push_arguments()`/argument_spec.
  #
  # Scope-cut (matching this codebase's usual practice of covering the
  # common real-world shape rather than every flag - see `firewalld.cr`'s
  # own doc comment for the same trade-off): `wait` is passed through
  # verbatim without Ansible's iptables-version gating (it drops
  # `-w` entirely below iptables 1.4.20 and seconds support below 1.6.0;
  # every current distro ships >= 1.6.0).
  class IptablesPlugin < BasePlugin
    # ansible.builtin.iptables's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.iptables). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[chain_management flush numeric]
    end

    @failure : PluginResult?

    def execute : PluginResult
      validate_bool_params!
      check_mode = true?(@params["_ansible_check_mode"]?)
      ip_version = @params["ip_version"]? || "ipv4"

      flush = true?(@params["flush"]?)
      policy = @params["policy"]?
      chain = @params["chain"]?
      chain_management = true?(@params["chain_management"]?)
      state = @params["state"]? || "present"

      # Ansible's argument-spec validation (mutually_exclusive /
      # required_if / required_by), with its own failure messages.
      if err = PluginHelpers::IptablesCommand.validate(@params)
        return PluginResult.new(changed: false, failed: true, msg: err)
      end

      # Ansible's main() builds the args dict - including
      # `rule=' '.join(construct_rule(module.params))` - BEFORE its own
      # log-jump enforcement, so a construct_rule crash wins over the
      # "Logging options can only be used with the LOG jump target."
      # failure. Live-verified against ansible-core 2.19.11.
      rule_flags = PluginHelpers::IptablesCommand.construct_rule(@params)
      if rule_flags.is_a?(String)
        # Both quirks are uncaught exceptions inside Ansible's own
        # construct_rule(), so they reach the user through the
        # module-crash wrapper rather than fail_json - the "Task failed:
        # Module failed: " brief in the fatal msg, the bare exception
        # text in the [ERROR] block (same shape debconf.cr's join_crash
        # and mount.cr's os.makedirs('') already produce).
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: Module failed: #{rule_flags}", _ansible_error_detail: rule_flags)
      end

      # Ansible's main() resolves the binary with
      # `module.get_bin_path(..., True)` right after building the args dict
      # (whose `rule` runs construct_rule) and before the per-path log-jump
      # and iptables-version checks. required=True means a host without
      # iptables fails HERE, with get_bin_path's own message and only
      # changed/msg in the result - the module never frames a command at
      # all. Issue #2261: krikri used to carry on with the bare executable
      # name and reported the shell's spawn failure instead, so a role's
      # very first iptables task diverged on a host with no iptables.
      binaries = binary_names(ip_version).map do |bin|
        found = find_required_binary(bin)
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message(bin)) unless found
        found
      end

      # Ansible's log-jump enforcement: logging options force
      # jump=LOG when unset and fail with any other jump target. Mutates
      # @params exactly as Ansible's main() does (it fills the jump in
      # BEFORE construct_rule is ever re-read).
      if failure = enforce_log_jump
        return PluginResult.new(changed: false, failed: true, msg: failure)
      end

      msgs = [] of String

      any_changed = binaries.reduce(false) do |changed, bin|
        changed | apply_for_bin(bin, flush, policy, chain, rule_flags, state, chain_management, check_mode, msgs)
      end

      if failure = @failure
        return failure
      end

      # ansible-core 2.19.11 iptables exits with a single
      # `exit_json(**args)` where args is the dict built at the top of
      # main(): changed, failed, ip_version, table, chain, flush, rule,
      # state, chain_management, wait - in exactly that insertion order
      # (live-verified in check mode via register + to_json; `failed`
      # sits at position 2 because the module itself puts it in the
      # dict, unlike most modules whose failed: false is backfilled by
      # the controller - hence the failed_flag extra). No msg key.
      PluginResult.new(
        changed: any_changed,
        failed: false,
        failed_flag: true,
        ip_version: ip_version,
        table: @params["table"]? || "filter",
        chain: chain,
        flush: flush,
        rule: rule_flags.join(" "),
        state: state,
        chain_management: chain_management,
        wait: @params["wait"]?,
        key_order: %w[changed failed ip_version table chain flush rule state chain_management wait]
      )
    end

    # Ansible's log-jump enforcement block, lifted out of #execute.
    # Fills @params["jump"] with LOG when unset (mutating params exactly
    # as Ansible's main() does), and returns the failure message for any
    # other explicit jump target.
    private def enforce_log_jump : String?
      return nil unless @params["log_prefix"]? || @params["log_level"]?

      jump = @params["jump"]?
      if jump.nil?
        @params["jump"] = "LOG"
        nil
      elsif jump != "LOG"
        "Logging options can only be used with the LOG jump target."
      end
    end

    private def apply_for_bin(bin : String, flush : Bool, policy : String?, chain : String?,

                              rule_flags : Array(String), state : String, chain_management : Bool,
                              check_mode : Bool, msgs : Array(String)) : Bool
      if flush
        apply_flush(bin, chain, check_mode, msgs)
        true
      elsif pol = policy
        apply_policy(bin, chain, pol, check_mode, msgs)
      elsif chain && rule_flags.empty?
        apply_chain_state(bin, chain, state, chain_management, check_mode)
      else
        return false unless c = chain
        apply_rule(bin, c, rule_flags, state, check_mode)
      end
    end

    private def apply_flush(bin : String, chain : String?, check_mode : Bool, msgs : Array(String)) : Nil
      unless check_mode
        fail_on_command_failure(remote_exec(push(bin, "-F", chain)), push_display(bin, "-F", chain))
      end
      msgs << "flushed #{chain}"
    end

    private def apply_policy(bin : String, chain : String?, policy : String, check_mode : Bool, msgs : Array(String)) : Bool
      current = current_policy(bin, chain)
      if current.nil?
        # Ansible fails here rather than guessing (fail_json(msg=...) -
        # the plain failed/msg/changed/exception shape).
        @failure = PluginResult.new(changed: false, failed: true, msg: "Can't detect current policy")
        return false
      end
      changed = current != policy
      if changed && !check_mode
        fail_on_command_failure(remote_exec("#{push(bin, "-P", chain)} #{policy}"), "#{push_display(bin, "-P", chain)} #{policy}")
      end
      msgs << "policy #{policy}"
      changed
    end

    private def apply_chain_state(bin : String, chain : String?, state : String, chain_management : Bool, check_mode : Bool) : Bool
      present = chain_present?(bin, chain)
      changed = state == "absent" ? present : !present
      if changed
        action = state == "absent" ? "-X" : "-N"
        if chain_management && !check_mode
          fail_on_command_failure(remote_exec(push(bin, action, chain)), push_display(bin, action, chain))
        end
      end
      changed
    end

    private def apply_rule(bin : String, chain : String, rule_flags : Array(String), state : String, check_mode : Bool) : Bool
      present = rule_present?(bin, chain, rule_flags)
      should_be_present = state == "present"
      return false if present == should_be_present

      return true if check_mode
      action = should_be_present ? (@params["action"]? == "insert" ? "-I" : "-A") : "-D"
      fail_on_command_failure(remote_exec(push(bin, action, chain, rule: rule_flags)), push_display(bin, action, chain, rule: rule_flags))
      true
    end

    # Ansible runs every mutating operation (the -F/-P/-N/-X/-A/-I/-D
    # call sites) through module.run_command(check_rc=True) - a non-zero
    # exit from the real iptables/ip6tables binary fails the task with
    # the full run_command failure shape: the space-joined raw argv
    # (`_clean_args`) as cmd, rc, raw stdout/stderr, msg=stderr.rstrip,
    # and the display layer's *_lines splits - the key order Ansible's
    # fail_json kwargs-first shape produces, probe-verified through a
    # register + to_json (cmd, rc, stdout, stderr, failed, msg,
    # stdout_lines, stderr_lines, changed, exception). It is never
    # swallowed into a silent "changed: true" (an -A on a nonexistent
    # chain used to be reported exactly that way). First failure wins:
    # a later operation never overwrites an already-recorded failure.
    private def fail_on_command_failure(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), cmd : String) : Nil
      return if result[:exit_code] == 0 || @failure
      stdout = result[:stdout]
      stderr = result[:stderr]
      @failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: stderr.rstrip,
        cmd: cmd,
        rc: result[:exit_code],
        stdout: stdout,
        stderr: stderr,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(stdout),
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(stderr),
        key_order: %w[cmd rc stdout stderr failed msg stdout_lines stderr_lines changed exception]
      )
    end

    # Ansible's push_arguments(): one shared command framing for
    # every operation this plugin runs, including `-w wait` (when set)
    # and the `-I`-only insert position. The exec variant shell-quotes
    # each token (one argument per value, like run_command's argv);
    # `push_display` returns the raw space-join Ansible's `_clean_args`
    # reports as a failure's `cmd`.
    private def push(bin : String, action : String, chain : String? = nil,
                     rule : Array(String) = [] of String, numeric : Bool = false) : String
      PluginHelpers::IptablesCommand.push_arguments(
        bin, action, chain, table,
        rule: rule,
        rule_num: @params["rule_num"]?,
        wait: @params["wait"]?,
        numeric: numeric
      )
    end

    private def push_display(bin : String, action : String, chain : String? = nil,
                             rule : Array(String) = [] of String, numeric : Bool = false) : String
      PluginHelpers::IptablesCommand.push_arguments(
        bin, action, chain, table,
        rule: rule,
        rule_num: @params["rule_num"]?,
        wait: @params["wait"]?,
        numeric: numeric,
        for_display: true
      )
    end

    private def table : String
      @params["table"]? || "filter"
    end

    private def current_policy(bin : String, chain : String?) : String?
      result = remote_exec("#{push(bin, "-L", chain, numeric: true?(@params["numeric"]?))} 2>/dev/null")
      header = result[:stdout].split("\n").first?
      return nil unless header
      if m = header.match(/\(policy ([A-Z]+)\)/)
        m[1]
      end
    end

    private def chain_present?(bin : String, chain : String?) : Bool
      result = remote_exec("#{push(bin, "-L", chain, numeric: true?(@params["numeric"]?))} > /dev/null 2>&1")
      result[:exit_code] == 0
    end

    private def rule_present?(bin : String, chain : String, rule_flags : Array(String)) : Bool
      result = remote_exec("#{push(bin, "-C", chain, rule: rule_flags)} > /dev/null 2>&1")
      result[:exit_code] == 0
    end

    # Ansible's `[get_bin_path('iptables'|'ip6tables', True) for ip_version
    # in ip_version]`: the names are resolved in this order, and the first
    # miss fails the task, so the order decides which name a failure on a
    # binary-less host reports.
    private def binary_names(ip_version : String) : Array(String)
      case ip_version
      when "both" then %w[iptables ip6tables]
      when "ipv6" then %w[ip6tables]
      else             %w[iptables]
      end
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::IptablesPlugin.new(config)
plugin.run
