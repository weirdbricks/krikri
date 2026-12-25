require "../plugin_manager"

module Krikri
  class PluginManager
    # Execute plugin remotely (uploads if needed, then runs).
    # *config* is already the exact payload to send - see the String
    # entry point above for who is responsible for injecting
    # `ansible_connection=local` into it.
    #
    # Transport failures never propagate as process-killing exceptions.
    # The lazy-upload path below (and its missing-binary retry) shells
    # out to scp/rsync, which raises when the host cannot be reached -
    # previously that exception escaped uncaught and killed the whole
    # run with a stack trace. A host that goes unreachable MID-play
    # (network drops between tasks) now yields a per-task UNREACHABLE
    # result - the same shape the pre-run batch-upload pass produces -
    # exactly like Ansible, which never ends a run for one bad
    # host. Non-transport exceptions (a missing local binary, a
    # staging-dir safety refusal, anything else) still propagate: those
    # are engine bugs, not unreachability, and must stay loud.
    def self.execute_remote_plugin(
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
      normalize_module_result(execute_remote_plugin_transport(plugin_name, config, host, vars, become, become_user, task_timeout, become_flags, daemon_scope, become_method))
    rescue ex : PluginUnavailableError
      # One clean failed task carrying the actionable message (see
      # PluginUnavailableError's own comment) - not an unreachable,
      # not an unhandled crash. Reached when a module only discovered at
      # runtime (include_tasks:/include_role:) needs an upload the
      # pre-run pass never made.
      JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
    rescue ex : SshCommandNotExecutableError
      # Ansible books an un-spawnable ssh command line (the
      # ansible_ssh_executable binary is missing or not executable) as a
      # controller error: the task FAILS with the AnsibleError the ssh
      # plugin raised over its Popen OSError, and the run exits 2 - never
      # UNREACHABLE/exit 4 (live-verified vs 2.21.6, issue #1683). The
      # "Task failed: " wrap and the errno cause in the msg mirror the
      # chain real's callback renders. No module ever ran (the ssh command
      # line never spawned), so the interpreter-discovery stamp must skip
      # this result: real emits neither the discovery fact nor the warning
      # on a controller-side failure (live-verified vs 2.21.6, issue
      # #2689). `_ansible_`-prefixed so display/register strips it like the
      # other internal markers.
      JSON.parse({
        "changed"                     => false,
        "failed"                      => true,
        "msg"                         => ex.task_failure_msg,
        "_ansible_no_module_executed" => true,
      }.to_json)
    rescue ex
      raise ex unless SSHManager.connection_level_exception?(ex)
      # The FULL transport error, not just its first line: ansible's
      # unreachable msg embeds the ssh client's whole stderr block (the
      # known-hosts warning line AND the `user@host: Permission denied`
      # line, live-verified vs 2.19.11 - the issue-#887 role's rejected
      # ansible_ssh_user shows exactly that shape), and the report layer
      # strips this engine's own "Failed to upload ...: " framing from it.
      detail = ex.message.to_s.strip
      JSON.parse({
        "changed"     => false,
        "msg"         => SSHUnreachableMsg.unreachable_msg(detail, vars, host),
        "stderr"      => detail,
        "unreachable" => true,
      }.to_json)
    end

    # Ansible's task executor ends EVERY non-async remote module task with a
    # remote tmpdir cleanup (ActionBase.cleanup -> _remove_tmp_path, out of
    # the attempt loop's `finally`) - over the default pipelining=off ssh
    # transport that is one more `rm -f -r <tmpdir>` exec, made right after
    # the module's result came back. An exception raised out of that cleanup
    # is NOT swallowed: coming from a `finally` it REPLACES whatever the
    # module produced, and a connection-level failure books the task
    # UNREACHABLE ("Failed to connect to the host via ssh: <ssh stderr>" -
    # the host is dropped from the rest of the play, the run exits 4). That
    # second exec is real's second net for a host that goes down while a
    # task runs: aguamala.reboot-and-wait-for's `command: shutdown -r now`
    # idiom (issue #400) takes its own ssh session down, and real's
    # task-end cleanup - one more exec over that same connection, which
    # with the master's session gone ssh can only serve by dialing fresh -
    # is what turned that task into UNREACHABLE carrying the ssh error,
    # where this engine's module result (rc 0, `changed`) stood alone and
    # the play ran on into the role's wait_for task (exit 2).
    #
    # krikri creates no per-task remote tmpdir (its plugin binaries are
    # pre-uploaded; batch dirs are swept by their own script), so the exec
    # removes an Ansible-shaped never-existing path under ~/.ansible/tmp:
    # against a live host it succeeds silently (rc 0, no output - no
    # observable difference anywhere), and its ONLY observable behavior is
    # the transport-failure case this exists to replicate. Batched task
    # groups don't get the per-step exec (their steps share one round trip;
    # the batch script's own tail sweep stands in) - this issue's task is
    # always a size-1 solo dispatch (fact gathering runs off-batch, and a
    # become: task follows it), so the solo paths are the ones that matter
    # here. The async re-dispatch entry point below never reaches this hook,
    # matching Ansible's own `not self._task.async_val` cleanup guard.
    private def self.apply_task_end_remote_cleanup(result : JSON::Any, host : Host, vars : Hash(String, JSON::Any)) : JSON::Any
      # An ALREADY-unreachable module result is the transport dying while
      # the module ran: Ansible's action plugin never reaches its cleanup
      # line there (_execute_module raises straight through it, the raised
      # exception IS the booking) - re-running the cleanup exec over the
      # same dead transport would only rewrite the reported ssh detail, and
      # swapping this engine's own unreachable shape for a second one
      # dropped the `failed: true` flag the transport shape carries, which
      # the facts booking path reads (an unreachable Gathering Facts came
      # back out as `ok:`, halting nothing).
      return result if result["unreachable"]?.try(&.as_bool?) == true
      conn = ConnectionSettings.resolve(host, vars)
      begin
        task_end_cleanup_failure_result(result, task_end_remote_cleanup(conn))
      rescue ex : SshCommandNotExecutableError
        # The cleanup exec spawns the same ssh command line the task's
        # dispatch did: an un-spawnable ssh executable fails here exactly
        # like it failed the dispatch, and ansible's finally-raised
        # exception is the same controller error (FAILED with the same
        # msg), not a connection failure (issue #1683). No module ever
        # ran, so the interpreter-discovery stamp must skip it too (issue
        # #2689).
        JSON.parse({
          "changed"                     => false,
          "failed"                      => true,
          "msg"                         => ex.task_failure_msg,
          "_ansible_no_module_executed" => true,
        }.to_json)
      end
    end

    # The one ssh exec Ansible's task-end tmpdir cleanup becomes here
    # (see #apply_task_end_remote_cleanup for why it exists at all).
    # The connection it rides is pinned end-to-end through execute_plugin
    # with a fake ssh (task_end_cleanup_test.cr, issue #3487).
    #
    # It rides the task's own pooled ControlMaster, never a forced fresh
    # dial: real's `_remove_tmp_path` reuses the connection its module just
    # used, so it never authenticates a second time. `ControlPath=none`
    # re-dials instead, which turns a module that merely closed the host to
    # NEW logins into an UNREACHABLE the module never produced - live
    # benchmark round 29905183, SoInteractive.sshd (#1086): its
    # `PermitRootLogin no` sshd_config + `restart sshd` handler leaves the
    # established session perfectly usable (real runs the whole role to
    # rc 0), while the forced re-dial got `root@host: Permission denied`.
    # A host that really does die during the module still books
    # UNREACHABLE here - with the master's session gone, ssh's
    # `ControlMaster=auto` falls back to a fresh dial by itself, and that
    # dial's failure is what the cleanup reports (issue #400).
    private def self.task_end_remote_cleanup(conn : ConnectionSettings) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      # Ansible's own tmpdir shape (ansible-tmp-<epoch>-<pid>-<rand> under
      # the connection user's ~/.ansible/tmp, ~ expanded remote-side). The
      # random tail keeps a hostile pre-creation impractical, and `rm -f -r`
      # on a never-existing path is a silent rc 0 - the transport failure is
      # the only signal this exec can produce, which is the point.
      path = "~/.ansible/tmp/ansible-tmp-#{Time.utc.to_unix}-#{Process.pid}-#{Random::Secure.hex(12)}"
      SSHManager.exec(
        conn.conn_host,
        conn.user,
        "rm -f -r #{path}/ > /dev/null 2>&1",
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        fresh_connection: false,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
    end

    # The task-end cleanup's verdict, kept pure so the replacement decision
    # is testable without SSH: a transport-level failure of the cleanup exec
    # replaces the module's own result with Ansible's unreachable shape (the
    # `finally`-raised exception wins over a successful AND a failed module
    # result alike), while every other cleanup outcome - success, or a
    # nonzero exit that isn't the transport (Ansible only warns on those) -
    # keeps the module's result untouched. `failed: true` rides along
    # because this is the same wire shape interpret_remote_result stamps
    # for a transport that died mid-module: the unreachable flag decides
    # the task's booking and display, but result_failed_flag readers (the
    # Gathering Facts booking, notably) must still see a failure.
    private def self.task_end_cleanup_failure_result(module_result : JSON::Any, cleanup : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : JSON::Any
      return module_result unless SSHManager.connection_level_failure?(cleanup[:exit_code], cleanup[:stderr], cleanup[:stdout])
      # A silent death keeps the empty tail ansible shows after its
      # "Failed to connect to the host via ssh:" lead - never a local
      # placeholder (issue #2106).
      detail = {cleanup[:stderr], cleanup[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
      # The plain lead even under pipelining (SSHUnreachableMsg's other
      # shape): real's cleanup exec is an in_data-less exec_command, so its
      # 255 exits through _handle_error, never the pipelined "Data could not
      # be sent" wrap. The msg's trailing whitespace is trimmed the way
      # ansible's task error does it (`str(value).rstrip`), so an empty
      # detail leaves it ending at the colon.
      JSON.parse({
        "changed"     => false,
        "failed"      => true,
        "msg"         => "Failed to connect to the host via ssh: #{detail}".rstrip,
        "stderr"      => detail,
        "unreachable" => true,
      }.to_json)
    end

    # The `_task_timeout` marker result a deadline kill turns into: the
    # executor (TaskExecutor#execute_task_once / handler dispatch) reads
    # the marker key out of the plugin result and converts it into
    # Ansible's own Timed-out task failure shape before display.
    def self.task_timeout_marker(task_timeout : Int64?) : JSON::Any
      task_timeout = normalize_task_timeout(task_timeout)
      JSON.parse({
        "changed"       => false,
        "failed"        => true,
        "_task_timeout" => task_timeout,
      }.to_json)
    end

    # The exec_script timeout for one dispatch of a `timeout:` task: the
    # task budget minus whatever earlier stages already spent after the
    # clock started (the plugin upload happens BEFORE it), bounded below at 1s so a budget exhausted
    # before the exec still gets one immediate-chance attempt instead of
    # a zero/negative timeout. nil (no task timeout) keeps the transport's
    # own default.
    def self.remaining_exec_timeout(started : Time::Instant?, task_timeout : Int64?) : Int32
      return SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS unless started && task_timeout && task_timeout_applies?(task_timeout)
      remaining = task_timeout - (Time.instant - started).total_seconds
      remaining < 1 ? 1 : remaining.to_i32
    end

    # Whether the just-returned exec_script result is the transport
    # SIGKILLed by the task's own deadline (as opposed to a legitimate
    # transport failure or a module that ran and failed). Deliberately
    # narrow: exit_code 137 is run_with_timeout's signal-killed mapping
    # (128+SIGKILL) for the local ssh process, and the only other shape
    # the deadline path produces carries its own "timed out after" words;
    # both must ALSO line up with the wall clock having actually reached
    # the task's budget - a module that genuinely died of its own SIGKILL
    # (an OOM on the target, say) before the deadline keeps its real
    # booking.
    # 128 + SIGKILL: run_with_timeout's signal-killed mapping for the
    # local ssh process. 255 is ssh's own transport-failure exit.
    DEADLINE_KILLED_EXIT_CODE       = 137
    SSH_TRANSPORT_FAILURE_EXIT_CODE = 255

    private def self.task_timeout_kill?(started : Time::Instant?, task_timeout : Int64?, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Bool
      return false unless started && task_timeout && task_timeout_applies?(task_timeout)
      return false unless result[:exit_code] == DEADLINE_KILLED_EXIT_CODE ||
                          (result[:exit_code] == SSH_TRANSPORT_FAILURE_EXIT_CODE && result[:stderr].includes?("timed out after"))
      (Time.instant - started).total_seconds >= task_timeout
    end

    # Does this failure look like "the plugin binary is not on the
    # target"? Deliberately narrow: a real module failing normally
    # returns parseable JSON, so this only fires on the shell's own
    # "command not found"/"No such file" shapes.
    # Spec seams. The real methods stay private because nothing outside
    # this class should be making these decisions; these exist so the
    # two properties the safety argument rests on can be pinned.
    def self.missing_remote_binary_for_spec?(result : JSON::Any) : Bool
      dir = remote_plugin_dir(nil)
      missing_remote_binary?(result, "#{dir}/command", dir)
    end

    # Host-aware variant for TaskExecutor's batch path: the staging dir is
    # per-connecting-user now, so the check needs the same user the batch
    # was uploaded/executed with.
    private def self.missing_remote_binary_on_host?(result : JSON::Any, target : String, remote_user : String?) : Bool
      missing_remote_binary?(result, target, remote_plugin_dir(remote_user))
    end

    # Which steps of a batch script must be sent again after some step found
    # its plugin binary missing. Only the missing steps and the steps that
    # never got a result are re-sent: every other step already ran on the
    # target, and re-sending it repeats its side effects (a `file:` step
    # reruns and reports ok because the first run already created the
    # directory). Real ansible runs each task once, so its tasks are never
    # re-sent.
    def self.batch_steps_to_resend(interpreted : Hash(Int32, JSON::Any), module_names : Array(String), remote_user : String?) : Array(Int32)
      missing = (0...module_names.size).select do |idx|
        result = interpreted[idx]?
        result && missing_remote_binary_on_host?(result, "#{remote_plugin_dir(remote_user)}/#{module_names[idx]}", remote_user)
      end
      return [] of Int32 if missing.empty?

      (0...module_names.size).select { |idx| interpreted[idx]?.nil? || missing.includes?(idx) }
    end

    def self.host_state_satisfies_for_spec?(host_key : String, names : Array(String)) : Bool
      host_state_satisfies?(host_key, names)
    end

    private def self.missing_remote_binary?(result : JSON::Any, target : String, staging_dir : String) : Bool
      return false unless result["failed"]?.try(&.as_bool?)

      text = "#{result["stdout"]?.try(&.as_s?)}#{result["stderr"]?.try(&.as_s?)}"
      return false if text.empty?

      # A shell `exec` ENOENT reports "<path>: not found" - neither phrase
      # below covers it. This is a real become-path shape, not just the
      # suite's fake sudo (issue #2843): `become_method: su` runs the
      # plugin through `/bin/sh -c`, and a custom become-exe wrapper
      # script execs its argv, so a warm host-state entry that outlived a
      # /var/tmp staging wipe left the task failed here instead of
      # re-uploading. Requiring the phrase to follow OUR staging path
      # keeps the recovery from firing on a module's own "not found"
      # about some other file.
      shell_shape = text.matches?(/#{Regex.escape(staging_dir)}\/[^\s:]+: not found/)
      return false unless shell_shape ||
                          text.includes?("No such file or directory") ||
                          text.includes?("command not found")

      # The message has to be about OUR binary, not about some path the
      # module itself was asked to operate on.
      text.includes?(staging_dir) || target.includes?(staging_dir)
    end

    # Batch-path counterpart: one invalidation, one upload covering
    # every module the group needs.
    def self.recover_missing_plugins!(host : Host, plugin_names : Array(String), vars : Hash(String, JSON::Any)) : Nil
      conn = ConnectionSettings.resolve(host, vars)
      simple_names = plugin_names.map { |name| simple_plugin_name(name) }.uniq!

      drop_stale_plugin_beliefs(conn, simple_names)
      upload_plugins_to_host(host, simple_names, conn)
    end

    private def self.recover_missing_plugin!(host : Host, plugin_name : String, vars : Hash(String, JSON::Any)) : Nil
      conn = ConnectionSettings.resolve(host, vars)
      simple_name = simple_plugin_name(plugin_name)

      drop_stale_plugin_beliefs(conn, [simple_name])
      upload_plugins_to_host(host, [simple_name], conn)
    end

    # Everything this process came to believe about *conn*'s target
    # holding the named plugin binaries is wrong - a /var/tmp sweep
    # (systemd-tmpfiles on long-lived hosts), a host rebuilt behind the
    # same address, a hardening role remounting /tmp mid-play - and the
    # caller is about to prove it by uploading for real.
    #
    # Three stale beliefs rest on the same "the binary is there"
    # premise and all three die with it: the controller-side host-state
    # record (so the next run re-verifies), this process's own
    # uploaded-plugin memo, and the daemon circuit breaker's "this
    # connection's daemon cannot start" stamp (issue #1158). That stamp
    # exists only because the daemon spawn handshake failed against the
    # very binary that was missing - leaving it in place kept the whole
    # run on the per-task ssh path (the ~2x slower
    # first-run-after-a-sweep of that issue) even after the binary was
    # back and the daemon would have started fine. Public as a spec
    # seam.
    def self.drop_stale_plugin_beliefs(conn : ConnectionSettings, simple_names : Array(String)) : Nil
      host_key = conn.spec_key
      invalidate_host_state(host_key)
      if set = @@uploaded_plugins[host_key]?
        simple_names.each { |name| set.delete(name) }
      end
      SSHManager.clear_daemon_failures(conn.conn_host, conn.user, conn.port,
        SSHManager.connection_sig(conn.identity_file, conn.ssh_extra_options, conn.password, conn.ssh_executable))
    end

    # Uploads *plugin_name* to *host* if this run hasn't already put it
    # there. Pre-upload (batch_upload_plugins_for_playbook) covers
    # everything statically reachable from the playbook, but it cannot
    # see inside a runtime `include_tasks:`/`include_role:` - those name
    # a file that may itself be templated, so their contents are unknown
    # until they actually run. A module used *only* inside one therefore
    # reached the target with no binary present and failed with a bare
    # "staging_dir/set_fact: No such file or directory",
    # which is both confusing and, for a role like dev-sec's
    # os_hardening, fatal on the first included task.
    #
    # Calling this before every remote execution makes pre-upload a pure
    # optimization rather than a correctness requirement: it is a hash
    # lookup when the plugin is already there (the overwhelmingly common
    # case, since pre-upload got it), and costs the upload round trips
    # only the first time an unforeseen module is actually needed.
    def self.ensure_uploaded(host : Host, plugin_name : String, vars : Hash(String, JSON::Any)) : Nil
      simple_name = simple_plugin_name(plugin_name)
      conn = ConnectionSettings.resolve(host, vars)
      host_key = conn.spec_key

      # Belt-and-braces against the entry points' own registration pass:
      # every remote dispatch path funnels through here, so a host that
      # only acquires a connection password at RUNTIME (add_host:, a
      # set_fact) still gets it keyed for the SSH calls below. No-op
      # when no password is set - the overwhelmingly common case.
      # Keyed on the EFFECTIVE spec: a task-level ansible_user/port/
      # password registers under the triple this task's ssh calls are
      # actually keyed on, not the inventory's.
      if conn_password = conn.password
        SSHManager.register_connection_password(conn.conn_host, conn.user, conn.port, conn_password)
      end

      return if @@uploaded_plugins[host_key]?.try(&.includes?(simple_name))

      upload_plugins_to_host(host, [simple_name], conn)
    end
  end
end
