require "../plugin_manager"

module Krikri
  class PluginManager
    # fetch: pulls a file FROM the target TO the controller - the reverse
    # direction of every other plugin, which read/write whichever
    # filesystem they end up running on. The normal local/remote dispatch
    # below uploads a plugin binary and executes it directly ON a remote
    # target (forcing ansible_connection=local into its config so its own
    # internal filesystem calls correctly mean "the target's filesystem");
    # that's exactly backwards for fetch, which needs to run on the
    # controller and pull via BasePlugin#remote_download (SSHManager, using
    # the *original*, non-overridden host/vars) instead.
    # wait_for_connection: Ansible's own module retries the actual
    # CONNECTION ATTEMPT from the controller until it succeeds or
    # timeout: is exceeded - it exists specifically for the "just
    # rebooted the target" idiom, where the connection is DOWN when the
    # task starts. Dispatched the normal remote way (upload the plugin
    # binary, then SSH-exec it ON the target), this whole module can
    # never do its actual job: by the time its own process is running
    # at all, the very connection it's supposed to be waiting for has
    # already succeeded (needed just to get the binary there) - GROG.
    # reboot's own "Reboot host" -> "Wait for host" sequence hit exactly
    # this, failing with a generic "Plugin execution failed on remote"
    # the instant the reboot actually took the SSH connection down.
    # Controller-only (like fetch above) so it can retry the connection
    # itself via BasePlugin#remote_exec/SSHManager, the same mechanism
    # Ansible's own connection plugin retry uses.
    CONTROLLER_ONLY_PLUGINS = {"fetch", "ansible.builtin.fetch", "wait_for_connection", "ansible.builtin.wait_for_connection"}

    # Whether *plugin_name* must run on the controller regardless of the
    # target host. Exposed so callers building a config String up front
    # (see the String entry point below) can make the same local/remote
    # decision this class makes internally, and therefore know whether
    # the payload needs `ansible_connection=local` injected.
    def self.controller_only?(plugin_name : String) : Bool
      CONTROLLER_ONLY_PLUGINS.includes?(plugin_name)
    end

    # Whether a plugin invocation actually goes over SSH: everything that
    # isn't controller-only and isn't a local connection. *context_first* is
    # #local_connection?'s own flag - see its comment.
    def self.remote_execution?(plugin_name : String, host : Host, vars : Hash(String, JSON::Any),
                               context_first : Bool = false) : Bool
      !controller_only?(plugin_name) && !local_connection?(host, vars, context_first: context_first)
    end

    # The one answer to "does a task deadline apply at all?": real
    # ansible's alarm_timeout treats a missing timeout and 0 alike (both
    # disable it, ansible/_internal/_errors/_alarm_timeout.py) and
    # rejects a negative one before dispatch (its ValueError, mirrored by
    # the executor's validation), so only a positive budget bounds a
    # dispatch. Every path below asks this predicate instead of testing
    # nil?/> 0/being-truthy itself - a raw 0 or negative reaching here
    # from a caller that bypassed the executor's validation must behave
    # as "no deadline", never as a 1-second transport cap or a daemon
    # bypass (issue #3489).
    private def self.task_timeout_applies?(task_timeout : Int64?) : Bool
      !task_timeout.nil? && task_timeout > 0
    end

    private def self.plugin_unavailable_result(ex : PluginUnavailableError) : JSON::Any
      JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
    end

    private def self.ssh_not_executable_result(ex : SshCommandNotExecutableError) : JSON::Any
      JSON.parse({
        "changed"                     => false,
        "failed"                      => true,
        "msg"                         => ex.task_failure_msg,
        "_ansible_no_module_executed" => true,
      }.to_json)
    end

    private def self.ssh_controller_error_result(ex : SSHControllerError) : JSON::Any
      JSON.parse({
        "changed"                     => false,
        "failed"                      => true,
        "msg"                         => ex.task_failure_msg,
        "_ansible_no_module_executed" => true,
      }.to_json)
    end

    # The budget every dispatch path below works from: nil when no
    # deadline applies (see #task_timeout_applies?), so a raw 0/negative
    # from a caller bypassing the executor's validation cannot leak
    # into a marker or an exec cap.
    private def self.normalize_task_timeout(task_timeout : Int64?) : Int64?
      task_timeout_applies?(task_timeout) ? task_timeout : nil
    end

    # String-config entry point - the one the hot paths use.
    #
    # *config* must already be the exact JSON the plugin will receive on
    # stdin, including `ansible_connection=local` inside "vars" when
    # `remote_execution?` is true (TaskExecutor builds it that way, the
    # same way #prepare_batch_step already did for the batch path).
    # *become*/*become_user* must already be resolved and validated by
    # the caller via `valid_become_user?`.
    #
    # The point of taking a String: the whole variable context used to
    # make three full passes on this path - serialize in
    # build_plugin_config, parse in execute_task_once, then dup and
    # re-serialize here - purely so one key could be injected after the
    # fact. The batch path never did that; now neither does this one.
    def self.execute_plugin(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      task_timeout : Int64? = nil,
      become_flags : String? = nil,
      daemon_scope : String? = nil,
      context_first : Bool = false,
      become_method : String? = nil,
    ) : JSON::Any
      task_timeout = normalize_task_timeout(task_timeout)
      if remote_execution?(plugin_name, host, vars, context_first)
        apply_task_end_remote_cleanup(
          execute_remote_plugin(plugin_name, config, host, vars, become, become_user, task_timeout, become_flags, daemon_scope, become_method),
          host, vars
        )
      elsif controller_only?(plugin_name)
        # A controller-only plugin (fetch, see CONTROLLER_ONLY_PLUGINS'
        # own comment) always runs unprivileged on the controller itself,
        # regardless of the task's own become: - Ansible's fetch
        # never needs local privilege escalation to write its own
        # download to disk; only the REMOTE read of a privileged source
        # file would need become, which fetch.cr's own remote_exec/
        # remote_download already handle by connecting as the inventory
        # user over SSH, entirely independent of this local process spawn.
        # Found via buluma.sosreport: connecting as root already, so no
        # become was needed for the read, yet the LOCAL fetch process spawn
        # was still wrapped in `sudo -n -u root --`, which fails outright
        # with "sudo: a password is required" on any controller account
        # without passwordless sudo configured for itself - unrelated to
        # the actual remote target.
        execute_local_plugin(plugin_name, config, host, false, nil, nil, task_timeout, nil, daemon_scope)
      else
        execute_local_plugin(plugin_name, config, host, become, become_user, Passwords.become(vars, host), task_timeout, become_flags, daemon_scope,
          AdminUsers.resolve(vars, host.vars), become_method: become_method)
      end
    end

    # JSON::Any entry point: resolves become:/become_user: back out of the
    # config itself and injects `ansible_connection` for the remote case.
    # Retained for `__async_run`, which reads an already-serialized config
    # back from a job file and has no separate become context to pass.
    #
    # *stderr_capture* asks for the plugin process's own stderr as well:
    # Ansible's async_wrapper folds it into the job file as the result's
    # `stderr` (`if stderr: result['stderr'] = stderr`), so the only caller
    # that passes one is `__async_run` (issue #2122).
    def self.execute_plugin(
      plugin_name : String,
      config : JSON::Any,
      host : Host,
      vars : Hash(String, JSON::Any),
      *,
      stderr_capture : IO? = nil,
    ) : JSON::Any
      become, become_user, become_error = resolve_become(config)
      return become_error if become_error
      become_flags = config["become_flags"]?.try(&.as_s?)
      become_method = config["become_method"]?.try(&.as_s?)

      if remote_execution?(plugin_name, host, vars)
        execute_remote_plugin(plugin_name, with_local_connection(config), host, vars, become, become_user, nil, become_flags, nil, become_method)
      elsif controller_only?(plugin_name)
        # See the other execute_plugin overload's own comment.
        execute_local_plugin(plugin_name, Krikri.plugin_config_json(config), host, false, nil, stderr_capture: stderr_capture)
      else
        execute_local_plugin(plugin_name, Krikri.plugin_config_json(config), host, become, become_user, Passwords.become(vars, host), nil, become_flags, nil,
          AdminUsers.resolve(vars, host.vars), stderr_capture: stderr_capture, become_method: become_method)
      end
    end

    # Serializes *config* with `ansible_connection=local` forced into its
    # "vars" - once a plugin is actually running on the remote, its own
    # internal local-vs-remote logic needs to see itself as local.
    private def self.with_local_connection(config : JSON::Any) : String
      config_hash = config.as_h.dup
      if config_hash["vars"]?
        config_hash["vars"].as_h["ansible_connection"] = JSON::Any.new("local")
      else
        config_hash["vars"] = JSON::Any.new({"ansible_connection" => JSON::Any.new("local")})
      end
      Krikri.plugin_config_json(JSON::Any.new(config_hash))
    end

    # Execute plugin locally
    private def self.execute_local_plugin(plugin_name : String, config : String, host : Host, become : Bool, become_user : String?, become_password : String? = nil, task_timeout : Int64? = nil, become_flags : String? = nil, daemon_scope : String? = nil, admin_users : Array(String) = AdminUsers::DEFAULT, *, stderr_capture : IO? = nil, become_method : String? = nil) : JSON::Any
      # ansible fails the task inside its action plugin, before the module
      # payload is even copied, when the escalation it would need cannot be
      # set up (see become_chown_failure_local); nothing may be dispatched
      # to the local daemon for such a task either, or the daemon would
      # report the plugin's own failure instead.
      if failure = become_chown_failure_local(become, become_user, admin_users)
        return failure
      end
      # The local persistent daemon (the ansible_connection=local analogue
      # of the ssh daemon - see LocalPluginDaemon's own header) is tried
      # first when enabled and eligible; on any failure that means the
      # request never went out this falls through to the one-fork-per-task
      # path below for THIS task, byte-for-byte unchanged. A dispatched
      # request whose response was lost is turned into a failed task
      # instead of a re-execution, exactly like the ssh daemon path.
      # Outside the transport.local_exec measure below deliberately: a
      # nested measure in the same "transport" group is not recorded at
      # all (see TimingProfile.measure's group rule), and the daemon round
      # trip is its own transport bucket the way the ssh daemon's is.
      #
      # A caller asking for the plugin's stderr takes the one-shot path: the
      # daemon's response is the plugin's JSON and nothing else, so a
      # daemon-served run would silently lose the stream async's job file
      # needs (issue #2122).
      if stderr_capture.nil?
        if result = try_local_daemon(plugin_name, config, host, become, become_user, become_password, task_timeout, become_flags, daemon_scope, become_method)
          return result
        end
      end
      TimingProfile.measure("transport.local_exec", "transport") do
        execute_local_plugin_impl(plugin_name, config, become, become_user, become_password, task_timeout, become_flags, become_method, stderr_capture: stderr_capture)
      end
    rescue ex : PluginUnavailableError
      # Same clean failed task the remote dispatch paths produce (see
      # PluginUnavailableError's own comment). The local path had no such
      # rescue because a built-in plugin's binary is always there while an
      # external one (issue #1755) may be a per-platform build only, and
      # then a local run has nothing to exec.
      plugin_unavailable_result(ex)
    end
  end
end
