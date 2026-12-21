#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"

module Krikri
  # community.general.capabilities - manages Linux file capabilities via
  # getcap(8)/setcap(8). Behavior matched to the real Python module
  # - same getcap output parsing (both the older `/path = cap+ep` form and
  # the newer `/path cap+ep` form, including comma-grouped caps sharing
  # one op/flags pair), same "replace the entry for this cap name, keep
  # every other entry as-is" update semantics for both state:
  # present/absent.
  #
  # Found needed live benchmarking prometheus.prometheus.blackbox_exporter
  # (round 27) - its own "Ensure blackbox exporter binary has cap_net_raw
  # capability" task (grants CAP_NET_RAW so the exporter can send raw
  # ICMP probes without running as root) had no plugin at all, silently
  # skipped with "Plugin not available: community.general.capabilities".
  class CapabilitiesPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    OPS = {"=", "-", "+"}

    # Real's argument_spec insertion order (argspec validator and the
    # alias-both warnings both walk it in this order).
    SPEC = {
      "path"       => ["key"],
      "capability" => ["cap"],
      "state"      => [] of String,
    }

    alias Cap = Tuple(String, String?, String?)

    class CapFailure < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(@result.msg)
      end
    end

    # An uncaught Python exception in the module (only reachable through
    # malformed command text): AnsibleModule's crash wrapper reports it
    # with the exception's str().
    class CapCrash < Exception
    end

    @alias_warnings = [] of String

    def initialize(config : JSON::Any)
      super(config)
      # AnsibleModule._handle_aliases: an alias overwrites the canonical
      # option (whatever the task also spelled there) and warns when both
      # were supplied. The warning is decided from the task's own keys
      # before alias resolution adds the canonical key for an alias-only
      # spelling.
      @alias_warnings = SPEC.compact_map do |canonical, aliases|
        next nil unless @params.has_key?(canonical)
        alias_name = aliases.find { |name| @params.has_key?(name) }
        alias_name ? "Both option #{canonical} and its alias #{alias_name} are set." : nil
      end
      resolve_param_aliases!(SPEC)
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = super
      return result if @alias_warnings.empty? || ModuleCrashWording.crash_msg?(result.msg)
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(
        @alias_warnings.map { |text| JSON::Any.new(text) } + existing.to_a)
      result
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      missing = [] of String
      missing << "path" unless @params.has_key?("path")
      missing << "capability" unless @params.has_key?("capability")
      return missing_required_error(missing) unless missing.empty?

      path = @params["path"]
      capability = @params["capability"]
      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Ansible module's argument spec: state has choices [absent, present]
      # (default present) - anything else fails in AnsibleModule's
      # validation before any setcap runs (confirmed via the
      # podman-diff capabilities cases, E10).
      unless ["absent", "present"].includes?(state)
        return PluginResult.new(changed: false, failed: true, msg: "value of state must be one of: absent, present, got: #{state}")
      end

      if unsupported = unsupported_param_keys(@params, SPEC)
        unless unsupported.empty?
          return unsupported_params_error("community.general.capabilities", unsupported, SPEC)
        end
      end

      path = path.strip
      capability = capability.strip.downcase

      # Real CapabilitiesModule.__init__ resolves BOTH helper binaries
      # through module.get_bin_path(required=True) BEFORE it parses the
      # capability argument, so a host without libcap2-bin reports the
      # missing getcap even when the capability string is malformed
      # (found via the kpg32 generator sweep, 15/15 capabilities
      # playbooks: this used to parse the capability first and reported
      # the operator error instead).
      getcap_cmd = find_required_binary("getcap")
      return missing_binary("getcap") unless getcap_cmd
      setcap_cmd = find_required_binary("setcap")
      return missing_binary("setcap") unless setcap_cmd

      cap_name, cap_op, cap_flags = parse_cap(capability, op_required: state == "present")
      current_caps = getcap(path, getcap_cmd)
      sync_caps(path, state, current_caps, cap_name, cap_op, cap_flags, check_mode, setcap_cmd)
    rescue ex : CapFailure
      ex.result
    rescue ex : CapCrash
      PluginResult.module_crash(ex.message || "capabilities module error")
    end

    private def sync_caps(path : String, state : String, current_caps : Array(Cap), cap_name : String, cap_op : String?, cap_flags : String?, check_mode : Bool, setcap_cmd : String) : PluginResult
      cap_names = current_caps.map { |itm| itm[0] }

      if state == "present" && !current_caps.includes?({cap_name, cap_op, cap_flags})
        new_caps = current_caps.reject { |itm| itm[0] == cap_name }
        new_caps << {cap_name, cap_op, cap_flags}
        apply_caps(path, new_caps, state, check_mode, setcap_cmd)
      elsif state == "absent" && cap_names.includes?(cap_name)
        new_caps = current_caps.reject { |itm| itm[0] == cap_name }
        apply_caps(path, new_caps, state, check_mode, setcap_cmd)
      else
        # Ansible module's own unchanged exit: `exit_json(changed=False,
        # state=self.state)` - no msg at all (its wire result is just
        # changed+state; the "capabilities changed" msg exists only on
        # the changed path).
        PluginResult.new(changed: false, failed: false, msg: "", state: state, key_order: ["changed", "state"])
      end
    end

    # Commit the new capability set (or just report it, in check mode)
    #
    # Key orders live-verified against Ansible 2.19.11 (community.general
    # capabilities.py's three exit_json shapes): unchanged ->
    # changed,state; check-mode change -> changed,msg; real change ->
    # changed,state,msg,stdout.
    private def apply_caps(path : String, new_caps : Array(Cap), state : String, check_mode : Bool, setcap_cmd : String) : PluginResult
      return PluginResult.new(changed: true, failed: false, msg: "capabilities changed", key_order: ["changed", "msg"]) if check_mode

      stdout = setcap(path, new_caps, setcap_cmd)
      PluginResult.new(changed: true, failed: false, msg: "capabilities changed", state: state, stdout: stdout, key_order: ["changed", "state", "msg", "stdout"])
    end

    private def cap_failure(path : String, stdout : String, stderr : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "Unable to get capabilities of #{path}",
        stdout: stdout.strip, stderr: stderr)
    end

    private def getcap(path : String, getcap_cmd : String) : Array(Cap)
      result = remote_exec("#{Shell.quote_arg(getcap_cmd)} -v #{Shell.quote_arg(path)}")
      stdout_raw = result[:stdout]
      stderr_raw = result[:stderr]
      # Real compares stderr to "" raw (not stripped), and reports
      # stdout stripped alongside the raw stderr.
      if result[:exit_code] != 0 || !stderr_raw.empty?
        raise CapFailure.new(cap_failure(path, stdout_raw, stderr_raw))
      end

      stdout = stdout_raw.strip
      return [] of Cap if stdout == path

      caps = if stdout_raw.includes?(" =")
               # process output of an older version of libcap
               parts = stdout_raw.split(" =")
               (parts[1]? || "").strip.split
             elsif stdout.ends_with?(')')
               raise CapFailure.new(cap_failure(path, stdout_raw, stderr_raw))
             else
               # otherwise, we have a newer version here; real indexes
               # the whitespace-split output at [1] with no length
               # guard, so an empty/one-token output crashes the module
               # with Python's IndexError text.
               tokens = stdout_raw.split
               token = tokens[1]? || raise CapCrash.new("list index out of range")
               token.strip.split
             end

      rval = [] of Cap
      caps.each do |cap|
        cap = cap.downcase
        if cap.includes?(',')
          group = cap.split(',')
          name, op, flags = parse_cap(group.last)
          group[0..-2].each { |subcap| rval << {subcap, op, flags} }
          rval << {name, op, flags}
        else
          rval << parse_cap(cap)
        end
      end
      rval
    end

    private def setcap(path : String, caps : Array(Cap), setcap_cmd : String) : String
      cap_string = caps.map { |(name, op, flags)| "#{name}#{op}#{flags}" }.join(" ")
      result = remote_exec("#{Shell.quote_arg(setcap_cmd)} #{Shell.quote_arg(cap_string)} #{Shell.quote_arg(path)}")
      if result[:exit_code] != 0
        raise CapFailure.new(PluginResult.new(changed: false, failed: true,
          msg: "Unable to set capabilities of #{path}",
          stdout: result[:stdout], stderr: result[:stderr]))
      end
      result[:stdout]
    end

    # Real _parse_cap walks OPS in tuple order and stops at the FIRST
    # operator TYPE present anywhere in the string (not the earliest
    # occurrence), then splits on all occurrences (more than one is a
    # Python ValueError unpack crash). getcap's own calls use the
    # default op_required=True, so malformed capability text reported
    # by getcap fails with the operator message rather than silently
    # yielding a (cap, None, None) entry.
    private def parse_cap(cap : String, op_required : Bool = true) : Cap
      op_char = nil
      OPS.each do |op|
        if cap.index(op)
          op_char = op
          break
        end
      end

      unless op_char
        # Ansible's message interpolates the OPS TUPLE, so it prints with
        # Python repr punctuation (live-verified against
        # ansible-playbook 2.19.11, which says
        # Couldn't find operator (one of: ('=', '-', '+'))).
        if op_required
          raise CapFailure.new(PluginResult.new(changed: false, failed: true,
            msg: "Couldn't find operator (one of: ('#{OPS.join("', '")}'))"))
        end
        return {cap, nil, nil}
      end

      parts = cap.split(op_char)
      raise CapCrash.new("too many values to unpack (expected 2)") if parts.size != 2
      {parts[0], op_char, parts[1]}
    end

    private def missing_binary(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: missing_executable_message(name))
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::CapabilitiesPlugin.new(config)
plugin.run
