require "json"
require "base64"
require "digest/md5"
require "colorize"
require "file_utils"
require "./own_process_group"
require "./bigint_json"
require "./remote_staging"
require "./ssh_manager"
require "./local_plugin_daemon"
require "./local_executor"
require "./passwords"
require "./connection_settings"
require "./playbook_parser"
require "./runtime_plugin_registry"
require "./shell"
require "./inventory_parser"
require "./task_executor/output_routing"
require "./action_plugin_manager"
require "./connection_plugin_loader"
require "./connection_type_loader"
require "./run_options"
require "./timing_profile"
require "./become_messages"
require "./ssh_unreachable_msg"

module Krikri
  # A registered plugin has no binary this run can use - the common
  # ancestor of the two reasons why: the target's platform has no
  # per-platform build (PluginArchUnsupportedError), or the plugin's own
  # file is not there at all (PluginBinaryNotFoundError). Both mean "the
  # controller has nothing it can run here", never a reachability problem,
  # and both take the same clean failed-task path with a message naming
  # what is missing - so the rescue sites ask for this, not for either
  # subclass.
  class PluginUnavailableError < Exception
  end

  # Issue #1 (arch awareness) - raised when a remote target reports a
  # CPU architecture this controller's plugin binaries were not built for
  # and no binaries for that architecture exist next to the running
  # executable. Deliberately its own exception class rather than a plain
  # Exception (or a transport failure): the batch pre-upload pass and the
  # per-task paths both special-case it into one clean, actionable fatal
  # ("no aarch64 plugin binaries ...") instead of the exec-format
  # failure the uploaded binary would otherwise produce on the target,
  # and instead of being misbooked as UNREACHABLE (the host is reachable
  # - the controller just has nothing it can run on it).
  class PluginArchUnsupportedError < PluginUnavailableError
  end

  # An external plugin (issue #1755) is registered but the file the current
  # resolution needs (the flat controller-platform binary, or the target's
  # plugins-<key>/ one) does not exist. Unlike a built-in plugin, whose
  # binaries ./build.sh always produced, this can legitimately happen at run
  # time - a root may carry only some of a plugin's platform builds.
  class PluginBinaryNotFoundError < PluginUnavailableError
  end

  # The remote staging tree refused the ownership/symlink hardening check
  # (issue #2849, made portable for BSD/macOS in #3583). Its own class so
  # the lazy-upload paths can book the host UNREACHABLE instead of letting
  # a plain Exception end the run with a Crystal backtrace.
  class PluginStagingRefusalError < Exception
    PREFIX = "Refusing to use plugin staging dir "

    # The refusal is krikri's own hardening verdict from a host that answered,
    # not a transport error - callers surfacing it must not add ssh's lead.
    def self.refusal_text?(detail : String) : Bool
      detail.strip.starts_with?(PREFIX)
    end
  end

  # Plugin Manager - Handles plugin execution locally or remotely
  # For remote hosts, uploads plugin binary and executes it there
  class PluginManager
    # Set verbose mode
    def self.verbose=(value : Bool)
      @@verbose = value
    end

    # Unreachable result shape for a staging-dir refusal on a lazy upload:
    # the pre-upload pass already books any exception as UNREACHABLE, and
    # per-task/loop paths must produce the same result so other hosts go on.
    def self.staging_refusal_unreachable_result(ex : PluginStagingRefusalError, _vars : Hash(String, JSON::Any)?, _host : Host) : JSON::Any
      staging_verdict_unreachable_result(ex)
    end

    def self.remote_staging_unreachable_result(ex : SSHManager::RemoteStagingFailureError, _vars : Hash(String, JSON::Any)?, _host : Host) : JSON::Any
      staging_verdict_unreachable_result(ex)
    end

    # A transfer failure's task result, classified by ansible-core's
    # ssh.py rule: exit 255 (and only that) is UNREACHABLE, every other
    # nonzero or signal status is a FAILED task with the transfer error
    # (issue #3595).
    def self.transfer_failure_result(ex : SSHManager::TransferFailureError, vars : Hash(String, JSON::Any)?, host : Host) : JSON::Any
      if ex.connection_failure?
        detail = ex.message.to_s.strip
        transport_unreachable_result(detail, vars, host)
      else
        JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => ex.task_failure_msg,
        }.to_json)
      end
    end

    # Ansible's executor wraps every exception escaping a task in
    # AnsibleTaskError (task_executor.py's `_execute`), so the result it books
    # (the one register:/failed_when: reads) always carries the
    # "Task failed: " prefix; the console path recomposes its own block from
    # the detail instead of using this msg.
    def self.transport_unreachable_result(detail : String, vars : Hash(String, JSON::Any)?, host : Host) : JSON::Any
      unreachable_result(detail, "Task failed: #{SSHUnreachableMsg.unreachable_msg(detail, vars, host)}")
    end

    # The single owner of the UNREACHABLE result dict (issue #3724, shape
    # pinned live against 2.21.6 in issue #3867): ansible registers
    # changed/exception/failed/msg/unreachable, with the controller's
    # `(traceback unavailable)` placeholder and `failed: false`; the
    # transport stderr is krikri's own display input, never exported to
    # register:, so it rides a private `_ansible_` key stripped on export.
    private def self.unreachable_result(detail : String, msg : String) : JSON::Any
      JSON.parse({
        "changed"            => false,
        "exception"          => "(traceback unavailable)",
        "failed"             => false,
        "msg"                => msg,
        "unreachable"        => true,
        "_ansible_ssh_error" => detail,
      }.to_json)
    end

    # The transport detail an unreachable result carries for display/report
    # composition; the private key is the builder's, while the fallbacks keep
    # the other unreachable constructors' existing `stderr` shape readable.
    def self.unreachable_ssh_error(result : JSON::Any) : String?
      hash = result.as_h?
      return nil unless hash
      hash["_ansible_ssh_error"]?.try(&.as_s?) || hash["stderr"]?.try(&.as_s?)
    end

    # Both staging verdicts - the local hardening refusal and the remote
    # staging command's failure - are the controller's or the target's own
    # words from a host that answered, never a transport error, so the
    # detail is embedded raw under the "Task failed: " wrap with no ssh
    # lead (the #3725 wording choice).
    private def self.staging_verdict_unreachable_result(ex : PluginStagingRefusalError | SSHManager::RemoteStagingFailureError) : JSON::Any
      detail = ex.message.to_s.strip
      unreachable_result(detail, "Task failed: #{detail}")
    end

    # Whether *plugin_name* is an externally supplied module plugin (issue
    # #1755) rather than one of krikri's own compiled binaries.
    def self.runtime_plugin?(plugin_name : String) : Bool
      RuntimePluginRegistry.registered?(simple_plugin_name(plugin_name))
    end

    # The connection-type sets and the loader-aware transport verdicts
    # live in connection_types.cr / connection_type_loader.cr, so
    # ConnectionSettings can consult the SSM predicate without requiring
    # Ansible's connection-plugin loader (and its role/playbook parser)
    # into every plugin binary. Use ConnectionTypes directly.

    # Whether *raw* (the effective connection type: an inventory/role/
    # task-level ansible_connection value, or a task's own `connection:`
    # keyword after substitution) names no connection plugin Ansible
    # could resolve either - so a task using it must fail the way
    # Ansible's TaskExecutor._get_connection does, instead of silently
    # falling back to SSH.
    def self.connection_plugin_not_found?(raw : String, playbook_dir : String? = nil) : Bool
      ConnectionTypes.not_found?(raw, playbook_dir)
    end

    # This engine's transport for *raw*: "local", "ssh" or "ssm", or nil
    # when this engine has none - Ansible's loader would not resolve the
    # name either, or it names a deliberately unsupported built-in plugin
    # (winrm/psrp). A built-in name keeps its fixed transport; in
    # particular the three SSM aliases return "ssm" BEFORE
    # ConnectionPluginLoader is consulted, so an installed
    # amazon.aws/community.aws collection cannot turn aws_ssm
    # back into the "resolved but not executable" failure. Any other
    # resolvable plugin resolves to the transport its own class implies
    # (ConnectionPluginLoader).
    private def self.connection_plugin_transport(raw : String, playbook_dir : String? = nil) : String?
      ConnectionTypes.transport(raw, playbook_dir)
    end

    # Whether *raw* names a connection plugin Ansible itself WOULD load
    # and execute but this engine cannot: a Python connection plugin
    # found on one of Ansible's loader paths, or ansible-core's own
    # Windows transports (winrm/psrp), which this engine refuses instead
    # of dialling over ssh (ConnectionTypes.unsupported_transport?).
    def self.connection_plugin_unsupported?(raw : String, playbook_dir : String? = nil) : Bool
      ConnectionTypes.unsupported?(raw, playbook_dir)
    end

    # The task failure a plugin Ansible would run gets here. The prefix is
    # the same one the not-found failure uses, so a gather-time failure of
    # either kind prints in Ansible's one-line [ERROR] shape (see
    # gather_resolution_failure_message? in the facts path).
    def self.connection_plugin_execution_failure(raw : String) : String
      "Task failed: the connection plugin '#{raw}' cannot be executed by krikri-playbook " \
      "(Python connection plugins are not supported)"
    end

    # The playbook directory the executor's vars_context carries as the
    # `playbook_dir` magic variable - nil outside a playbook run (and for
    # the inventory-only vars some callers pass), where only the
    # configured and role-local plugin roots can be searched.
    def self.playbook_dir_from(vars : Hash(String, JSON::Any)) : String?
      vars["playbook_dir"]?.try(&.as_s?)
    end

    private def self.local_named_transport?(raw : JSON::Any?, dir : String?) : Bool
      return false unless raw
      raw.as_s?.try { |name| connection_plugin_transport(name, dir) == "local" } || false
    end

    # Check if connection is local. Public - TaskExecutor's batch path
    # needs the same local/remote decision execute_plugin
    # already makes internally, before deciding whether batching even
    # applies to a given host. A custom connection plugin Ansible's
    # loader resolves is local when its own class derives from Ansible's
    # local connection (issue #1457), exactly like the built-in name.
    #
    # *context_first* is for a caller that KNOWS *vars* is the exec host's
    # own merged task context (the implicit setup task's, whose gather
    # context is built for this very host): real resolves the connection
    # plugin from that context, where a -e extra var outranks the
    # inventory's own ansible_connection. The default keeps the Host's raw
    # inventory vars first because some callers can pass a FOREIGN origin
    # context (see the delegate note below).
    def self.local_connection?(host : Host, vars : Hash(String, JSON::Any), playbook_dir : String? = nil,
                               context_first : Bool = false) : Bool
      dir = playbook_dir || playbook_dir_from(vars)
      if context_first && vars["ansible_connection"]?
        return local_named_transport?(vars["ansible_connection"]?, dir)
      end
      # The host's OWN connection setting wins first. On a delegate_to:
      # task, `vars` here is the vars_context of the host the task would
      # otherwise have run on (build_vars_context injects
      # ansible_connection="ssh" into every non-local origin host's
      # context), NOT the delegated target's - so the passed vars must
      # never override the target host's own inventory setting. Found via
      # cloudalchemy.node_exporter: its get_url tasks use
      # `delegate_to: localhost`; the origin host's injected "ssh" won
      # the vars-first check, the local-connection decision went remote,
      # and the engine crashed with an unhandled "ssh: connect to host
      # localhost port 22: Connection refused" trying to upload the
      # get_url plugin binary to the controller as if it were a remote
      # target - where Ansible runs the task locally and rc=0s.
      if host.vars["ansible_connection"]?
        return local_named_transport?(host.vars["ansible_connection"]?, dir)
      end

      # Fall back to the passed vars - for the same-host (non-delegate)
      # case this is the host's own merged context (inventory-set
      # ansible_connection, or the "ssh" default build_vars_context
      # injects), for a delegate it correctly loses to the check above.
      if vars["ansible_connection"]?
        return local_named_transport?(vars["ansible_connection"]?, dir)
      end

      # The HOST NAME itself is never a connection decision (issue #677):
      # real ansible-core runs an inventory-defined "localhost"/"127.0.0.1"
      # over plain ssh - `{{ ansible_connection }}` renders "ssh" on a
      # bare inventory localhost entry (live-verified vs 2.19.11, which
      # UNREACHABLEs with "connect to host localhost port 22" for both a
      # direct and a delegated task), and one carrying connection vars
      # (ansible_port=2299 etc.) SSHes to that port. Only the IMPLICIT
      # localhost ansible auto-creates when no inventory entry exists is
      # local, and it is local because InventoryData's
      # _create_implicit_localhost SETS ansible_connection=local on it -
      # which this engine mirrors at both implicit-localhost creation
      # sites (the inventory pattern resolver and the unresolvable-
      # delegate fallback), so every genuinely-local localhost already
      # carries the var and the old name shortcut here only ever
      # misrouted inventory-defined ones to the controller (issue #677:
      # become: on an inventory localhost with ansible_port fed the
      # become password to the CONTROLLER user's sudo; nothing reached
      # the target).
      false
    end

    # Get the actual hostname to connect to. Public - TaskExecutor's batch
    # path needs this to know which host to run the batch script against,
    # same as the non-batched remote path above.
    def self.get_connection_host(host : Host, vars : Hash(String, JSON::Any)) : String
      ConnectionSettings.connection_host(host, vars)
    end

    # Spec seams (the repo's *_for_spec convention) for the arch-aware
    # decision logic - the privates they expose are pinned directly in
    # the unit tests.
    def self.local_plugin_path_for_spec(plugin_name : String, target_arch : String?) : String
      get_local_plugin_path(plugin_name, target_arch)
    end

    def self.target_arch_for_spec(host_key : String) : String?
      effective_target_arch(host_key)
    end

    def self.record_host_state_for_spec(host_key : String, md5s : Hash(String, String), arch : String?) : Nil
      record_host_state(host_key, md5s, arch)
    end

    # Lets a test point the "plugins/ next to the executable" resolution
    # at a throwaway tree. MUST be restored (nil) by the test - while set,
    # the default plugins/ lookup falls through to the cwd-relative
    # ./bin/plugins/ fallback, so it stays correct for other code.
    def self.executable_path_for_spec=(path : String?)
      @@executable_path = path
    end

    # Clear uploaded plugins cache (for testing)
    def self.clear_cache : Nil
      @@uploaded_plugins.clear
      @@local_md5_cache.clear
      @@local_md5_representatives.clear
      @@host_state = nil
      @@host_state_dirty = false
      @@host_arch.clear
    end
  end
end

require "./plugin_manager/plugin_resolution.cr"
require "./plugin_manager/plugin_names.cr"
require "./plugin_manager/remote_upload.cr"
require "./plugin_manager/execute_dispatch.cr"
require "./plugin_manager/local_daemon.cr"
require "./plugin_manager/local_exec.cr"
require "./plugin_manager/become_helpers.cr"
require "./plugin_manager/remote_exec.cr"
require "./plugin_manager/daemon_dispatch.cr"
require "./plugin_manager/result_normalization.cr"
require "./plugin_manager/plugin_path.cr"
