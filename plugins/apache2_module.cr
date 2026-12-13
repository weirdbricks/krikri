#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/apache2_module"

module Krikri
  # Apache2 module plugin - enables/disables Apache modules via
  # a2enmod/a2dismod
  # Compatible with (a subset of) community.general.apache2_module
  #
  # Parameters:
  #   name (required): module name as given to a2enmod/a2dismod
  #   state: present (default) or absent
  #   identifier (optional): the name the module appears under in
  #     `apache2ctl -M` output; defaults to name_module, with the real
  #     module's workarounds for shib/shib2 (mod_shib), evasive
  #     (evasive20_module) and php/php8 spellings
  #   force: pass -f to a2dismod (disabling default modules)
  #   ignore_configcheck: treat a failing `apache2ctl -M` (broken
  #     configuration unrelated to this task) as "not enabled"
  #   warn_mpm_absent: silence the missing-MPM warning emitted under
  #     ignore_configcheck when -M fails with AH00534 on an mpm_ module
  #     (default true, i.e. warn)
  #   check_mode: report would-be changes without running a2enmod/a2dismod
  #
  # Behavior verified live against a real Debian-family host (Ubuntu
  # 22.04 container, real apache2 package): a2enmod/a2dismod do the
  # actual symlink work in /etc/apache2/mods-enabled - the module never
  # touches those files itself - and `apache2ctl -M` enableset checks
  # are a plain " <identifier>" substring test on its stdout. Real
  # bug-surface found there: a *failed* `apache2ctl -M` (e.g. AH00534
  # with no MPM loaded) must not fail the task when
  # ignore_configcheck is set, and the cgi/ threaded-MPM pre-check
  # fires before any state change. A second -M AFTER the a2mod command
  # still decides success, so a config that stays broken fails the task
  # even under ignore_configcheck (issue #2581).
  class Apache2ModulePlugin < BasePlugin
    @warnings = [] of String

    def execute : PluginResult
      run_execute
    rescue e : ModuleError
      # Ansible module.fail_json - a failure result, not a crash
      PluginResult.new(changed: false, failed: true, msg: e.message || "apache2_module failed")
    end

    private def run_execute : PluginResult
      name = @params["name"]?
      return missing_param("name") unless name

      state = @params["state"]? || "present"
      unless state == "present" || state == "absent"
        # Ansible's argument_spec gives state its choices list, so
        # AnsibleModule's choice check (parameters.py's exact wording)
        # fires before anything module-body-wise - previously a bogus
        # state got the plugin's own paraphrase.
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{state}")
      end

      # Real tests `if not identifier:` - Python truthiness, so only an
      # empty string (or None) falls back to the guessed name. Crystal's
      # String#presence also drops a whitespace-only value, which real
      # keeps verbatim (issue #2581).
      identifier = @params["identifier"]?
      identifier = PluginHelpers::Apache2Module.create_identifier(name) if identifier.nil? || identifier.empty?

      # Real main(): refuses to enable cgi under a threaded MPM before
      # touching anything (a2enmod would fail later with a less clear
      # error). apache2ctl -V is matched against threaded: *yes.
      if name == "cgi" && state == "present" && run_threaded?
        return PluginResult.new(changed: false, failed: true, msg: "Your MPM seems to be threaded, therefore enabling cgi module is not allowed.")
      end

      result = set_state(name, state, identifier)
      result.extra["warnings"] = JSON.parse(@warnings.to_json) unless @warnings.empty?
      result
    end

    private def set_state(name : String, state : String, identifier : String) : PluginResult
      want_enabled = state == "present"
      state_string = want_enabled ? "enabled" : "disabled"
      a2mod_binary = want_enabled ? "a2enmod" : "a2dismod"
      success_msg = "Module #{name} #{state_string}"
      check_mode = true?(@params["_ansible_check_mode"]?)

      currently_enabled = module_is_enabled(identifier, name)
      if currently_enabled == want_enabled
        return PluginResult.new(changed: false, failed: false, result: success_msg)
      end

      if check_mode
        return PluginResult.new(changed: true, failed: false, result: success_msg)
      end

      # Real get_bin_path(a2mod_binary) - only checked once a change is
      # actually needed. `command -v` is not its equivalent: get_bin_path
      # also appends /sbin, /usr/sbin and /usr/local/sbin and skips empty
      # $PATH fields (issue #2581).
      a2mod_path = find_required_binary(a2mod_binary)
      if a2mod_path.nil?
        return PluginResult.new(changed: false, failed: true, msg: "#{a2mod_binary} not found. Perhaps this system does not use #{a2mod_binary} to manage apache")
      end

      # force exists only for a2dismod on debian
      force_flag = !want_enabled && true?(@params["force"]?) ? "-f " : ""
      run = remote_exec("#{Shell.quote_arg(a2mod_path)} #{force_flag}#{shell_single_quote(name)}")

      # Real _set_state has NO separate rc!=0 failure branch: it always
      # re-checks the enable state through a fresh `apache2ctl -M` and
      # only then decides changed vs the "Failed to set module" failure
      # (which is what a bogus module name surfaces as, carrying a2enmod's
      # rc/stdout/stderr).
      verify_change(name, state_string, identifier, want_enabled, run)
    end

    # Real _set_state's post-command verification: confirm via a fresh
    # `apache2ctl -M` that the module is now in the wanted state.
    private def verify_change(name : String, state_string : String, identifier : String, want_enabled : Bool, run) : PluginResult
      success_msg = "Module #{name} #{state_string}"
      # Real _set_state re-checks unconditionally and has no
      # ignore_configcheck escape here: when the second -M still cannot
      # see the module the task FAILS, even if a2mod exited 0 and said
      # "already enabled" (issue #2581).
      now_enabled = module_is_enabled(identifier, name)
      if now_enabled == want_enabled
        PluginResult.new(changed: true, failed: false, result: success_msg)
      else
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to set module #{name} to #{state_string}:\n#{run[:stdout]}\nMaybe the module identifier (#{identifier}) was guessed incorrectly." + "Consider setting the \"identifier\" option.",
          rc: run[:exit_code],
          stdout: run[:stdout],
          stderr: run[:stderr],
          stdout_lines: run[:stdout].lines,
          stderr_lines: run[:stderr].lines,
          # real: fail_json(msg=, rc=, stdout=, stderr=) - kwargs lead,
          # failed/msg follow, the controller appends the *_lines splits,
          # then changed, then exception.
          key_order: ["rc", "stdout", "stderr", "failed", "msg",
                      "stdout_lines", "stderr_lines", "changed", "exception"]
        )
      end
    end

    # Real _module_is_enabled: a plain " <identifier>" substring test on
    # `apache2ctl -M`'s stdout (apachectl as fallback control binary).
    # A non-zero -M exit means the configuration itself is broken - fatal
    # unless ignore_configcheck absorbed it, in which case the module
    # reports "not enabled" and the caller's second -M still decides the
    # outcome.
    private def module_is_enabled(identifier : String, name : String) : Bool
      result = ctl_m
      return result[:stdout].includes?(" #{identifier}") if result[:exit_code] == 0

      error_msg = "Error executing #{ctl_binary}: #{result[:stderr]}"
      unless true?(@params["ignore_configcheck"]?)
        raise ModuleError.new(error_msg)
      end

      if result[:stderr].includes?("AH00534") && name.includes?("mpm_")
        # warn_mpm_absent silences the warning entirely; real does not
        # substitute the generic error text for it (issue #2581).
        add_warning("No MPM module loaded! apache2 reload AND other module actions will fail if no MPM module is loaded immediately.") if true?(@params["warn_mpm_absent"]?, true)
      else
        add_warning(error_msg)
      end
      false
    end

    # Ansible's module.warn collects warnings in a dict keyed by the text,
    # so the same warning raised by both -M probes appears once (issue
    # #2581's second failing probe).
    private def add_warning(text : String) : Nil
      @warnings << text unless @warnings.includes?(text)
    end

    private def ctl_binary : String
      %w[apache2ctl apachectl].each do |command|
        if path = find_required_binary(command)
          return path
        end
      end
      raise ModuleError.new("Neither of apache2ctl nor apachectl found. At least one apache control binary is necessary.")
    end

    private def ctl_m : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      remote_exec("#{Shell.quote_arg(ctl_binary)} -M")
    end

    private def run_threaded? : Bool
      result = remote_exec("#{Shell.quote_arg(ctl_binary)} -V")
      result[:stdout] =~ /threaded: *yes/ ? true : false
    end

    # Real 12.5.0's AnsibleModule runs _check_locale at init and leaves the
    # resulting LANG/LC_ALL/LC_MESSAGES in os.environ for every
    # run_command child; the newer 13.5.1 release is the one that
    # overwrites LANGUAGE/LC_ALL per command, and krikri must not carry
    # that release's forced C locale here (issue #2581).
    protected def module_locale_fallback? : Bool
      true
    end

    private def missing_param(name : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: "missing required arguments: #{name}")
    end

    class ModuleError < Exception
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::Apache2ModulePlugin.new(config)
plugin.run
