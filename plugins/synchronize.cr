#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/synchronize_rsync"

module Krikri
  # synchronize plugin (ansible.posix.synchronize) - the standalone binary
  # half of the port. The normal task-execution path dispatches this
  # binary when the action plugin's delegate host IS the task's own host
  # (Ansible's dest_is_local case): the module runs ON that host and
  # rsync works on two plain local paths with no remote shell at all.
  # It also serves `--async`/manual invocation on whatever host the
  # "local" rsync end is: it takes FINAL src/dest (already munged - plain
  # local paths, or user@host:path specs for rsync's own remote-shell
  # transport) and shells out to the `rsync` CLI with the Ansible module's
  # argument construction, via the shared SynchronizeRsync helper.
  # Idempotency (changed: false on a no-op rsync run) comes from rsync's
  # own itemized output - see SynchronizeRsync's changed-detection comment.
  class SynchronizePlugin < BasePlugin
    # Ansible module success shape: exit_json(changed=, msg=, rc=, cmd=,
    # stdout_lines=[, diff=]) - the empty msg is included (the key is passed
    # explicitly), and the controller backfills failed: false last.
    SUCCESS_KEY_ORDER = ["changed", "msg", "rc", "diff", "cmd", "stdout_lines"]
    # Real failure shape: fail_json(msg=err, rc=rc, cmd=cmdstr) - msg is
    # fail_json's named parameter so it lands after failed, and the
    # controller adds no *_lines (no stdout/stderr kwargs were passed).
    FAILURE_KEY_ORDER = ["rc", "cmd", "failed", "msg"]

    def execute : PluginResult
      src = @params["src"]?
      dest = @params["dest"]?

      if missing_paths?(src, dest)
        return PluginResult.new(changed: false, failed: true,
          msg: "synchronize requires both src and dest parameters are set")
      end
      src = src.to_s
      dest = dest.to_s

      # AnsibleModule setup is done, so the module's next act is its
      # _substitute_controller block: substitute_controller() on both paths,
      # failing outright when neither SSH_CLIENT nor SSH_CONNECTION is
      # exported - before it looks at either path, so the flag alone fails
      # an ordinary absolute-path task (issue #1629). This binary runs where
      # real's module runs, so its own environment is the faithful one.
      if true?(@params["_substitute_controller"]?)
        if addr = SynchronizeRsync.controller_addr
          src = SynchronizeRsync.substitute_controller(src, addr)
          dest = SynchronizeRsync.substitute_controller(dest, addr)
        else
          return PluginResult.new(changed: false, failed: true,
            msg: SynchronizeRsync::CONTROLLER_HOSTNAME_FAILURE)
        end
      end

      # Same key ladder as the action plugin's own rsync rsh lookup
      # (both spellings, then ANSIBLE_PRIVATE_KEY_FILE - issue #1067).
      private_key = @params["private_key"]? || get_identity_file
      dest_port = resolve_dest_port

      argv = SynchronizeRsync.build_argv(src, dest, @params, private_key, dest_port)
      # The module's `if '/' not in rsync: rsync = get_bin_path(rsync,
      # required=True)` runs before any rsync invocation: a host without
      # rsync fails the task with get_bin_path's searched-directories msg,
      # not with this engine's own "could not exec" error (issue #1643).
      unless rsync_bin = SynchronizeRsync.resolve_bin_path(argv[0])
        return PluginResult.new(changed: false, failed: true,
          msg: SynchronizeRsync.missing_executable_error(argv[0]))
      end
      argv[0] = rsync_bin

      if guard = preflight_failure(src, dest)
        return guard
      end
      result = SynchronizeRsync.run(argv)
      cmd_str = SynchronizeRsync.cmd_string(argv)

      unless result.rc == 0
        # Real: fail_json(msg=err, rc=rc, cmd=cmdstr) - msg is the raw
        # stderr even when empty (include_empty_msg keeps the key).
        return with_rsync_opts_warning(PluginResult.new(changed: false, failed: true,
          msg: result.error, include_empty_msg: true,
          rc: result.rc, cmd: cmd_str,
          key_order: FAILURE_KEY_ORDER))
      end

      changed = SynchronizeRsync.changed?(result.output, !SynchronizeRsync.parse_list(@params["link_dest"]?).empty?)
      out_clean = SynchronizeRsync.clean_output(result.output)

      outcome = PluginResult.new(changed: changed, failed: false, msg: out_clean,
        include_empty_msg: true, rc: 0, cmd: cmd_str,
        stdout_lines: out_clean.lines,
        key_order: SUCCESS_KEY_ORDER)
      # `if module._diff: diff = {'prepared': out_clean}`
      outcome.diff = JSON::Any.new({"prepared" => JSON::Any.new(out_clean)}) if @diff_mode
      with_rsync_opts_warning(outcome)
    end

    # AnsibleModule.warn() collects into self.warnings and _return_formatted
    # adds them to BOTH exit_json and fail_json results; only the guards
    # that fire before the rsync_opts loop (missing rsync, both-remote)
    # have no warning yet.
    private def with_rsync_opts_warning(result : PluginResult) : PluginResult
      if warning = SynchronizeRsync.rsync_opts_warning(@params)
        result.extra["warnings"] = JSON::Any.new([JSON::Any.new(warning)])
      end
      result
    end

    private def missing_paths?(src : String?, dest : String?) : Bool
      src.nil? || src.empty? || dest.nil? || dest.empty?
    end

    # The module's remaining pre-run guards, in its own order: both ends
    # remote (fail_json with rc=1, nothing else), then the link_dest
    # recursion test inside the flag loop.
    private def preflight_failure(src : String, dest : String) : PluginResult?
      if SynchronizeRsync.both_remote?(src, dest)
        return PluginResult.new(changed: false, failed: true,
          msg: SynchronizeRsync::BOTH_REMOTE_MESSAGE, rc: 1,
          key_order: FAILURE_KEY_ORDER)
      end
      if message = SynchronizeRsync.link_dest_recursion_error(dest, SynchronizeRsync.parse_list(@params["link_dest"]?))
        return with_rsync_opts_warning(PluginResult.new(changed: false, failed: true, msg: message))
      end
      nil
    end

    private def resolve_dest_port : Int32?
      if dest_port = @params["dest_port"]?
        return dest_port.strip.to_i if dest_port.strip =~ /\A\d+\z/
      end
      return @vars["ansible_port"].as_i if @vars["ansible_port"]?.try(&.as_i?)
      @host.port
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::SynchronizePlugin.new(config)
plugin.run
