require "../base_plugin"
require "./ansible_arg_validation"
require "./docker_client"

module Krikri
  module PluginHelpers
    # DockerCommonArgs - the argument-spec groups every community.docker
    # module inherits from _common_cli.py / _util.py, decided and worded in
    # ONE place. The plugins hand-roll their own merged-spec check order
    # (real's AnsibleModule owns it), so each used to carry its own copy of
    # these two checks and they drifted: docker_compose_v2(_pull) never
    # checked the docker_host|cli_context pair at all, so a task giving both
    # reached its own required_one_of gate instead and reported
    # "one of the following is required: definition, project_src" where real
    # reports the mutual exclusion (issue #2507).
    module DockerCommonArgs
      extend self

      # _common_cli.py prepends ("docker_host", "cli_context") to EVERY
      # CLI-client module's mutually_exclusive list, AHEAD of the module's
      # own groups (DOCKER_MUTUALLY_EXCLUSIVE is empty), so it is the
      # conflict check_mutually_exclusive reports first when several fire.
      COMMON_MUTUALLY_EXCLUSIVE = [%w[docker_host cli_context]]

      # _util.py's DOCKER_REQUIRED_TOGETHER is all-or-nothing, and
      # _common_cli.py's common argspec lets either member be spelled three
      # ways, so a cert without a key under any spelling is the same failure.
      CERT_PARAM_NAMES = %w[client_cert cert_path tls_client_cert]
      KEY_PARAM_NAMES  = %w[client_key key_path tls_client_key]

      # The module's own mutually_exclusive groups, appended after the
      # common one because real checks them in the merged spec's order.
      def mutually_exclusive_failure(params : Hash(String, String),
                                     own_groups : Array(Array(String)) = [] of Array(String)) : PluginResult?
        AnsibleArgValidation.mutually_exclusive_failure(
          docker_me_view(params), COMMON_MUTUALLY_EXCLUSIVE + own_groups)
      end

      # The parameter view real's ME check counts for the common pair:
      # _common_cli runs _handle_aliases and set_fallbacks over the
      # merged spec BEFORE check_mutually_exclusive, so `docker_url:`
      # counts as docker_host and a DOCKER_HOST env fallback (task
      # environment: overlay first, then this process's - the same
      # resolution DockerClient.resolved_docker_host uses for the
      # connection itself, issue #2676) fills docker_host in. Defaults
      # are NOT applied at this point in real, so nothing else is
      # injected; a key already present - even an explicitly null
      # docker_host:, which set_fallbacks' `param not in parameters`
      # guard leaves in place - counts by key presence downstream.
      private def docker_me_view(params : Hash(String, String)) : Hash(String, String)
        view = params.dup
        if !view.has_key?("docker_host") && view.has_key?("docker_url")
          view["docker_host"] = view["docker_url"]
        end
        unless view.has_key?("docker_host")
          if fallback = DockerClient.resolved_docker_host(view)
            view["docker_host"] = fallback
          end
        end
        view
      end

      def required_together_failure(params : Hash(String, String)) : PluginResult?
        has_cert = CERT_PARAM_NAMES.any? { |name| !params[name]?.nil? }
        has_key = KEY_PARAM_NAMES.any? { |name| !params[name]?.nil? }
        return nil if has_cert == has_key
        AnsibleArgValidation.required_together_error(DockerClient::COMMON_REQUIRED_TOGETHER)
      end
    end
  end
end
