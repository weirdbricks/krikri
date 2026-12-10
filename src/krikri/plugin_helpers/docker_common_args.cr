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
        AnsibleArgValidation.mutually_exclusive_failure(params, COMMON_MUTUALLY_EXCLUSIVE + own_groups)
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
