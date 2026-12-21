#!/usr/bin/env crystal
# community.general.easy_install - installs Python libraries via
# `easy_install`, optionally into a virtualenv. Full port of
# community.general 12.5.0's easy_install.py (issue #3139 audit):
# - argspec: name required, state [present, latest], virtualenv,
#   virtualenv_site_packages bool, virtualenv_command (default virtualenv),
#   executable (default easy_install); check mode is fully supported.
# - _get_easy_install: absolute executable verbatim; basename candidates
#   tried in get_bin_path order with the virtualenv's bin dir first (even
#   for the explicit virtualenv: "" -> "/bin" opt-dir quirk).
# - virtualenv_command is always resolved with get_bin_path(required=True)
#   when virtualenv is given, even if bin/activate already exists.
# - venv creation runs as `f"{virtualenv} {env}"` (shlex-split, cwd
#   tempfile.gettempdir()) and its rc/stderr accumulate into the final
#   failure rather than short-circuiting.
# - probe/install failure shapes: probe rc!=0 fails with probe stderr;
#   any accumulated rc!=0 fails with msg=err and cmd=null; empty msg is
#   refilled with 2.21's "Unknown error." brief.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/easy_install"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class EasyInstallPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Real's argument_spec (name => aliases), sorted for unsupported wording.
    SPEC = {
      "name"                     => [] of String,
      "state"                    => [] of String,
      "virtualenv"               => [] of String,
      "virtualenv_site_packages" => [] of String,
      "virtualenv_command"       => [] of String,
      "executable"               => [] of String,
    }

    # AnsibleModule sets run_command_environ_update for this module.
    COMMAND_ENV = {"LANGUAGE" => "C", "LC_ALL" => "C"}

    protected def bool_params : Array(String)
      ["virtualenv_site_packages"]
    end

    def execute : PluginResult
      if failure = validate_arguments
        return failure
      end

      name = str_param("name", "")
      state = str_param("state", PluginHelpers::EasyInstall::DEFAULT_STATE)
      virtualenv = virtualenv_param
      executable = str_param("executable", PluginHelpers::EasyInstall::DEFAULT_EXECUTABLE)
      virtualenv_command = str_param("virtualenv_command", PluginHelpers::EasyInstall::DEFAULT_VIRTUALENV_COMMAND)
      site_packages = true?(@params["virtualenv_site_packages"]?)
      check_mode = true?(@params["_ansible_check_mode"]?)
      arguments = PluginHelpers::EasyInstall.executable_arguments(state)

      rc = 0
      err = ""

      if virtualenv && !virtualenv.empty?
        resolved_venv = resolve_virtualenv_command(virtualenv_command)
        return resolved_venv if resolved_venv.is_a?(PluginResult)

        activate = PluginHelpers::EasyInstall.venv_activate_path(virtualenv)
        unless remote_path_exists?(activate)
          return PluginResult.new(changed: true, failed: false) if check_mode

          command = PluginHelpers::EasyInstall.venv_create_command(resolved_venv, virtualenv, site_packages)
          tokens = Shell.shlex_split(command)
          run = run_command_argv(tokens, cwd: Dir.tempdir)
          return run if run.is_a?(PluginResult)

          rc += run[:exit_code]
          err += run[:stderr]
        end
      end

      easy_install = resolve_easy_install(executable, virtualenv)
      return easy_install if easy_install.is_a?(PluginResult)

      probe = run_command_argv(PluginHelpers::EasyInstall.probe_argv(easy_install, arguments, name))
      return probe if probe.is_a?(PluginResult)
      if probe[:exit_code] != 0
        return failure_result(probe[:stderr], with_cmd: false)
      end

      changed = false
      unless PluginHelpers::EasyInstall.installed?(probe[:stdout])
        return PluginResult.new(changed: true, failed: false) if check_mode

        install = run_command_argv(PluginHelpers::EasyInstall.install_argv(easy_install, arguments, name))
        return install if install.is_a?(PluginResult)

        rc += install[:exit_code]
        err += install[:stderr]
        changed = true
      end

      return failure_result(err, with_cmd: true) if rc != 0

      PluginResult.new(changed: changed, failed: false,
        binary: easy_install, name: name,
        virtualenv: virtualenv.nil? ? JSON::Any.new(nil) : JSON::Any.new(virtualenv))
    end

    # AnsibleModule validation order: required -> types -> choices ->
    # unsupported (errors[0] only). Only virtualenv_site_packages has a
    # type that can fail; the bool check raises BoolParamError, which
    # BasePlugin surfaces verbatim.
    private def validate_arguments : PluginResult?
      unless @params.has_key?("name")
        return missing_required_error(["name"])
      end

      validate_bool_params!

      state = str_param("state", PluginHelpers::EasyInstall::DEFAULT_STATE)
      unless PluginHelpers::EasyInstall::STATE_CHOICES.includes?(state)
        return choices_error("state", PluginHelpers::EasyInstall::STATE_CHOICES, state)
      end

      validate_unsupported
    end

    private def validate_unsupported : PluginResult?
      unsupported = unsupported_param_keys(@params, SPEC)
      return nil if unsupported.empty?
      name = @params["_ansible_action_name"]? || "community.general.easy_install"
      unsupported_params_error(name, unsupported, SPEC)
    end

    # check_type_str view of an option that has a non-None default: an
    # explicit null becomes "" (not the default), containers become their
    # Python repr, and an absent key takes the default.
    private def str_param(key : String, default : String) : String
      return default unless @params.has_key?(key)
      return "" if explicit_null_param?(key)
      if native = non_string_param(key)
        return PluginHelpers::EasyInstall.check_type_str(native)
      end
      @params[key]
    end

    # virtualenv's spec has default None, so parameters.py skips type
    # conversion for an explicit null: it stays None rather than "".
    private def virtualenv_param : String?
      return nil unless @params.has_key?("virtualenv")
      return nil if explicit_null_param?("virtualenv")
      if native = non_string_param("virtualenv")
        return PluginHelpers::EasyInstall.check_type_str(native)
      end
      @params["virtualenv"]
    end

    private def failure_result(msg : String, with_cmd : Bool) : PluginResult
      if msg.empty?
        result = if with_cmd
                   PluginResult.new(changed: false, failed: true,
                     msg: "Task failed: Module failed: Unknown error.", cmd: JSON::Any.new(nil))
                 else
                   PluginResult.new(changed: false, failed: true,
                     msg: "Task failed: Module failed: Unknown error.")
                 end
        result.extra["_ansible_error_detail_plain"] = JSON::Any.new("Unknown error.")
        return result
      end

      if with_cmd
        PluginResult.new(changed: false, failed: true, msg: msg, cmd: JSON::Any.new(nil))
      else
        PluginResult.new(changed: false, failed: true, msg: msg)
      end
    end

    private def resolve_virtualenv_command(command : String) : String | PluginResult
      if command.starts_with?("/")
        return command if remote_executable_file?(command)
        return missing_binary_failure(command, missing_executable_search_paths.join(':'))
      end

      found, searched = PluginHelpers::GetBinPath.find(->(cmd : String) { remote_exec(cmd) }, command)
      return found if found
      missing_binary_failure(command, searched)
    end

    private def resolve_easy_install(executable : String, virtualenv : String?) : String | PluginResult
      return executable if executable.starts_with?("/")

      candidates = PluginHelpers::EasyInstall.candidate_basenames(executable)
      opt_dirs = PluginHelpers::EasyInstall.opt_dirs(virtualenv)
      found, searched = PluginHelpers::GetBinPath.find_many(
        ->(cmd : String) { remote_exec(cmd) }, candidates, opt_dirs)
      candidates.each do |basename|
        path = found[basename]?
        return path if path && !path.empty?
      end
      missing_binary_failure(candidates.first, searched)
    end

    private def missing_binary_failure(name : String, searched : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error(name, searched))
    end

    private def remote_path_exists?(path : String) : Bool
      remote_exec("test -e #{Process.quote(path)}")[:exit_code] == 0
    end

    private def remote_executable_file?(path : String) : Bool
      quoted = Process.quote(path)
      remote_exec("test -e #{quoted} && test ! -d #{quoted} && test -x #{quoted}")[:exit_code] == 0
    end

    # AnsibleModule.run_command's list/string execution: expand each word
    # (expandvars then expanduser), catch an exec that never starts with
    # run_command's OSError fail_json shape, otherwise run via the target
    # shell with the module's C locale.
    private def run_command_argv(argv : Array(String), cwd : String? = nil) : NamedTuple(exit_code: Int32, stdout: String, stderr: String) | PluginResult
      expanded = argv.map { |arg| expand_tilde(expand_dollar_vars(arg)) }
      path = task_environment.try(&.["PATH"]?) || ENV["PATH"]?

      if failure = PluginHelpers::RunCommandFailure.exec_check(expanded[0], path)
        errno, _reason = failure
        return PluginHelpers::RunCommandFailure.exec_failure(
          expanded[0], errno, PluginHelpers::RunCommandFailure.clean_args(expanded))
      end

      command = PluginHelpers::EasyInstall.shell_command(expanded)
      command = "cd #{Process.quote(cwd)} && #{command}" if cwd
      remote_exec(command, extra_env: COMMAND_ENV)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::EasyInstallPlugin.new(config)
plugin.run
