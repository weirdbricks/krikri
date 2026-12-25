require "../plugin_manager"

module Krikri
  class PluginManager
    # Returns nil when the local daemon must not be used for this task, so
    # the caller falls through to the one-shot local exec. Mirrors
    # #execute_remote_plugin_transport's daemon gate: same
    # daemon_eligible?/daemon_enabled? switch (the --persistent-daemon
    # flag's semantic covers BOTH transports), same per-key
    # daemon_unavailable? circuit breaker, and the same
    # DaemonDispatchUnknownError -> failed-task / other-failure ->
    # fallback split. One additional local-only gate: the daemon binary
    # must be the fat plugin (one binary serves every module by name),
    # because the standalone builds (debug/assert/fail/set_fact/pause -
    # reachable here only via async:/manual invocation) have no --daemon
    # mode; a daemon attempt on one would fail three times, trip the
    # breaker and never fall back transparently, so it is skipped up front
    # instead.
    private def self.try_local_daemon(plugin_name : String, config : String, host : Host, become : Bool, become_user : String?, become_password : String?, task_timeout : Int64? = nil, become_flags : String? = nil, daemon_scope : String? = nil, become_method : String? = nil) : JSON::Any?
      task_timeout = normalize_task_timeout(task_timeout)
      return nil unless @@daemon_enabled
      # A `timeout:` task's deadline kill needs a process it owns - a
      # plugin running INSIDE the resident daemon process cannot be
      # killed without killing the daemon itself (and its in-flight
      # request classification - dispatched-or-not - would be lost).
      # Such a task takes the one-shot path below, whose deadline kill
      # SIGKILLs a process group of exactly one plugin run. Same
      # treatment as the ssh daemon's gate in
      # #execute_remote_plugin_transport.
      return nil if task_timeout_applies?(task_timeout)
      return nil unless daemon_eligible?(plugin_name, become, become_flags, become_method)

      plugin_path = get_local_plugin_path(plugin_name)
      return nil unless local_daemon_capable?(plugin_path)

      # The exact same escalation decision the one-shot path below makes:
      # a become_user equal to the invoking user (or become not needed at
      # all) runs the daemon unprivileged, everything else spawns it under
      # the same sudo wrapper - and the staged binary copy the one-shot
      # path uses for become execs is what the become daemon launches
      # from, so a krikri-playbook install dir the become_user cannot
      # traverse is handled identically on both paths.
      sudo_user = become_needed?(become, become_user, local_username) ? become_user : nil
      # Same per-key circuit breaker the ssh daemon path checks before
      # building a request: after MAX_DAEMON_FAILURES consecutive failures
      # a key stops being attempted at all, so a host where the daemon can
      # never come up doesn't pay a wasted spawn attempt on every
      # remaining task.
      return nil if LocalPluginDaemon.daemon_unavailable?(host.name, sudo_user, daemon_scope)
      plugin_path = staged_local_plugin_path(plugin_name, plugin_path) if sudo_user

      result = begin
        LocalPluginDaemon.send(
          host.name,
          simple_plugin_name(plugin_name),
          JSON.parse(config),
          plugin_path,
          become_user: sudo_user,
          become_password: become_password,
          daemon_scope: daemon_scope,
        )
      rescue ex : SSHManager::DaemonDispatchUnknownError
        # The request reached the daemon but its response did not come
        # back intact - the module may have executed, and its result is
        # unknown. Silently re-running it over the one-shot path below
        # would double-apply a possibly non-idempotent action, so fail
        # the task instead. Same result shape the ssh daemon path returns
        # (see daemon_dispatch_unknown_result).
        return daemon_dispatch_unknown_result(ex)
      rescue IO::Error | JSON::ParseException
        # Spawn/write/read failure (or an unparseable config, before
        # anything was sent) - the request never went out in full (or the
        # daemon never came up). Fall through to the one-shot local path
        # below, unchanged, for this one task.
        return nil
      rescue ex
        # run_io_with_timeout raises a bare Exception for its own deadline
        # (local_plugin_daemon.cr), and its timeout leg gives the fiber no
        # chance to report whether the frame reached the daemon - but the
        # send() write leg re-raises its timeout undispatched (only a
        # response loss becomes DaemonDispatchUnknownError, rescued
        # above), so this timeout takes the same fallback. Anything else
        # (a programming error in the daemon client) stays loud.
        return nil if ex.message.to_s.includes?("daemon request timed out")
        raise ex
      end

      # Same failed/changed backfill + warnings/deprecations reordering
      # every OTHER module-wire parse goes through (the one-shot local
      # spawn, the remote one-shot/batch interpretation, and the ssh
      # daemon's response via execute_remote_plugin's transport wrap) -
      # the daemon response is the plugin's raw wire JSON, which omits
      # both keys on success, exactly like every other transport's.
      normalize_module_result(result)
    end

    # Whether *plugin_path* is (a hardlink of) the fat plugin binary - the
    # only local build shape that implements `--daemon`. Detected by inode
    # identity with the build's .fat-plugin artifact (hardlinks share one
    # inode, so every per-module name matches without caring which name
    # launched the daemon - the dispatch table is compiled in, same
    # reasoning as the ssh daemon's remote path), and by path when the
    # resolved plugin IS the fat binary itself.
    private def self.local_daemon_capable?(plugin_path : String) : Bool
      fat_path = fat_plugin_path || return false
      begin
        File.same?(plugin_path, fat_path)
      rescue File::Error
        false # a missing path is "not the fat binary", never an error to raise
      end
    end

    private def self.fat_plugin_path : String?
      if executable = (@@executable_path ||= Process.executable_path)
        compiled = File.join(File.dirname(executable), "plugins", ".fat-plugin")
        return compiled if File.exists?(compiled)
      end

      cwd_fat = "./bin/plugins/.fat-plugin"
      return cwd_fat if File.exists?(cwd_fat)

      nil
    end
  end
end
