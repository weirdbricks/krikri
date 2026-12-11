#!/usr/bin/env crystal
# community.rabbitmq.rabbitmq_plugin - full port of community.rabbitmq 1.6.0.
#
# This was a PROBE-ONLY port until issue #2631 (it came back that way for
# issue #2228, mrlesmithjr.rabbitmq on rocky: the collection module's
# get_bin_path("rabbitmq-plugins", required=True) probe is a task failure on a
# host without a RabbitMQ install, where the unavailable-module skip let the
# whole rest of the role run). A probe-only port answers a plain ok once the
# probe succeeds, so every host that HAS rabbitmq-plugins diverged: real lists
# the enabled plugins and enables/disables each one, reporting
# `changed`/`enabled`/`disabled`, and under --check it still runs that listing
# (get_all passes force_exec_in_check_mode) while skipping the changes.
#
# Transcribed from the 1.6.0 module source, function by function:
# RabbitMqPlugins.__init__'s prefix/PATH binary resolution, _exec's check-mode
# gate, get_all's `list -E -m` parse (a blank line ends the list),
# enable/disable's `--<broker_state> <name>` argv, main()'s
# enabled/disabled/new_only state machine, and every fail_json/exit_json
# shape. None of it needs a live broker - everything the module does is those
# three rabbitmq-plugins subcommands - so a fake binary on the task's PATH
# pins the whole surface against real ansible (see
# test/fixtures/divergence/2631-rabbitmq-plugin-cli).
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/ansible_splitlines"
require "../src/krikri/plugin_helpers/get_bin_path"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/shell"

module Krikri
  class RabbitmqPluginPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # community.rabbitmq.rabbitmq_plugin's argument_spec (1.6.0), name =>
    # aliases, in declaration order.
    SPEC = {
      "names"        => %w[name],
      "new_only"     => %w[],
      "state"        => %w[],
      "broker_state" => %w[],
      "prefix"       => %w[],
    }

    STATE_CHOICES        = %w[enabled disabled]
    BROKER_STATE_CHOICES = %w[online offline]

    # fail_json as the controller registers it: changed and failed first, then
    # exception, then the module's own keys in the order fail_json received
    # them (msg, plus run_command's cmd/rc/stdout/stderr and the *_lines
    # _return_formatted derives). Live-verified vs 2.21.6 - see the corpus
    # case's `| to_json` dumps.
    FAILURE_KEYS = %w[changed failed exception msg rc cmd stdout stderr stdout_lines stderr_lines]

    # run_command's OSError branch fail_jsons its kwargs in a different order
    # (rc, stdout, stderr, then the msg it is called with, then cmd), which the
    # registered result reflects - live-verified vs 2.21.6 (a `prefix:` tree
    # with a bin/ but no rabbitmq-plugins in it).
    EXEC_FAILURE_KEYS = %w[changed failed exception msg rc stdout stderr cmd stdout_lines stderr_lines]

    # exit_json(changed=..., enabled=..., disabled=...) as registered.
    SUCCESS_KEYS = %w[changed failed enabled disabled]

    # main()'s names.split(','): Python keeps interior AND trailing empty
    # members (Crystal's split drops trailing ones), and a trailing empty
    # member really is enabled as an empty plugin name.
    NAMES_SEPARATOR = ','

    protected def bool_params : Array(String)
      %w[new_only]
    end

    @check_mode = false
    @broker_state = "online"
    @new_only = false

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      @check_mode = true?(@params["_ansible_check_mode"]?)
      @broker_state = defaulted_param("broker_state", "online")
      @new_only = bool_param("new_only", false)
      state = defaulted_param("state", "enabled")

      binary = broker_binary
      return binary.as(PluginResult) if binary.is_a?(PluginResult)

      listing = get_all(binary)
      return listing.as(PluginResult) if listing.is_a?(PluginResult)
      enabled_plugins = listing.as(Array(String))

      names = names_param.split(NAMES_SEPARATOR, remove_empty: false)
      enabled = [] of String
      disabled = [] of String

      failure = if state == "enabled"
                  enable_state(binary, enabled_plugins, names, enabled, disabled)
                else
                  disable_state(binary, enabled_plugins, names, disabled)
                end
      return failure if failure

      result = PluginResult.new(changed: !enabled.empty? || !disabled.empty?, failed: false,
        failed_flag: false, key_order: SUCCESS_KEYS)
      result.extra["enabled"] = JSON.parse(enabled.to_json)
      result.extra["disabled"] = JSON.parse(disabled.to_json)
      result
    end

    # main()'s state == 'enabled' branch: unless new_only, every enabled plugin
    # the names list leaves out is disabled first, then every listed name that
    # is not enabled yet is enabled.
    private def enable_state(binary : String, enabled_plugins : Array(String), names : Array(String),
                             enabled : Array(String), disabled : Array(String)) : PluginResult?
      unless @new_only
        enabled_plugins.each do |plugin|
          # A list line carrying a space is a node/version detail line, not a
          # plugin name - real never disables one.
          next if plugin.includes?(" ")
          next if names.includes?(plugin)
          if failure = disable_plugin(binary, plugin)
            return failure
          end
          disabled << plugin
        end
      end
      names.each do |name|
        next if enabled_plugins.includes?(name)
        if failure = enable_plugin(binary, name)
          return failure
        end
        enabled << name
      end
      nil
    end

    # main()'s other branch (any state that is not 'enabled', i.e. 'disabled'
    # after the choices check): disable the enabled plugins the names list
    # names, verbatim - there is no " " guard on this side.
    private def disable_state(binary : String, enabled_plugins : Array(String), names : Array(String),
                              disabled : Array(String)) : PluginResult?
      enabled_plugins.each do |plugin|
        next unless names.includes?(plugin)
        if failure = disable_plugin(binary, plugin)
          return failure
        end
        disabled << plugin
      end
      nil
    end

    # AnsibleModule construction: the required check first, then the type and
    # value checks in spec order, unsupported params LAST - real surfaces only
    # the first error, so a task carrying both a typo and no `names:` fails
    # "missing required arguments: names".
    private def validate_arguments : PluginResult?
      resolve_param_aliases!(SPEC)

      unless param_given?("names")
        return missing_required_error(["names"])
      end

      begin
        validate_bool_params!
      rescue error : BoolParamError
        return failure_result(error.message || "")
      end

      # An explicit null `state:`/`broker_state:` is not the spec default in
      # real (AnsibleModule never re-defaults a key the task spelled out): it
      # reaches the choices check as None and fails there.
      if (state = param("state")) && !STATE_CHOICES.includes?(state)
        return choices_error("state", STATE_CHOICES, state)
      end

      if (broker_state = param("broker_state")) && !BROKER_STATE_CHOICES.includes?(broker_state)
        return choices_error("broker_state", BROKER_STATE_CHOICES, broker_state)
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # Real's AnsibleModule self._name is the task's own action string, so its
    # unsupported-parameters message quotes the SOURCE spelling: an FQCN task
    # prints the FQCN while a `collections:`-scoped bare `rabbitmq_plugin:`
    # prints the bare name.
    private def invoked_module_name : String
      @params["_ansible_action_name"]? || @params["_module_name"]? ||
        "community.rabbitmq.rabbitmq_plugin"
    end

    private def param(key : String) : String?
      @params[key]?
    end

    # Python's `module.params[key]` after AnsibleModule._set_defaults.
    private def defaulted_param(key : String, default : String) : String
      return default unless param_given?(key)
      param(key) || default
    end

    private def bool_param(key : String, default : Bool) : Bool
      return default unless param_given?(key)
      true?(param(key), default)
    end

    # main()'s names.split(',') source string; an explicitly-null `names:`
    # already failed the required check.
    private def names_param : String
      param("names") || ""
    end

    # RabbitMqPlugins.__init__'s binary resolution: a `prefix:` tree that has
    # a bin/ or sbin/ directory is used verbatim and never consults PATH,
    # anything else (an empty prefix included) falls back to
    # get_bin_path("rabbitmq-plugins", required=True).
    private def broker_binary : String | PluginResult
      prefix = param("prefix")
      if prefix && !prefix.empty?
        {"bin", "sbin"}.each do |subdir|
          dir = File.join(prefix, subdir)
          return File.join(dir, "rabbitmq-plugins") if Dir.exists?(dir)
        end
        # No such path exists.
        return failure_result("No binary folder in prefix #{prefix}")
      end

      find_required_binary("rabbitmq-plugins") ||
        failure_result(PluginHelpers::GetBinPath.missing_executable_error("rabbitmq-plugins", @bin_searched_paths))
    end

    private record CommandRun, entries : Array(String), failure : PluginResult?

    # RabbitMqPlugins._exec: in check mode only a forced call reaches the
    # binary (get_all is the only caller that forces), everything else answers
    # an empty list without running anything.
    private def run_plugins(binary : String, args : Array(String), force_exec_in_check_mode : Bool) : CommandRun
      if @check_mode && !force_exec_in_check_mode
        return CommandRun.new([] of String, nil)
      end

      cmd = [binary] + args
      joined = cmd.map { |arg| Shell.quote_arg(arg) }.join(' ')
      # run_command spawns the argv directly, so a binary that cannot be exec'd
      # is its own OSError branch ("Error executing command." with the errno
      # and the Python b'<exe>' repr) - never a shell's "not found". A prefix
      # tree with a bin/ but no rabbitmq-plugins inside it is exactly that.
      if errno_reason = PluginHelpers::RunCommandFailure.exec_check(binary, task_environment.try(&.["PATH"]?))
        return CommandRun.new([] of String,
          PluginHelpers::RunCommandFailure.exec_failure_detail(binary, errno_reason[0], joined,
            key_order: EXEC_FAILURE_KEYS))
      end

      result = remote_exec(joined)
      unless result[:exit_code] == 0
        failure = PluginHelpers::RunCommandFailure.nonzero_exit(joined, result[:exit_code],
          result[:stdout], result[:stderr])
        failure.key_order = FAILURE_KEYS
        return CommandRun.new([] of String, failure)
      end
      CommandRun.new(PluginHelpers::AnsibleSplitlines.split(result[:stdout]), nil)
    end

    # get_all: `list -E -m`, one plugin name per line, ending at the first
    # blank line.
    private def get_all(binary : String) : Array(String) | PluginResult
      run = run_plugins(binary, ["list", "-E", "-m"], true)
      return run.failure.as(PluginResult) if run.failure

      plugins = [] of String
      run.entries.each do |plugin|
        break if plugin.empty?
        plugins << plugin
      end
      plugins
    end

    private def enable_plugin(binary : String, name : String) : PluginResult?
      run_plugins(binary, ["enable", "--#{@broker_state}", name], false).failure
    end

    private def disable_plugin(binary : String, name : String) : PluginResult?
      run_plugins(binary, ["disable", "--#{@broker_state}", name], false).failure
    end

    private def failure_result(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg,
        key_order: %w[changed failed exception msg])
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::RabbitmqPluginPlugin.new(config)
plugin.run
