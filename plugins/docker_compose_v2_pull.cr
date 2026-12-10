#!/usr/bin/env crystal
# community.docker.docker_compose_v2_pull - pulls a Docker Compose
# project's images via the `docker compose pull` CLI, matched to
# community.docker's docker_compose_v2_pull module (frack113.
# ludus_ghosts_server's "Pull images" task: krikri dropped it as an
# unimplemented plugin and ran on, where real ran the module and failed
# the task, flipping the recap and the exit code).
#
# Mirrors the Ansible module's PullManager:
#   - policy (always|missing)     -> `--policy <v>` unless always
#   - ignore_buildable            -> `--ignore-buildable` (Compose >= 2.15.0)
#   - ignore_pull_failures        -> `--ignore-pull-failures`
#   - include_deps                -> `--include-deps`
#   - services                    -> positional after `--` (always appended)
#   - check_mode                  -> `--dry-run`, and service-level pull
#     events then COUNT as changes (real ignores them outside check mode
#     unless policy=missing), which is why a dry-run pull reports changed
#   - changed/actions/failed come from the CLI's own stderr event lines,
#     exactly as in docker_compose_v2 - both modules run the one
#     BaseComposeManager from module_utils/_compose_v2.py, so the
#     machinery lives once in plugin_helpers/compose_v2_base.cr.
#
# A successful pull registers changed/actions/stdout/stderr and NO
# containers/images (only docker_compose_v2's managers list them).
require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/docker_client"
require "../src/krikri/plugin_helpers/docker_cli_probe"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/compose_v2_base"

module Krikri
  class DockerComposeV2PullPlugin < PluginHelpers::ComposeV2BasePlugin
    include PluginHelpers::AnsibleArgValidation

    POLICY_CHOICES = %w[always missing]

    def execute : PluginResult
      check_mode = true?(@params["_ansible_check_mode"]?)
      policy = @params["policy"]? || "always"
      # AnsibleModule validation order (arg_spec.ArgumentSpecValidator
      # .validate): mutually_exclusive -> type conversion -> choices ->
      # required_together -> required_one_of -> required_by.
      if err = validate_mutually_exclusive
        return err
      end

      if err = validate_choices(policy)
        return err
      end

      if err = validate_required_together
        return err
      end

      if err = resolve_project
        return err
      end

      # Real constructs its DockerCLIClient (common_cli.py) before any
      # manager logic - get_bin_path('docker'), then `docker --host ...
      # version --format '{{ json . }}'` through run_command(check_rc=True).
      probe = PluginHelpers::DockerCliProbe.probe(->(cmd : String) { remote_exec(cmd) }, @params["docker_cli"]?, PluginHelpers::DockerClient.resolved_docker_host(@params), @params["cli_context"]?)
      if failure = probe.failure
        return probe_failure_result(failure)
      end
      @resolved_cli = probe.cli

      if err = validate_compose_version
        return err
      end

      # Ansible module's validation order: project dir first, then files.
      if err = validate_project_files
        return err
      end

      # PullManager.__init__'s own minimum-version gates, which run after
      # the project checks above.
      if err = validate_policy_support(policy, probe.cli)
        return err
      end

      result = run_command(pull_cmd(check_mode, policy),
        ignore_pulls: policy != "missing" && !check_mode, ignore_builds: false, check_mode: check_mode)
      return result if result.failed?
      result.key_order = SUCCESS_KEY_ORDER
      result
    end

    private def validate_choices(policy : String) : PluginResult?
      return nil if POLICY_CHOICES.includes?(policy)
      PluginResult.new(changed: false, failed: true,
        msg: "value of policy must be one of: #{POLICY_CHOICES.join(", ")}, got: #{policy}")
    end

    # PullManager.__init__'s version gates: a non-default policy needs
    # Compose 2.22.0 (docker/compose#10981) and --ignore-buildable needs
    # 2.15.0 (docker/compose#10134). The probed version is empty when the
    # `compose version` probe itself failed - real then fails the same
    # version comparison, but krikri follows the sibling plugin's
    # convention of letting the real command surface its own error.
    private def validate_policy_support(policy : String, cli : String) : PluginResult?
      return nil if @compose_version.empty?
      if policy != "always" && compose_version_lt(@compose_version, "2.22.0")
        return PluginResult.new(changed: false, failed: true,
          msg: "A pull policy other than always is only supported since Docker Compose 2.22.0. #{cli} has version #{@compose_version}")
      end
      if true?(@params["ignore_buildable"]?) && compose_version_lt(@compose_version, "2.15.0")
        return PluginResult.new(changed: false, failed: true,
          msg: "--ignore-buildable is only supported since Docker Compose 2.15.0. #{cli} has version #{@compose_version}")
      end
      nil
    end

    # Ansible module's get_pull_cmd - the trailing `--` is unconditional
    # (real appends it whether or not services were named).
    private def pull_cmd(check_mode : Bool, policy : String) : Array(String)
      args = ["pull"]
      args << "--policy" << policy unless policy == "always"
      args << "--ignore-buildable" if true?(@params["ignore_buildable"]?)
      args << "--ignore-pull-failures" if true?(@params["ignore_pull_failures"]?)
      args << "--include-deps" if true?(@params["include_deps"]?)
      args << "--dry-run" if check_mode
      args << "--"
      args.concat(split_list(@params["services"]?))
      args
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::DockerComposeV2PullPlugin.new(config)
plugin.run
