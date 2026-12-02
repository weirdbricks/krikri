#!/usr/bin/env crystal
# community.rabbitmq.rabbitmq_plugin - probe-only port (issue #2228).
#
# mrlesmithjr.rabbitmq's `rabbitmq_plugins | installing plugin(s)` task runs
# community.rabbitmq.rabbitmq_plugin on a host that has no rabbitmq-server
# installed. Real ansible executes the collection module, whose RabbitMqPlugins
# constructor calls get_bin_path("rabbitmq-plugins", required=True) before any
# plugin work, so the task fails with
# `Failed to find required executable "rabbitmq-plugins" in paths: ...` and
# the host drops out of the play (exit 2). krikri had no plugin for it (the
# port was removed in #1753), so the task took the graceful unavailable-module
# skip - `skipping:`, exit 4 with a "uses unimplemented plugin" line - the play
# carried on, and every later task diverged.
#
# Ported here: the module's AnsibleModule argument-validation surface and the
# get_bin_path probe, including main()'s branches that decide whether the probe
# runs at all (a `prefix:` pointing at a tree with no bin/ or sbin/ fails with
# the module's own message instead).
#
# NOT ported: everything behind a successful probe (listing the enabled plugins
# and enabling/disabling them through `rabbitmq-plugins`). That work only
# happens on a host that already has a RabbitMQ install, and the probe failure
# is the whole observable surface on the hosts this engine targets. A task
# there answers ok/changed=false where real reports the real work - revisit if
# a round lands on a rabbitmq-server host.
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/get_bin_path"

module Krikri
  class RabbitmqPluginPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # community.rabbitmq.rabbitmq_plugin's argument_spec, name => aliases, in
    # declaration order.
    SPEC = {
      "names"        => %w[name],
      "new_only"     => %w[],
      "state"        => %w[],
      "broker_state" => %w[],
      "prefix"       => %w[],
    }

    STATE_CHOICES        = %w[enabled disabled]
    BROKER_STATE_CHOICES = %w[online offline]

    protected def bool_params : Array(String)
      %w[new_only]
    end

    def execute : PluginResult
      if error = validate_arguments
        return error
      end

      if prefix = @params["prefix"]?
        unless prefix.empty?
          return broker_binary_path(prefix)
        end
      end

      probe_rabbitmq_plugins
    end

    # AnsibleModule construction: the required check first, then the type and
    # value checks in spec order, unsupported params LAST - real surfaces only
    # the first error, so a task carrying both a typo and no `names:` fails
    # "missing required arguments: names".
    private def validate_arguments : PluginResult?
      unless @params["names"]? || @params["name"]?
        return missing_required_error(["names"])
      end

      begin
        validate_bool_params!
      rescue error : BoolParamError
        return PluginResult.new(changed: false, failed: true, msg: error.message || "")
      end

      state = @params["state"]?
      if state && !STATE_CHOICES.includes?(state)
        return choices_error("state", STATE_CHOICES, state)
      end

      broker_state = @params["broker_state"]?
      if broker_state && !BROKER_STATE_CHOICES.includes?(broker_state)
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

    # RabbitMqPlugins.__init__'s prefix branch: the module accepts a tree that
    # has a bin/ or sbin/ directory and never looks at PATH, and fails with
    # its own message when neither exists.
    private def broker_binary_path(prefix : String) : PluginResult
      {"bin", "sbin"}.each do |subdir|
        return success if Dir.exists?(File.join(prefix, subdir))
      end
      PluginResult.new(changed: false, failed: true,
        msg: "No binary folder in prefix #{prefix}")
    end

    # get_bin_path("rabbitmq-plugins", required=True)
    private def probe_rabbitmq_plugins : PluginResult
      return success if find_required_binary("rabbitmq-plugins")
      PluginResult.new(changed: false, failed: true,
        msg: PluginHelpers::GetBinPath.missing_executable_error("rabbitmq-plugins", @bin_searched_paths))
    end

    # Post-probe surface unported (see header): the module reports its own
    # unchanged result here.
    private def success : PluginResult
      PluginResult.new(changed: false, failed: false)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::RabbitmqPluginPlugin.new(config)
plugin.run
