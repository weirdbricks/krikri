#!/usr/bin/env crystal
# community.general.cpanm - installs Perl modules via `cpanm`. Behavior
# matched to the Ansible module (systemli.spamassasin's dmarc.yml runs it):
# - mode=new (the default since community.general 9.0.0) refuses
#   name+from_path together and folds `version` into the package spec;
#   mode=compatibility is the old behavior, where `name` is probed with
#   `perl -le 'use <name>; print "OK";'` (a .tar.gz name is never
#   "installed") and skipped when present. mode=new only probes when the
#   caller passes a separate name_check.
# - mode=compatibility is deprecated (community.general 13.0.0 removed it),
#   and the module records that on every result and in the callback's
#   [DEPRECATION WARNING] block.
# - `pkg` is an alias of `name`, an `executable:` containing "/" is run
#   verbatim instead of searched for, and required_one_of counts a PRESENT
#   key - so an explicitly empty name:/from_path: still runs.
# - changed is rc==0 and no "is up to date" in cpanm's output.
# - failure carries cmd (run_command's sanitized, shlex-quoted argv), rc,
#   stdout and stderr, with msg being cpanm's stderr.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/cpanm"
require "../src/krikri/plugin_helpers/run_command_failure"

module Krikri
  class CpanmPlugin < BasePlugin
    # AnsibleModule.run_command pins the locale to C for every exec the
    # module makes, so perl never prints its "Setting locale failed"
    # warnings into the captured stderr.
    LOCALE_ENV = "LANGUAGE=C LC_ALL=C LC_MESSAGES=C "

    # module.deprecate("'mode=compatibility' is deprecated, use 'mode=new'
    # instead", version="13.0.0", collection_name="community.general"): the
    # entry text and the sentence Display.deprecated appends to it.
    COMPAT_DEPRECATION      = "'mode=compatibility' is deprecated, use 'mode=new' instead"
    COMPAT_DEPRECATION_TEXT = "#{COMPAT_DEPRECATION}. This feature will be removed from collection 'community.general' version 13.0.0."

    # The resolved cpanm and the version __init_module__ reads back from
    # it; both land in every result the module exits with afterwards.
    private record Binary, path : String, version : String

    # cpanm.py's argument_spec aliases. Resolved at construction so a `pkg:`
    # spelling reaches the command and the registered `name` as the
    # canonical key, the way AnsibleModule's _handle_aliases leaves it.
    PARAM_ALIASES = {"name" => ["pkg"]}

    def initialize(config : JSON::Any)
      super(config)
      resolve_param_aliases!(PARAM_ALIASES)
    end

    def execute : PluginResult
      mode = @params["mode"]?.presence || PluginHelpers::Cpanm::DEFAULT_MODE

      if failure = validation_failure(mode)
        return failure
      end

      # __init_module__ deprecates mode=compatibility right after its own
      # name_check check and before cpanm is looked up, so every later
      # result - success, cpanm's own failure, the missing-binary and
      # version-probe failures alike - carries the entry.
      deprecated = mode == "compatibility"

      binary = resolve_cpanm
      return noted_deprecation(binary, deprecated) if binary.is_a?(PluginResult)

      version = @params["version"]?
      locallib = raw_param("locallib")
      probe = installed_probe(mode, raw_param("name"), @params["name_check"]?.presence,
        version, locallib)
      return noted_deprecation(probe, deprecated) if probe.is_a?(PluginResult)
      return noted_deprecation(success_result(false, binary), deprecated) if probe

      spec = package_spec(mode, version, binary)
      return noted_deprecation(spec, deprecated) if spec.is_a?(PluginResult)
      noted_deprecation(install(spec, binary, locallib), deprecated)
    end

    # A param's value with Python's None-vs-"" distinction kept: nil when the
    # task never gave it (or gave null - see BasePlugin#param_given?), "" when
    # it gave an empty string. The module body reads every option this way:
    # required_one_of counts the key's presence, an empty locallib/mirror still
    # reaches cpanm as as_opt_val's empty argument, and an empty name is a
    # value cpanm is asked to install rather than a missing param.
    private def raw_param(key : String) : String?
      param_given?(key) ? @params[key]? : nil
    end

    # module.deprecate()'s two shapes: the structured `deprecations` entry
    # the registered result carries (real appends it to every result after
    # that point) and the console text the callback prints once per run,
    # which this engine reads out of the `_ansible_core_deprecations`
    # marker (the same two-key convention ModuleUtilsDeprecations and
    # locale_gen use). Live-verified against ansible-core 2.21.6 +
    # community.general 12.5.0.
    private def noted_deprecation(result : PluginResult, deprecated : Bool) : PluginResult
      return result unless deprecated

      result.extra["deprecations"] = JSON::Any.new([JSON::Any.new({
        "msg"             => JSON::Any.new(COMPAT_DEPRECATION),
        "collection_name" => JSON::Any.new("community.general"),
        "version"         => JSON::Any.new("13.0.0"),
        "deprecator"      => JSON::Any.new({
          "resolved_name" => JSON::Any.new("community.general"),
          "type"          => JSON::Any.new(nil),
        }),
      })])
      result.extra["_ansible_core_deprecations"] = JSON::Any.new([JSON::Any.new(COMPAT_DEPRECATION_TEXT)])
      result
    end

    # The three checks Ansible runs before cpanm is even looked up, in
    # their real order: AnsibleModule's argument-spec validation, the skip
    # of a module without check-mode support, then the module's own
    # __init_module__ argument checks. required_one_of counts a PRESENT key
    # (`parameters[name] is None` is the test), so an explicitly empty
    # name:/from_path: satisfies it - the module body's own checks below
    # are the ones that use Python truthiness.
    private def validation_failure(mode : String) : PluginResult?
      unless param_given?("name") || param_given?("from_path")
        return PluginResult.new(changed: false, failed: true,
          msg: "one of the following is required: name, from_path")
      end
      unless PluginHelpers::Cpanm::MODES.includes?(mode)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of mode must be one of: #{PluginHelpers::Cpanm::MODES.join(", ")}, got: #{mode}")
      end
      return check_mode_skip if true?(@params["_ansible_check_mode"]?)
      if error = PluginHelpers::Cpanm.argument_error(mode, raw_param("name").presence,
           raw_param("from_path").presence, @params["name_check"]?.presence)
        return module_helper_failure(error)
      end
      nil
    end

    # cpanm declares check_mode: support: none, and AnsibleModule skips
    # such a module after argument-spec validation but before any module
    # body runs. The registered result carries an explicit failed: false
    # (Ansible's controller-side _return_formatted backfill), so a later
    # `kpg_task_0 is succeeded` sees the key defined.
    private def check_mode_skip : PluginResult
      invoked = @params["_module_name"]? || "community.general.cpanm"
      PluginResult.new(changed: false, failed: false, skipped: true, failed_flag: true,
        msg: "remote module (#{invoked}) does not support check mode")
    end

    # get_bin_path(required=True) for the executable, then
    # __init_module__'s `cpanm --version` version parse. A command that
    # contains "/" is used VERBATIM (CmdRunner's `os.path.isabs(_cmd) or
    # "/" in _cmd`), so no search happens and a path that cannot be exec'd
    # fails at the --version run with run_command's OSError shape instead
    # of get_bin_path's message - the shape a playbook's `executable:`
    # pointing at a plain work file gets.
    private def resolve_cpanm : Binary | PluginResult
      executable = @params["executable"]?.presence || "cpanm"
      cpanm = if executable.includes?('/')
                executable
              else
                found = find_required_binary(executable)
                return PluginResult.new(changed: false, failed: true,
                  msg: missing_executable_message(executable)) unless found
                found
              end

      version_cmd = PluginHelpers::Cpanm.reported_command([cpanm, "--version"])
      if unexecutable = PluginHelpers::RunCommandFailure.exec_check(cpanm, task_environment.try(&.["PATH"]?))
        return PluginHelpers::RunCommandFailure.exec_failure(cpanm, unexecutable[0], version_cmd)
      end
      probed = remote_exec(LOCALE_ENV + version_cmd)
      if probed[:exit_code] != 0
        return PluginHelpers::RunCommandFailure.nonzero_exit(version_cmd,
          probed[:exit_code], probed[:stdout], probed[:stderr])
      end
      first_line = probed[:stdout].lines.first? || ""
      unless version_match = first_line.match(/version\s+([\d\.]+)\s/)
        return module_helper_failure(
          "Failed to determine version number. First line of output: #{first_line}", binary: cpanm)
      end
      Binary.new(cpanm, version_match[1])
    end

    # mode=new only checks an explicitly named name_check module;
    # compatibility mode probes `name` itself and skips the install when
    # the module is already loadable. The probe's own CmdRunner resolves
    # `perl` with get_bin_path(required=True) before it runs, so a target
    # without perl fails the task instead of answering "not installed".
    private def installed_probe(mode : String, name : String?, name_check : String?,
                                version : String?, locallib : String?) : Bool | PluginResult
      # compatibility mode probes `v.name` itself, and an empty one really is
      # probed (`use ;` just fails); mode=new probes name_check only when it
      # is truthy.
      probe_name = mode == "new" ? name_check : name
      return false unless probe_name && PluginHelpers::Cpanm.probe_target?(probe_name)
      perl = find_required_binary(PluginHelpers::Cpanm::PROBE_BINARY)
      unless perl
        return PluginResult.new(changed: false, failed: true,
          msg: missing_executable_message(PluginHelpers::Cpanm::PROBE_BINARY))
      end
      probe = PluginHelpers::Cpanm.probe_command(probe_name, version, locallib, perl)
      remote_exec(probe)[:exit_code] == 0
    end

    # sanitize_pkg_spec_version, called only in mode=new (compatibility
    # mode takes the param verbatim). The spec is None when neither
    # from_path nor name carried a value - real then hands None straight
    # to cpanm's as_list, which drops it, and its own `.endswith` on None
    # crashes the module once a version asks for the sanitising.
    private def package_spec(mode : String, version : String?,
                             binary : Binary) : String? | PluginResult
      spec = raw_param("from_path").presence ? raw_param("from_path") : raw_param("name")
      return spec unless mode == "new" && !version.nil?
      unless spec
        return module_helper_failure("Module failed with exception: 'NoneType' object has no attribute 'endswith'",
          binary: binary.path, cpanm_version: binary.version)
      end
      directory = !spec.ends_with?(".tar.gz") && directory?(spec)
      if error = PluginHelpers::Cpanm.spec_version_error(spec, version, directory)
        return module_helper_failure(error, binary: binary.path, cpanm_version: binary.version)
      end
      # version[0] on the empty string is the module's second uncaught
      # exception; the .git branch above only ever prepends "@".
      if version.empty? && !spec.ends_with?(".git")
        return module_helper_failure("Module failed with exception: string index out of range",
          binary: binary.path, cpanm_version: binary.version)
      end
      PluginHelpers::Cpanm.versioned_spec(spec, version)
    end

    private def install(spec : String?, binary : Binary, locallib : String?) : PluginResult
      argv = PluginHelpers::Cpanm.install_argv(binary.path, spec,
        true?(@params["notest"]?), locallib, raw_param("mirror"),
        true?(@params["mirror_only"]?), true?(@params["installdeps"]?),
        tri_bool("install_recommendations"), tri_bool("install_suggestions"))
      result = remote_exec(LOCALE_ENV + argv.map { |token| Process.quote(token) }.join(" "))
      return install_failure(argv, result) if result[:exit_code] != 0
      success_result(PluginHelpers::Cpanm.changed?(result[:exit_code], result[:stdout], result[:stderr]),
        binary)
    end

    private def install_failure(argv : Array(String),
                                result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : PluginResult
      failure = PluginHelpers::RunCommandFailure.nonzero_exit(PluginHelpers::Cpanm.reported_command(argv),
        result[:exit_code], result[:stdout], result[:stderr])
      # nonzero_exit leaves the *_lines empty for the display layer to
      # fill, which it does not for a looped item's failed line; ansible's
      # failure dict carries the real splits.
      failure.extra["stdout_lines"] = JSON::Any.new(result[:stdout].lines.map { |line| JSON::Any.new(line) })
      failure.extra["stderr_lines"] = JSON::Any.new(result[:stderr].lines.map { |line| JSON::Any.new(line) })
      failure
    end

    # exit_json(changed=, **output) where output is the module's output
    # params (name, version) plus the vars __init_module__ set afterwards
    # (binary, cpanm_version) - VarDict.set defaults output=True.
    private def success_result(changed : Bool, binary : Binary) : PluginResult
      params = output_params(binary.path, binary.version)
      result = PluginResult.new(changed: changed, failed: false, failed_flag: false,
        key_order: ["changed", "failed"] + params.keys)
      params.each { |key, value| result.extra[key] = value }
      result
    end

    # module_fails_on_exception's failure shape: fail_json(msg=,
    # exception=, output=self.output, vars=self.vars.output(), **output).
    # Only output-flagged vars reach the dicts: name/version always, plus
    # binary/cpanm_version once __init_module__ has resolved and probed
    # cpanm. `diff` is appended to `output` (--diff) and spread at top
    # level like any other output var; the callback drops it from dumps.
    private def module_helper_failure(msg : String, binary : String? = nil,
                                      cpanm_version : String? = nil) : PluginResult
      vars = output_params(binary, cpanm_version)
      output = vars.dup
      output["diff"] = JSON::Any.new({} of String => JSON::Any) if diff_mode?

      result = PluginResult.new(changed: false, failed: true, msg: msg,
        key_order: ["output", "vars"] + output.keys + ["failed", "msg", "changed", "exception"])
      result.extra["output"] = JSON::Any.new(output)
      result.extra["vars"] = JSON::Any.new(vars)
      output.each { |key, value| result.extra[key] = value }
      result
    end

    # The module's output dict in its real wire order: the output-flagged
    # argument_spec params (name, version) first, then the vars
    # __init_module__ sets later (binary, cpanm_version).
    private def output_params(binary : String? = nil, cpanm_version : String? = nil) : Hash(String, JSON::Any)
      params = Hash(String, JSON::Any).new
      {"name", "version"}.each { |key| params[key] = output_param(key) }
      params["binary"] = JSON::Any.new(binary) if binary
      params["cpanm_version"] = JSON::Any.new(cpanm_version) if cpanm_version
      params
    end

    # Ansible params are always present (an unset one is None), so the dump
    # carries "name": null rather than omitting it - and an explicitly
    # empty name:/version: stays "" (real's VarDict copies the value, it
    # does not fold it to None).
    private def output_param(key : String) : JSON::Any
      return JSON::Any.new(nil) unless param_given?(key)
      JSON::Any.new(@params[key])
    end

    # A tri-state bool arg (cmd_runner_fmt.as_bool(.., ignore_none=True)):
    # nil when the playbook did not pass it.
    private def tri_bool(key : String) : Bool?
      raw = @params[key]?.presence
      raw ? true?(raw) : nil
    end

    private def directory?(path : String) : Bool
      remote_exec("test -d #{Process.quote(path)}")[:exit_code] == 0
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::CpanmPlugin.new(config)
plugin.run
