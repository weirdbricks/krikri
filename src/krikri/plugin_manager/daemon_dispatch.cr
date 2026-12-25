require "../plugin_manager"

module Krikri
  class PluginManager
    # Perf items 1-3 - opt-in only, set
    # by `--persistent-daemon` on the CLI (krikri-playbook.cr). Default
    # `false` means #execute_remote_plugin's behavior is byte-for-byte
    # unchanged from before this item landed - nothing here is reached
    # unless a user explicitly asks for it.
    @@daemon_enabled = false

    def self.daemon_enabled=(value : Bool)
      @@daemon_enabled = value
    end

    def self.daemon_enabled? : Bool
      @@daemon_enabled
    end

    # Modules pulled back off the daemon path; currently none. To
    # exclude a module, add its simple name here — `daemon_eligible?`
    # checks this set last, after the sudo-method, become_flags and
    # external-runtime gates. A `become:` task is NOT excluded: it
    # gets its own daemon, spawned as the become_user (keyed in
    # SSHManager's daemon table). Controller-only action plugins
    # (`ActionPluginManager.skips_module_dispatch?`) never reach
    # module dispatch, so they need no entry here.
    DAEMON_INELIGIBLE_PLUGINS = Set(String).new

    def self.daemon_eligible?(plugin_name : String, become : Bool, become_flags : String? = nil, become_method : String? = nil) : Bool
      _ = become
      # The daemon is spawned once under sudo's fixed wrapper
      # (#remote_plugin_target's `sudo -H -n -u <user> -- ... --daemon`),
      # so a task escalated by another become plugin would silently run
      # under the wrong one.
      return false unless sudo_become_method?(become_method)
      # A daemon spawns ONCE under fixed sudo flags and never sees a task's
      # become_flags, so any configured flag list has to take the one-shot
      # path whose per-step wrapper carries it - a login profile for
      # `become_flags: --login` (issue #716), env preservation for `-E`
      # (issue #1486: an escalated command only keeps SSH_AUTH_SOCK when
      # sudo was told to preserve the environment), or whatever else the
      # task tuned.
      return false if become_flags_set?(become_flags)
      simplified = simple_plugin_name(plugin_name)
      # An external plugin (issue #1755) is a normal executable whose only
      # transport is the one-shot path: the daemon's dispatch table is
      # compiled into the fat binary, so a daemon request for an external
      # name could only ever hit its "unknown plugin" fallback. Provenance
      # is checked here rather than through DAEMON_INELIGIBLE_PLUGINS
      # because the registry is run-scoped, not a compile-time list.
      return false if RuntimePluginRegistry.registered?(simplified)
      !DAEMON_INELIGIBLE_PLUGINS.includes?(simplified)
    end

    # The result the solo daemon path returns when a request was
    # dispatched but its response was lost or unparseable. Public
    # (spec seam) because the SHAPE is the contract, and the shape splits
    # by HOW the response was lost, mirroring Ansible:
    #
    # - the pipe/transport itself died or timed out on a cached daemon
    #   (ex.transport_lost?) - Ansible books a connection that dies while
    #   its module runs as UNREACHABLE: the host is dropped from the rest
    #   of the play and the run exits 4. Verified live against 2.19.11
    #   (probe role kop_sshd_solo, Atlantic.net, 2026-10-08): real
    #   printed `fatal: [host]: UNREACHABLE!` with rc=4 and recap
    #   `ok=2 unreachable=1`, this engine printed a FAILED task with
    #   `_connection_failure: true` that `ignore_errors: true` then
    #   reduced to `ignored=1`, kept running every later task on the
    #   host, and exited 0. The task is still never re-executed (the
    #   unreachable result replaces it outright; nothing falls through to
    #   the one-shot path), so the double-apply guard holds.
    # - a live daemon answered with unusable bytes - `failed: true` plus
    #   `_connection_failure` (the latter keeps failed_when:/changed_when:
    #   from reinterpreting a result no module produced), and the msg
    #   says explicitly why the task was not retried. `ignore_errors:`
    #   applies to this shape exactly as Ansible's own module-produced-
    #   garbage failure would.
    # *pipelining*/*connection_host* carry the ssh dispatch's pipelining
    # setting and connection host so the transport-lost msg can take
    # ansible's pipelined lead (SSHUnreachableMsg); the local daemon's
    # caller and the pure seam keep the plain lead defaults.
    def self.daemon_dispatch_unknown_result(ex : SSHManager::DaemonDispatchUnknownError, pipelining : Bool = false, connection_host : String = "") : JSON::Any
      if ex.transport_lost?
        detail = ex.message.to_s.lines.first?.to_s
        return JSON.parse({
          "changed"     => false,
          "msg"         => SSHUnreachableMsg.unreachable_msg(detail, pipelining, connection_host),
          "stderr"      => detail,
          "unreachable" => true,
        }.to_json)
      end
      JSON.parse({
        "changed"             => false,
        "failed"              => true,
        "msg"                 => "Daemon lost the module's result after dispatch (#{ex.message}); the module may already have run, so the task was NOT re-executed to avoid double-applying a possibly non-idempotent action",
        "_connection_failure" => true,
      }.to_json)
    end

    private def self.execute_remote_plugin_transport(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      task_timeout : Int64? = nil,
      become_flags : String? = nil,
      daemon_scope : String? = nil,
      become_method : String? = nil,
    ) : JSON::Any
      task_timeout = normalize_task_timeout(task_timeout)
      # The task's EFFECTIVE connection settings: a task-level (or block/
      # play-level) connection var changes the actual ssh target/user/
      # port/key/password/args for this dispatch, exactly like real's
      # connection plugin. The upload below is also keyed/cached under
      # this spec.
      conn = ConnectionSettings.resolve(host, vars)
      connection_host = conn.conn_host
      extra_args = conn.ssh_extra_options

      ensure_uploaded(host, plugin_name, vars)

      if failure = become_chown_probe_failure(conn, become, become_user)
        return failure
      end

      # The task's `timeout:` budget starts AFTER the plugin-binary
      # upload: real's alarm covers its module transfer, but that module
      # is ~180 KB while krikri's plugin is ~15 MB (cached on the host
      # after the first upload), so counting krikri's one-time upload
      # fails a cold first task real passes on a slow link (live-
      # verified 2026-10-07: 200 KB/s link, `timeout: 2` on
      # `command: echo hi` - real 0.9 s ok, krikri "Timed out after 2
      # second(s)" after 37 s). The exec itself is still bounded.
      started = task_timeout_applies?(task_timeout) ? Time.instant : nil

      # Perf items 1-3: the daemon leg first - see #try_daemon_dispatch
      # for the full reasoning (fallback contract, spawn path, keying).
      # daemon_scope rides along so a delegate is reached through one
      # daemon per DELEGATING host: without it every delegating fiber
      # would share the delegate's single-request-at-a-time daemon and
      # its tasks would run one after another, where ansible runs them
      # in parallel.
      if daemon_result = try_daemon_dispatch(plugin_name, config, host, vars, become, become_user, become_flags, task_timeout, conn, daemon_scope, become_method)
        return daemon_result
      end

      target = remote_plugin_target(plugin_name, become, become_user, conn.become_baseline_user, Passwords.become(vars, host), become_flags, remote_term_forwarding(vars, conn), conn.staging_user, become_method)

      # Execute plugin remotely with config via stdin. The config must
      # NOT be embedded in the ssh command string: SSHManager.exec
      # builds one `/bin/bash -c <string>` argv element, so a large
      # config (copy:/template: inline content) can blow the local
      # ssh process's execve() argument-length limit. exec_script
      # sends the script over ssh's own stdin instead; base64 keeps a
      # `'` or newline in the JSON from breaking the remote echo line.
      encoded = Base64.strict_encode(config)
      script = "echo #{Shell.single_quote(encoded)} | base64 -d | #{target}\n"
      # The exec gets whatever of the budget the upload did not spend
      # (`started` was set after the upload above); the killed-exec
      # classification below then turns the SIGKILLed transport result
      # into the task-timeout marker instead of a bogus unreachable.
      result = SSHManager.exec_script(
        connection_host,
        conn.user,
        script,
        conn.port,
        timeout: remaining_exec_timeout(started, task_timeout),
        identity_file: conn.identity_file,
        extra_args: extra_args,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )

      return task_timeout_marker(task_timeout) if task_timeout_kill?(started, task_timeout, result)

      # ansible fails the task itself when the connection user is root and
      # the become_user does not exist (see become_chown_failure_result);
      # mirror that wording before the generic parse gets a look in.
      if become_needed?(become, become_user, conn.become_baseline_user) &&
         (failure = become_chown_failure_result(result[:exit_code], result[:stderr], become_user, conn.become_baseline_user, conn.admin_users))
        return failure
      end

      interpreted = interpret_remote_result(result[:exit_code], result[:stdout], result[:stderr])

      # The safety net for that skip. Skipping the verification round trip means
      # trusting that a binary recorded as present still IS present. It
      # might not be: /var/tmp gets swept, a host gets rebuilt behind
      # the same address, or a hardening role remounts /tmp mid-play
      # (the reason the staging dir lives under /var/tmp at all).
      #
      # Rather than let that surface as an inscrutable task failure -
      # which is what happened BEFORE this item too, since nothing
      # re-uploaded mid-run either - detect it, drop the stale belief,
      # upload for real, and retry once. Bounded to a single retry so a
      # genuinely broken target still fails instead of looping.
      if missing_remote_binary?(interpreted, target, remote_plugin_dir(conn.staging_user))
        recover_missing_plugin!(host, plugin_name, vars)
        # The binary is back, so continue on the daemon path (issue
        # #1158) rather than proving it with one more per-task ssh exec:
        # the recovery also dropped the stale circuit-breaker stamp the
        # failed daemon handshake left (see drop_stale_plugin_beliefs),
        # so this attempt gets a fresh spawn and - once that daemon is
        # up - every later dispatch rides the pipe exactly like a warm
        # run. Re-running is safe: the exec above failed with the binary
        # MISSING, so the module never ran. The one-shot retry below
        # stays as the fallback with the same single-retry bound.
        if daemon_result = try_daemon_dispatch(plugin_name, config, host, vars, become, become_user, become_flags, task_timeout, conn, daemon_scope, become_method)
          return daemon_result
        end
        # The re-upload is krikri-only transfer time too (see above): the
        # retry exec gets a fresh `timeout:` budget, not the first one's
        # leftover.
        started = task_timeout_applies?(task_timeout) ? Time.instant : nil
        retry_result = SSHManager.exec_script(
          connection_host,
          conn.user,
          script,
          conn.port,
          timeout: remaining_exec_timeout(started, task_timeout),
          identity_file: conn.identity_file,
          extra_args: extra_args,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
        return task_timeout_marker(task_timeout) if task_timeout_kill?(started, task_timeout, retry_result)
        if become_needed?(become, become_user, conn.become_baseline_user) &&
           (failure = become_chown_failure_result(retry_result[:exit_code], retry_result[:stderr], become_user, conn.become_baseline_user, conn.admin_users))
          return failure
        end
        return interpret_remote_result(retry_result[:exit_code], retry_result[:stdout], retry_result[:stderr])
      end

      interpreted
    end

    # Perf items 1-3: the persistent daemon connection's own dispatch leg
    # of #execute_remote_plugin_transport, extracted so the post-recovery
    # retry (issue #1158) can take the exact same leg after a missing
    # plugin binary has been re-uploaded. Returns the module's own JSON
    # result, the DaemonDispatchUnknownError verdict (a result the
    # caller must return as-is and never retry anywhere), or nil when the
    # caller should fall through to the one-shot/script path.
    #
    # On a failure that means the request never went out (never
    # established, broken pipe on the write, target rebooted mid-play
    # and the old pipe is stale) this rescues and returns nil, letting
    # the proven per-task path handle THIS one call - see
    # SSHManager.daemon_send's own comment for why that's the entire
    # reconnect story, not just a stopgap. The one failure that must
    # NOT fall through is a request that WAS sent but whose response
    # was lost or unparseable (DaemonDispatchUnknownError): the module
    # may already have run inside the daemon, and the one-shot path
    # would execute it a SECOND time - fatal for a non-idempotent task -
    # so that case becomes a failed (or unreachable) task instead.
    #
    # The path handed to `daemon_send` as "where to start the daemon
    # FROM" is deliberately THIS plugin's own already-uploaded hardlink
    # (the caller's `ensure_uploaded` just guaranteed it exists), not a
    # separate literal `.fat-plugin` name - that name is a LOCAL build
    # artifact only (`build.sh`'s own canonical filename before
    # per-module hardlinks get materialized); nothing ever uploads or
    # names a remote file that literally - confirmed live, not assumed,
    # chasing a real regression this exact mistake caused (every daemon
    # start failed against a nonexistent remote path, paying a wasted
    # SSH attempt on top of the normal per-task fallback on EVERY call).
    # Once started, the SAME daemon process can dispatch ANY
    # fat-plugin module (build.sh's FAT_PLUGINS list) regardless of which hardlink name launched it -
    # the dispatch table is compiled into the binary itself, not read
    # off the filesystem - so this path only matters the very first time
    # a host needs a daemon; every later call for a DIFFERENT module on
    # the same host reuses the cached process without re-touching this
    # argument at all.
    #
    # Perf item 1: a `become:` task uses a daemon of its own, spawned as
    # become_user - so the daemon_user here is the become_user for a
    # privileged task and nil for an unprivileged one, which is exactly
    # SSHManager's daemon key. `become_user` has already been validated
    # against `valid_become_user?` by whoever resolved become for this
    # task (see #resolve_become and #remote_plugin_target's own note) -
    # required, because it is interpolated into the daemon's own ssh
    # command line the same way the one-shot target string is.
    #
    # A `timeout:` task bypasses the daemon (its in-flight module cannot
    # be killed without killing the daemon, and a dispatched-or-not
    # classification would be lost) - same gate as the local daemon's.
    private def self.try_daemon_dispatch(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      become_flags : String?,
      task_timeout : Int64?,
      conn : ConnectionSettings,
      daemon_scope : String? = nil,
      become_method : String? = nil,
    ) : JSON::Any?
      return nil if task_timeout_applies?(task_timeout)
      return nil unless @@daemon_enabled && daemon_eligible?(plugin_name, become, become_flags, become_method)
      # SSM has no resident SSH daemon: the transport is one Session per
      # host, never a per-task ssh process.
      return nil if conn.ssm?

      extra_args = conn.ssh_extra_options
      daemon_user = become_needed?(become, become_user || "root", conn.become_baseline_user) ? (become_user || "root") : nil
      return nil if SSHManager.daemon_unavailable?(conn.conn_host, conn.user, conn.port, daemon_user,
                      SSHManager.connection_sig(conn.identity_file, extra_args, SSHManager.password_for(conn.conn_host, conn.user, conn.port), conn.ssh_executable), daemon_scope)

      begin
        simple_name = simple_plugin_name(plugin_name)
        SSHManager.daemon_send(
          conn.conn_host,
          conn.user,
          conn.port,
          "#{remote_plugin_dir(conn.staging_user)}/#{simple_name}",
          simple_name,
          JSON.parse(config),
          identity_file: conn.identity_file,
          become_user: daemon_user,
          become_password: Passwords.become(vars, host),
          extra_args: extra_args,
          daemon_scope: daemon_scope,
          ssh_executable: conn.ssh_executable,
          term: remote_term_forwarding(vars, conn),
          connection: conn
        )
      rescue ex : SSHManager::DaemonDispatchUnknownError
        # The request reached the daemon but its response did not come
        # back intact - the module may have executed, and its result is
        # unknown. Silently re-running it over the one-shot path would
        # double-apply a possibly non-idempotent action, so fail the
        # task instead. `_connection_failure` keeps failed_when:/
        # changed_when: from reinterpreting a result no module actually
        # produced (see apply_changed_failed_when).
        daemon_dispatch_unknown_result(ex, SSHUnreachableMsg.pipelining_enabled?(vars), host.connection_host)
      rescue SSHManager::DaemonEnvStaleError
        nil
      rescue ex
        # A daemon whose own ssh could not reach the host carries ssh's
        # stderr (SSHManager#spawn_daemon). That is Ansible's unreachable
        # detail, so let the caller book it instead of falling back: the
        # fallback dial would attach to the dead master's control socket
        # and report "Shared connection ... closed." (issue #1697).
        raise ex if SSHManager.connection_level_exception?(ex)
        # Nothing provably dispatched - the caller's per-task fallback.
        nil
      end
    end
  end
end
