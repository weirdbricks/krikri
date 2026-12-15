#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/python_lib_gate"
require "../src/krikri/plugin_helpers/selinux_config"

module Krikri
  # Selinux Plugin - Configure SELinux state and policy, matching
  # ansible.posix.selinux (2.1.0, the release krikri pins) byte for byte
  # where the module body is observable: its message texts and order,
  # the runtime-policy comparison, the check-mode early exits, the
  # exit_json echoes (configfile/policy/state/reboot_required) and the
  # update_kernel_param/grubby branch, all of which the argument rules
  # in PluginHelpers::SelinuxConfig document. Issue #2572.
  class SelinuxPlugin < BasePlugin
    property? check_mode : Bool

    CONFIG_PATH  = "/etc/selinux/config"
    ENFORCE_PATH = "/sys/fs/selinux/enforce"

    # ansible.posix's module_utils/_respawn.py SYSTEM_PYTHON_INTERPRETERS,
    # verbatim - the order respawn_module("selinux") probes.
    SYSTEM_PYTHON_INTERPRETERS = [
      "/usr/bin/libexec/platform-python",
      "/usr/bin/python3",
      "/usr/bin/python2",
      "/usr/bin/python",
    ]

    # exit_json(changed=..., msg=..., configfile=..., policy=...,
    # state=..., reboot_required=...) in that call's own order, the way
    # a registered result shows it after the controller backfills
    # `changed`/`failed` around the module dict.
    SUCCESS_KEY_ORDER = ["changed", "msg", "configfile", "policy", "state", "reboot_required", "failed"]

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    def execute : PluginResult
      # Probe paths overridable solely so the regression tests can point
      # them at spec scratch files - sandboxes without /etc/selinux/config
      # or /sys/fs/selinux can exercise the runtime branches they
      # otherwise never reach. Unset env = the real module's own paths.
      config_path = config_file_path
      enforce_path = ENV["KRIKRI_SELINUX_ENFORCE_PATH"]? || ENFORCE_PATH
      update_kernel_param = true?(@params["update_kernel_param"]?)

      # selinux.py's first body act is the libselinux-python import gate
      # (HAS_SELINUX -> respawn attempt -> missing_required_lib) - BEFORE
      # the config-file check, so a target whose python cannot import the
      # bindings fails with that message no matter what configfile: says.
      # SELINUX_IMP_ERR is traceback.format_exc(), a STRING: real's display
      # hides a string exception from the [ERROR] block and shows only the
      # bare msg (composing "<msg>: <str(exc)>" is the exception-OBJECT
      # shape, issue #384). So no detail rides along here, and the
      # registered result keeps base_plugin's "(traceback unavailable)"
      # placeholder exactly where real hides the traceback (issue #2909).
      if gate = Krikri.missing_python_library("libselinux-python", "selinux", Krikri.interpreter_from_vars(@vars) || Krikri.discovered_target_python)
        unless respawnable_python?
          return PluginResult.new(changed: false, failed: true, msg: gate[:msg])
        end
      end

      # Runtime probe (selinux.py:252-263): is_selinux_enabled() == 0
      # makes runtime_state 'disabled', else security_getenforce() picks
      # 'enforcing'/'permissive' - the kernel flag file's content stands
      # in for the C call, where anything but "1" (including an
      # unreadable file, i.e. the error return) is the falsy case.
      runtime_enabled = File.exists?(enforce_path)
      runtime_state = if runtime_enabled
                        enforce = begin
                          File.read(enforce_path).strip
                        rescue
                          ""
                        end
                        enforce == "1" ? "enforcing" : "permissive"
                      else
                        "disabled"
                      end
      runtime_policy = runtime_policy_type

      unless File.file?(config_path)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unable to find file #{config_path}",
          details: "Please install SELinux-policy package, if this package is not installed previously."
        )
      end

      raw_lines = File.read(config_path).lines.map { |line| line.chomp("\r") }
      config_policy = PluginHelpers::SelinuxConfig.extract_value(raw_lines, "SELINUXTYPE")
      config_state = PluginHelpers::SelinuxConfig.extract_value(raw_lines, "SELINUX")

      # The kernel-param probe runs here, before the policy-required
      # rule: a missing grubby fails update_kernel_param tasks even when
      # policy: is also absent (live-verified vs 2.21.6).
      grubby_bin : String? = nil
      kernel_enabled : Bool? = nil
      kernel_inconsistent = false
      if update_kernel_param
        grubby_bin = find_executable("grubby")
        unless grubby_bin
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "'grubby' command not found on host",
            details: "In order to update the kernel command lineenabled/disabled setting, the grubby packageneeds to be present on the system."
          )
        end
        case probe = kernel_enabled_state(grubby_bin)
        when :failed
          return PluginResult.new(changed: false, failed: true, msg: "unable to run grubby")
        when Bool
          kernel_enabled = probe
        else
          kernel_inconsistent = true
        end
      end

      state = @params["state"]?.not_nil!
      policy = @params["policy"]?
      policy = nil if policy && policy.empty?
      if state != "disabled" && policy.nil?
        return PluginResult.new(changed: false, failed: true, msg: "Policy is required if state is not 'disabled'")
      end
      policy ||= config_policy

      msgs = [] of String
      changed = false

      # The runtime policy is compared first and cannot be changed in
      # this boot: in check mode real exits changed=True immediately
      # (bare result, no echoes), otherwise it only reports the pending
      # change and carries on - the config write below is what applies.
      if policy != runtime_policy
        return bare_check_mode_result if @check_mode
        msgs << "Running SELinux policy changed from '#{runtime_policy}' to '#{policy}'"
        changed = true
      end

      cfg_lines = raw_lines
      if policy != config_policy
        return bare_check_mode_result if @check_mode
        if err = PluginHelpers::SelinuxConfig.policy_exists_error(policy.not_nil!)
          return PluginResult.new(changed: false, failed: true, msg: err)
        end
        cfg_lines = replace_or_append(cfg_lines, "SELINUXTYPE", policy.not_nil!)
        write_config_lines(config_path, cfg_lines)
        msgs << "SELinux policy configuration in '#{config_path}' changed from '#{PluginHelpers::SelinuxConfig.python_none(config_policy)}' to '#{policy}'"
        changed = true
      end

      warnings = [] of String
      reboot_required = false
      if state != runtime_state
        if runtime_enabled
          if state == "disabled"
            if runtime_state != "permissive"
              set_runtime_state(permissive: true, enforce_path: enforce_path) unless @check_mode
              warnings << "SELinux state temporarily changed from '#{runtime_state}' to 'permissive'. State change will take effect next reboot."
              changed = true
            else
              warnings << "SELinux state change will take effect next reboot"
            end
            reboot_required = true
          else
            set_runtime_state(permissive: state == "permissive", enforce_path: enforce_path) unless @check_mode
            msgs << "SELinux state changed from '#{runtime_state}' to '#{state}'"
            changed = true
          end
        else
          warnings << "Reboot is required to set SELinux state to '#{state}'"
          reboot_required = true
        end
      end

      if state != config_state
        unless @check_mode
          write_config_lines(config_path, replace_or_append(cfg_lines, "SELINUX", state))
        end
        msgs << "Config SELinux state changed from '#{PluginHelpers::SelinuxConfig.python_none(config_state)}' to '#{state}'"
        changed = true
      end

      if update_kernel_param
        requested = state == "enforcing" || state == "permissive"
        current = kernel_inconsistent ? nil : kernel_enabled
        if current != requested
          unless @check_mode
            unless run_grubby_update(grubby_bin.not_nil!, requested)
              msg = requested ? "unable to remove selinux=0 from kernel config" : "unable to add selinux=0 to kernel config"
              return PluginResult.new(changed: false, failed: true, msg: msg)
            end
          end
          from_state, to_state = if requested
                                   ["disabled", "enabled"]
                                 else
                                   ["enabled", "disabled"]
                                 end
          from_state = "<inconsistent>" if kernel_inconsistent
          msgs << "Kernel SELinux state changed from '#{from_state}' to '#{to_state}'"
          changed = true
        end
      end

      success_result(changed, msgs.join(", "), policy, state, reboot_required, warnings)
    end

    # selinux.py's check-mode exits at the runtime-policy and
    # config-policy comparisons are bare `exit_json(changed=True)` calls:
    # no msg, no echoes, just changed/failed on the wire.
    private def bare_check_mode_result : PluginResult
      PluginResult.new(changed: true, failed: false, msg: "")
    end

    private def success_result(changed : Bool, msg : String, policy : String?, state : String, reboot_required : Bool, warnings : Array(String)) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, msg: msg,
        configfile: config_file_path, state: state, reboot_required: reboot_required,
        include_empty_msg: true, key_order: SUCCESS_KEY_ORDER)
      result.extra["policy"] = policy ? JSON::Any.new(policy) : JSON::Any.new(nil)
      unless warnings.empty?
        result.extra["warnings"] = JSON::Any.new(warnings.map { |warning| JSON::Any.new(warning) })
      end
      result
    end

    # selinux.py's configfile parameter (type str, default
    # /etc/selinux/config, aliases conf/file) names the file every check
    # and rewrite targets. AnsibleModule's _handle_aliases copies a
    # present alias over the canonical key, so the aliases win.
    private def config_file_path : String
      value = @params["conf"]? || @params["file"]? || @params["configfile"]?
      return value if value && !value.empty?
      ENV["KRIKRI_SELINUX_CONFIG_PATH"]? || CONFIG_PATH
    end

    # The runtime policy type libselinux reports
    # (selinux_getpolicytype()[1]): the SELINUXTYPE of /etc/selinux/config
    # when the init stage read it, "default" when the file or the line is
    # missing. The env override is a spec seam, like the enforce path:
    # a sandbox without a real SELinux policy store cannot otherwise
    # stage a runtime policy that differs from the config's.
    private def runtime_policy_type : String
      if override = ENV["KRIKRI_SELINUX_RUNTIME_POLICY"]?
        return override
      end
      value = PluginHelpers::SelinuxConfig.extract_value(File.read(CONFIG_PATH).lines.map { |line| line.chomp("\r") }, "SELINUXTYPE") rescue nil
      value && !value.empty? ? value : "default"
    end

    # selinux.py:240-243's `respawn_module("selinux")`: when the task's
    # interpreter cannot import the bindings, the module re-executes
    # itself under the first SYSTEM_PYTHON_INTERPRETERS entry that can.
    # ansible-core's probe imports `selinux, ansible.module_utils.basic`
    # together, so both must import - a bare `import selinux` probe
    # respawned onto Rocky 9 system pythons that then died on the basic
    # import another way (issue #2572).
    private def respawnable_python? : Bool
      candidates = ENV["KRIKRI_SELINUX_RESPAWN_INTERPRETERS"]?.try(&.split(':')) || SYSTEM_PYTHON_INTERPRETERS
      candidates.any? do |interpreter|
        next false if interpreter.empty?

        Process.run(interpreter, {"-c", "import selinux, ansible.module_utils.basic"},
          output: Process::Redirect::Close, error: Process::Redirect::Close).success?
      rescue
        false
      end
    end

    # set_state: security_setenforce(1) for enforcing, (0) for
    # permissive - the same boolean the kernel flag file holds, so
    # writing it is the binding-free equivalent. Real calls it only
    # outside check mode and ignores its return value.
    private def set_runtime_state(permissive : Bool, enforce_path : String) : Nil
      File.write(enforce_path, permissive ? "0" : "1")
    rescue
      # The C binding's failure is not inspected by real either.
    end

    # Real rewrites through a temp file + atomic_move, each setter
    # re-reading the file the previous setter left: the policy write
    # lands first, then the state setter re-reads it. Joining with "\n"
    # and a trailing newline matches its `write(line + '\n')` loop.
    private def write_config_lines(path : String, lines : Array(String)) : Nil
      File.write(path, lines.empty? ? "" : lines.join("\n") + "\n")
    end

    # Each setter replaces EVERY `^KEY=.*` line and appends the
    # assignment when none matched (live-verified: a duplicated key
    # keeps both copies, an absent one gains a trailing line).
    private def replace_or_append(lines : Array(String), key : String, value : String) : Array(String)
      found = false
      replaced = lines.map do |line|
        if line.starts_with?("#{key}=")
          found = true
          "#{key}=#{value}"
        else
          line
        end
      end
      replaced << "#{key}=#{value}" unless found
      replaced
    end

    # get_kernel_enabled: grubby --info=ALL's args="..." lines decide
    # the tri-state - every entry carrying selinux=0 means disabled,
    # none means enabled, a mixture (or no entries, where both flags
    # stay true) is the inconsistent None that forces an update.
    private def kernel_enabled_state(grubby_bin : String) : Bool | Symbol | Nil
      io = IO::Memory.new
      status = Process.run(grubby_bin, {"--info=ALL"}, output: io, error: Process::Redirect::Close)
      return :failed unless status.success?

      all_enabled = true
      all_disabled = true
      io.to_s.split('\n').each do |line|
        match = line.match(/\Aargs="(.*)"\z/)
        next unless match
        if match[1].split(' ').includes?("selinux=0")
          all_enabled = false
        else
          all_disabled = false
        end
      end
      return nil if all_enabled == all_disabled
      all_enabled
    rescue
      :failed
    end

    private def run_grubby_update(grubby_bin : String, requested_enabled : Bool) : Bool
      flag = requested_enabled ? "--remove-args" : "--args"
      Process.run(grubby_bin, {"--update-kernel=ALL", flag, "selinux=0"},
        output: Process::Redirect::Close, error: Process::Redirect::Close).success?
    rescue
      false
    end

    # AnsibleModule's get_bin_path("grubby"): PATH first, then the sbin
    # dirs that exist and are not already listed; first executable wins.
    private def find_executable(name : String) : String?
      seen = [] of String
      (ENV["PATH"]? || "").split(':').each do |dir|
        next if dir.empty?
        seen << dir
        candidate = File.join(dir, name)
        return candidate if executable_file?(candidate)
      end
      {"/sbin", "/usr/sbin", "/usr/local/sbin"}.each do |dir|
        next if seen.includes?(dir) || !Dir.exists?(dir)
        candidate = File.join(dir, name)
        return candidate if executable_file?(candidate)
      end
      nil
    end

    private def executable_file?(path : String) : Bool
      File.exists?(path) && !File.directory?(path) && File::Info.executable?(path)
    rescue
      false
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::SelinuxPlugin.new(config)
plugin.run
