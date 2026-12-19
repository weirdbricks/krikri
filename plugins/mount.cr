#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"

module Krikri
  # Mount plugin - manages /etc/fstab entries and (optionally) actually
  # mounts/unmounts a filesystem. Compatible with Ansible's
  # ansible.posix.mount module.
  #
  # Supported parameters:
  # - path: mount point (required)
  # - src / fstype: device and filesystem type (required when
  #   state: present or mounted, matching Ansible's own
  #   required_if - confirmed via its actual argument_spec, not assumed)
  # - opts: mount options (default "defaults")
  # - dump / passno: fstab fields (default "0")
  # - boot: whether the filesystem mounts on boot (default true) - false
  #   appends "noauto" to opts, matching Ansible's behavior exactly
  # - fstab: path to the fstab file (default /etc/fstab)
  # - backup: copy the fstab file to a timestamped backup before writing
  #   (default false)
  # - state: present | absent | absent_from_fstab | mounted | unmounted |
  #   remounted (required)
  # - check_mode: report what would change without writing anything or
  #   mounting/unmounting
  #
  # Fstab line format and idempotency logic (matched by `path`, comparing
  # src/fstype/opts/dump/passno) verified by reading the
  # ansible.posix mount.py source directly, not assumed from docs -
  # updates the matching line in place (preserving every other line
  # byte-for-byte) rather than removing and re-appending.
  #
  # Native vs shell-out: the fstab file-editing calls (`cat` -> native
  # `File.read_lines(chomp: false)`, `cp` backup -> native `File.copy`,
  # `mkdir -p` -> native `Dir.mkdir_p`) are converted to native Crystal
  # for local connections, like the other file plugins - but, unlike
  # those, mount genuinely supports remote hosts (its fstab write path
  # already branches on `local_connection?`), so each one keeps an
  # SSH branch back to the shell command for non-local hosts, where a
  # native `File.*` call would read/write the control node's filesystem
  # instead of the target's. The actual `mount`/`umount`/`mountpoint`
  # calls are genuine system operations and stay shelled-out either way.
  #
  # state: remounted (Linux `mount -o remount[,opts] [-T fstab] path`,
  # verified against Ansible.posix mount.py's own `remount()`
  # function source, not assumed - the BSD `-u` variant isn't
  # implemented, Linux-only like the rest of this plugin) always reports
  # `changed: true` on success, matching Ansible's own documented
  # behavior (a remount is inherently "did something," not a state
  # comparison). If `opts:` is given (and isn't the literal string
  # `"defaults"`) and the remount command itself fails, this fails with
  # Ansible's own exact message rather than silently doing nothing -
  # verified against the source, not paraphrased. When `opts:` is
  # absent/`"defaults"` and the remount command fails instead (e.g. the
  # mount point isn't actually in `fstab` yet, which `remounted` expects
  # is exactly the common case where a fstab entry was just added in the
  # same task/play), Ansible falls back to a full `umount` + `mount`
  # cycle using the fstab entry (a bare `mount <path>` with no `-t`/`-o`
  # consults fstab for the matching line) - implemented here too now, and
  # only fails for real if BOTH the remount attempt AND that fallback
  # cycle fail. No path in this plugin is exit-code-blind anymore -
  # every `mount`/`umount` invocation propagates a real command failure
  # as a task failure with the command's own stdout/stderr, matching
  # Ansible.posix.mount's verified `fail_json` behavior.
  #
  # state: ephemeral (`path`/`src`/`fstype` required, same as
  # `present`/`mounted` - verified against Ansible's own
  # `required_if`) mounts without ever touching `fstab` at all, matching
  # Ansible's own "The fstab is completely ignored" behavior -
  # `fstab:`/`backup:`/`dump:`/`passno:` are all accepted but silently
  # have no effect here, same as Ansible. If the mount point isn't
  # currently mounted, this creates it (`mkdir -p`) and mounts for real
  # (`mount -t <fstype> -o <opts> <src> <path>`, `opts:` verified to still
  # get `boot: false`'s `noauto` treatment even though there's no fstab
  # entry to append it to - confirmed against observed behavior,
  # which computes that unconditionally before the ephemeral-specific
  # fstab skip). If it's *already* mounted, Ansible compares the
  # mount table's actual current source device against the requested
  # `src:` (a new `current_mount_source`, reading `/proc/mounts` - no
  # `findmnt` dependency, matching the same "no new binary requirement"
  # preference the rest of this codebase already has) - a match triggers
  # a remount (reusing the exact same `mount -o remount[,opts]` shape
  # `state: remounted` already implements above); a mismatch fails
  # clearly with Ansible's own exact message rather than risking an
  # unwanted unmount/override, matching its own documented behavior:
  # "the module will fail to avoid unexpected unmount or mount point
  # override." Always `changed: true` on success either way (both the
  # fresh-mount and the source-matches-so-remount paths set it), matching
  # Ansible's own documented behavior exactly - verified against its
  # source, not just the one-line doc summary.
  #
  # Not implemented: Solaris/BSD-specific vfstab handling (Linux fstab
  # format only), `opts_no_log`, `fstab` `backup`'s exact filename format
  # (a reasonable equivalent is used instead).
  class MountPlugin < BasePlugin
    DEFAULT_FSTAB = "/etc/fstab"

    def execute : PluginResult
      # Ansible.posix.mount rejects ANY parameter outside its own
      # argument_spec at module-arg validation, before any action runs -
      # this engine silently ignored the unknown key and wrote the fstab
      # entry anyway (changed=true on a task Ansible fails). Found
      # via the podman-diff mount_edge_cases M3 harness case; message
      # live-verified against the Ansible module's own output for this exact
      # task. check_mode/diff_mode/_module_name/_verbosity/_environment
      # are engine-internal keys injected by the executor (see
      # build_plugin_config), not part of Ansible's argument_spec, so none
      # are rejected. The parenthesized alias list mirrors Ansible's msg (name).
      # Every engine-internal key carries a leading underscore - including
      # __krikri_remote_tty, which rides with EVERY remote dispatch (see
      # executor_run_loop.cr) - so the whole prefix is exempt here, the way
      # dnf/yum/systemd already do it; without that a remote mount task
      # failed with "Unsupported parameters ... __krikri_remote_tty" where
      # real ansible ran it (issue #1771).
      mount_supported = {"backup", "boot", "dump", "fstab", "fstype", "opts", "opts_no_log", "passno", "path", "src", "state", "name"}
      mount_internal = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment"}
      unsupported = @params.keys.reject { |k| mount_supported.includes?(k) || mount_internal.includes?(k) || k.starts_with?("_") }
      unless unsupported.empty?
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unsupported parameters for (ansible.posix.mount) module: #{unsupported.sort.join(", ")}. " \
               "Supported parameters include: backup, boot, dump, fstab, fstype, opts, opts_no_log, " \
               "passno, path, src, state (name)."
        )
      end

      # `name:` is Ansible's own documented alias for `path:` (the
      # module's original param name, predating `path:` - still commonly
      # used in real-world roles, e.g. geerlingguy.swap's own "Manage
      # swap file entry in fstab." task: `mount: {name: none, src: ...}`).
      path = @params["path"]? || @params["name"]?
      state = @params["state"]?
      unless path && state
        return PluginResult.new(changed: false, failed: true, msg: "missing required argument: path and state are both required")
      end
      path = expand_tilde(path)

      unless %w[present absent absent_from_fstab mounted unmounted remounted ephemeral].includes?(state)
        return PluginResult.new(changed: false, failed: true, msg: "state must be one of present, absent, absent_from_fstab, mounted, unmounted, remounted, ephemeral")
      end

      if %w[present mounted ephemeral].includes?(state) && !(@params["src"]? && @params["fstype"]?)
        return PluginResult.new(changed: false, failed: true, msg: "state is #{state} but all of the following are missing: src, fstype")
      end

      run(path, state)
    end

    private def run(path : String, state : String) : PluginResult
      fstab = @params["fstab"]? || DEFAULT_FSTAB
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Real mount.py creates a missing fstab file BEFORE any state
      # handling (except ephemeral, which ignores fstab entirely), even
      # in check mode: `if not os.path.exists(args['fstab'])` - makedirs
      # the parent when missing, then `open(args['fstab'], 'a')`. A bare
      # relative filename has os.path.dirname() == '' and
      # os.makedirs('') raises FileNotFoundError - an UNCAUGHT module
      # exception Ansible 2.19.11 surfaces as "Task failed: Module failed:
      # [Errno 2] No such file or directory: ''" (live-verified) -
      # emulated here the same way apt's python-apt SystemError is.
      unless state == "ephemeral"
        if failure = ensure_fstab_file(fstab)
          # Only the missing-parent-directory case is an UNCAUGHT module
          # exception in mount.py, which never reaches exit_json/fail_json
          # and so drops module.warn's list; the open failures below it
          # are real fail_json calls and keep it.
          return failure if failure.extra.has_key?("_ansible_error_detail")
          return attach_ignored_boot_warning(failure)
        end
      end

      result = begin
        case state
        when "present", "mounted" then run_present(path, state, fstab, check_mode)
        when "unmounted"          then run_unmounted(path, check_mode)
        when "remounted"          then ensure_remounted(path, check_mode)
        when "ephemeral"          then ensure_ephemeral(path, check_mode)
        else                           run_absent(path, state, fstab, check_mode)
        end
      rescue ex : FstabOpenCrash
        return PluginResult.module_crash(ex.detail)
      end
      attach_ignored_boot_warning(result)
    end

    # Real mount.py opens the fstab with a bare `open(...)` - 'w' in
    # write_fstab(), 'r' in both the present and absent readers - with no
    # try/except around it, so an fstab the module may not open ends the
    # module with an UNCAUGHT OSError. The controller reports that under
    # the generic "Task failed: Module failed: " brief as str(OSError),
    # e.g. "[Errno 13] Permission denied: '/etc/fstab'" (live-verified vs
    # 2.21.6 running non-root against /etc/fstab). Crystal's File::Error
    # text ("Error opening file with mode 'w': ...") is a different
    # sentence and would otherwise reach the fatal msg under the engine's
    # "Plugin execution failed: " wrapper, which real never prints, so the
    # reason travels out to run() as this exception and is rebuilt into
    # the crash result there.
    private class FstabOpenCrash < Exception
      getter detail : String

      def initialize(@detail : String)
        super(@detail)
      end
    end

    private def fstab_open_crash(error : File::Error, path : String) : FstabOpenCrash
      detail = if errno = error.os_error
                 "[Errno #{errno.value}] #{errno.message}: '#{path}'"
               else
                 error.message.to_s
               end
      FstabOpenCrash.new(detail)
    end

    # Real mount.py's own pre-state fstab creation (runs even in check
    # mode - it is outside any check_mode guard). Returns a failure
    # PluginResult when Ansible would have failed here, nil when
    # execution continues.
    private def ensure_fstab_file(fstab : String) : PluginResult?
      return nil if remote_file_exists?(fstab)

      # os.path.dirname('uybxfa') == '' (Crystal's File.dirname would say
      # "." - not the same contract); os.path.exists('') is False.
      dirname = fstab.includes?('/') ? File.dirname(fstab) : ""
      exists = dirname.empty? ? false : dir_exists?(dirname)
      unless exists
        if dirname.empty?
          # os.makedirs('') raises FileNotFoundError: uncaught, the module
          # crash real renders as "Task failed: Module failed: ..." in both
          # the [ERROR] block and the fatal msg.
          detail = "[Errno 2] No such file or directory: ''"
          return PluginResult.module_crash(detail)
        end
        if local_connection?
          Dir.mkdir_p(dirname)
        else
          remote_exec("mkdir -p #{shell_single_quote(dirname)}")
        end
      end

      if local_connection?
        begin
          # mount.py's `open(args['fstab'], 'a')` creates the file with
          # Python's 0666, so the umask decides the mode (0664 under
          # umask 002). Crystal's File.touch/File.write default to 0644,
          # which already lacks group-write and so ignores umask 002.
          File.open(fstab, "a", perm: 0o666) { }
        rescue e : File::AccessDeniedError
          return fstab_open_failure(fstab, permission: true, detail: e.message.to_s)
        rescue e
          return fstab_open_failure(fstab, permission: false, detail: e.message.to_s)
        end
      else
        result = remote_exec("touch #{shell_single_quote(fstab)}")
        if result[:exit_code] != 0
          return fstab_open_failure(fstab,
            permission: result[:stderr].includes?("Permission denied"),
            detail: result[:stderr])
        end
      end
      nil
    end

    # Ansible's two open-failure fail_json texts.
    private def fstab_open_failure(fstab : String, permission : Bool, detail : String) : PluginResult
      if permission
        PluginResult.new(changed: false, failed: true,
          msg: "Failed to open #{fstab} due to permission issue")
      else
        PluginResult.new(changed: false, failed: true,
          msg: "Failed to open #{fstab} due to #{detail}")
      end
    end

    private def dir_exists?(path : String) : Bool
      if local_connection?
        Dir.exists?(path)
      else
        remote_exec("test -d #{shell_single_quote(path)}")[:exit_code] == 0
      end
    end

    private def run_present(path : String, state : String, fstab : String, check_mode : Bool) : PluginResult
      pre_lines = read_fstab(fstab)
      fstab_changed, backup_file = set_fstab_entry(path, fstab, check_mode)
      if state == "mounted"
        mount_result = ensure_mounted(path, fstab_changed, check_mode)
        # Real mount's failures are all bare fail_json(msg=...) - no
        # name/fstab/backup_file echo, and NO changed either: fail_json's
        # default is changed=False, so a mount that fails AFTER the fstab
        # entry was written still reports changed: false (the fstab edit
        # is not counted) - live-verified vs 2.19.11 with an unknown
        # fstype (mount(8) rejects it after the fstab write succeeded).
        if error = mount_result[:error]
          # Real mount.py restores the pre-edit fstab (write_fstab with
          # the backup lines) and rmdirs the mountpoint dirs it created
          # when the mount command fails - "A non-working fstab entry may
          # break the system at the reboot, so undo all the changes if
          # possible" (ansible/ansible#59183). Without the restore the
          # entry lingers and a later state=absent cleanup task reports
          # changed where Ansible reports ok (round 993003 kop_storage cold
          # recap: the /var/tmp/kop_mntfail cleanup loop item). Both
          # undo steps swallow failures, as Ansible's try/except does.
          if fstab_changed && !check_mode
            begin
              # Real's undo goes through write_fstab AGAIN, and that
              # helper backs the just-written fstab up before restoring
              # it whenever `backup: true` (write_fstab ->
              # module.backup_local) - so a failed mount leaves TWO
              # backup files, the second holding the post-edit fstab.
              # Krikri's restore used to skip that second backup, which
              # kpg's host-state oracle reported as a state divergence
              # (issue #3112).
              backup_fstab(fstab) if true?(@params["backup"]?)
              write_fstab(fstab, pre_lines)
            rescue
              nil
            end
          end
          if !check_mode
            mount_result[:created].reverse_each do |dir|
              begin
                if local_connection?
                  Dir.delete(dir)
                else
                  remote_exec("rmdir #{shell_single_quote(dir)}")
                end
              rescue
                nil
              end
            end
          end
          return PluginResult.new(changed: false, failed: true, msg: error)
        end
        mount_changed = mount_result[:changed]
      else
        mount_changed = false
      end
      success_result(fstab_changed || mount_changed, path, fstab, backup_file)
    end

    private def run_unmounted(path : String, check_mode : Bool) : PluginResult
      changed, error = ensure_unmounted(path, check_mode)
      return PluginResult.new(changed: false, failed: true, msg: error) if error
      # mount.py's exit_json(**args) echoes src/fstype whenever the task
      # passed them, for every state - state: unmounted included
      # (live-verified vs 2.21.6 + ansible.posix 2.1.0, #2645).
      success_result(changed, path, @params["fstab"]? || DEFAULT_FSTAB, "")
    end

    # state: absent is gated on the fstab edit, not on the mount table:
    # mount.py only unmounts and removes the mount point directory when
    # unset_mount() actually dropped a line. A path mounted by hand (no
    # fstab entry) is therefore left mounted and reports changed: false,
    # while a path that was in fstab loses its mount point directory even
    # when nothing was mounted on it (live-verified vs 2.21.6 +
    # ansible.posix 2.1.0, #2645).
    private def run_absent(path : String, state : String, fstab : String, check_mode : Bool) : PluginResult
      fstab_changed, backup_file = remove_fstab_entry(path, fstab, check_mode)
      return success_result(fstab_changed, path, fstab, backup_file) unless state == "absent" && fstab_changed
      return success_result(true, path, fstab, backup_file) if check_mode

      _, error = ensure_unmounted(path, check_mode)
      # Same fail_json shape as run_present: changed defaults to False on
      # every real failure, even one after an fstab edit.
      return PluginResult.new(changed: false, failed: true, msg: error) if error

      if remote_file_exists?(path)
        if detail = rmdir_path(path)
          return PluginResult.new(changed: false, failed: true, msg: "Error rmdir #{path}: #{detail}")
        end
      end

      success_result(true, path, fstab, backup_file)
    end

    # mount.py's `os.rmdir(name)` in state: absent, whose failure is
    # fail_json("Error rmdir %s: %s") with str(OSError) - e.g.
    # "[Errno 39] Directory not empty: '/mnt/x'". A local rmdir hands back
    # the same errno, so the text is rebuilt from it; a remote one only
    # prints rmdir(1)'s message, so the two failures a mount point can hit
    # are rebuilt from that. nil on success.
    private def rmdir_path(path : String) : String?
      if local_connection?
        begin
          Dir.delete(path)
          return nil
        rescue error : File::Error
          if errno = error.os_error
            return "[Errno #{errno.value}] #{errno.message}: '#{path}'"
          end

          return error.message.to_s
        end
      end

      result = remote_exec("rmdir #{shell_single_quote(path)}")
      return nil if result[:exit_code] == 0

      stderr = result[:stderr]
      {"Directory not empty" => 39, "Permission denied" => 13, "No such file or directory" => 2}.each do |message, errno|
        return "[Errno #{errno}] #{message}: '#{path}'" if stderr.includes?(message)
      end
      stderr
    end

    # Ansible.posix.mount echoes the effective fstab fields back in
    # every successful result. Verified live against Ansible
    # (ansible.posix 2.2.2 ad-hoc CLI comparison, privileged podman
    # container, 2026-09-13): every success carries name (the mount
    # point), fstab, backup_file ("" when none was created), boot
    # ("yes"/"no"), opts, dump, and passno - with src and fstype
    # included whenever the task actually passed those params (real
    # only copies `module.params[key]` into its args dict when it is
    # not None, so an absent fstype param means NO fstype key in the
    # result at all, not an empty string - re-verified 2026-09-29 with
    # state=absent/unmounted tasks passing src but no fstype). The
    # values are threaded through the fields the plugin already
    # computed to build/edit the fstab entry (raw_fields), not
    # recomputed.
    private def result_fields(path : String, fstab : String, backup_file : String) : Hash(String, String)
      desired = raw_fields(path)
      fields = {
        "name"        => path,
        "fstab"       => fstab,
        "backup_file" => backup_file,
        "boot"        => true?(@params["boot"]?, default: true) ? "yes" : "no",
        "opts"        => desired[3],
        "dump"        => desired[4],
        "passno"      => desired[5],
      }
      fields["src"] = desired[0] if @params["src"]?
      fields["fstype"] = desired[2] if @params["fstype"]?
      fields
    end

    private def success_result(changed : Bool, path : String, fstab : String, backup_file : String, msg : String = "") : PluginResult
      result = PluginResult.new(changed: changed, failed: false, msg: msg)
      result_fields(path, fstab, backup_file).each do |key, value|
        result.extra[key] = JSON::Any.new(value)
      end
      # Real mount.py's single success exit is
      # `module.exit_json(changed=changed, **args)` with args ordered
      # name, opts, dump, passno, fstab, boot, backup_file, then the
      # user-specified src/fstype overrides appended (live-verified
      # against Ansible 2.19.11 via a registered {{ r | to_json }} dump in
      # the podman container: state=absent, changed and unchanged runs
      # and check mode all identical). ansible.posix 2.1.x's args ALSO
      # carry `warnings`, and ansible-core's _return_formatted deprecates
      # that kwarg outright - so every SUCCESS result on that line
      # carries the entry and prints the [DEPRECATION WARNING] line
      # (live-verified against 2.21.6 + ansible.posix 2.1.0, issue
      # #1027), while fail_json (which passes msg only) never does.
      # ansible.posix 2.2.0 stopped passing `warnings` to exit_json (it
      # warns through `AnsibleModule.warn` now) and triggers no
      # deprecation - the 2.1.x-vs-2.2.x split behind issues #906 and
      # #1027. The release the controller resolves decides which module
      # line is modeled: the entry rides only when that is the 2.1.x one
      # (issue #1060 printed it against a 2.2.x tree), the same gate
      # firewalld_info.cr's identical helper takes.
      result.key_order = ["changed", "name", "opts", "dump", "passno", "fstab", "boot", "backup_file", "src", "fstype"]
      add_exit_json_warnings_deprecation(result) if resolved_collection_version_before?(2, 2, 0)
      result
    end

    # The exact stderr text ansible-core renders for mount.py's
    # `warnings`-in-exit_json deprecation (see firewalld_info.cr's
    # identical helper - same shape, same reason: the module passes its
    # `warnings` list to exit_json, which ansible-core's _return_formatted
    # deprecates outright; the structured entry rides every SUCCESS
    # result into registered vars, live-verified against 2.21.6). Called
    # only for the 2.1.x module line, whose args carry that kwarg - see
    # success_result's own gate.
    CORE_WARNINGS_DEPRECATION_TEXT = "Passing `warnings` to `exit_json` or `fail_json` is deprecated. " \
                                     "This feature will be removed from ansible-core version 2.23. " \
                                     "Use `AnsibleModule.warn` instead."

    private def add_exit_json_warnings_deprecation(result : PluginResult) : Nil
      # The entry's key order is the one ansible-core's _return_formatted
      # builds - msg, collection_name, version, deprecator - and
      # BasePlugin#attach_module_utils_import_deprecations prepends the
      # module's own import deprecations ahead of it, the order ansible
      # records them in.
      result.extra["deprecations"] = JSON.parse([{
        "msg"             => "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
        "collection_name" => "ansible.builtin",
        "version"         => "2.23",
        "deprecator"      => {"resolved_name" => "ansible.builtin", "type" => nil},
      }].to_json)
      result.extra["_ansible_core_deprecations"] = JSON.parse([CORE_WARNINGS_DEPRECATION_TEXT].to_json)
    end

    # mount.py appends `noauto` for boot: false UNCONDITIONALLY - it splits
    # args['opts'], appends and rejoins, with no duplicate check - so
    # `opts: noauto` + `boot: false` really does produce `noauto,noauto` in
    # both the fstab line and the returned opts (live-verified vs 2.21.6 +
    # ansible.posix 2.1.0, issue #2645).
    private def desired_opts : String
      opts = @params["opts"]? || "defaults"
      return opts if true?(@params["boot"]?, default: true)

      (opts.split(",") << "noauto").join(",")
    end

    # mount.py's own noauto handling on Linux/BSD: an explicit `noauto` in
    # `opts` already keeps the mount out of boot, so boot=true is ignored
    # and the caller is told through module.warn instead. rolehippie.storage
    # mounts a cifs share whose `opts` defaults start with `noauto` and the
    # round's check-phase recap carries this line; krikri printed none.
    # It fires before the state dispatch, so every result that reaches
    # exit_json or fail_json carries it, and the split is not stripped,
    # exactly like `'noauto' in args['opts'].split(',')`.
    IGNORED_BOOT_WARNING = "Ignore the 'boot' due to 'opts' contains 'noauto'."

    private def attach_ignored_boot_warning(result : PluginResult) : PluginResult
      return result unless true?(@params["boot"]?, default: true) && desired_opts.split(",").includes?("noauto")

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(existing + [JSON::Any.new(IGNORED_BOOT_WARNING)])
      result
    end

    # The six fstab fields this task wants, unescaped - the values mount.py
    # echoes back in its result.
    private def raw_fields(path : String) : Array(String)
      src = @params["src"]? || ""
      fstype = @params["fstype"]? || ""
      dump = @params["dump"]? || "0"
      passno = @params["passno"]? || "0"
      [src, path, fstype, desired_opts, dump, passno]
    end

    # mount.py's _escape_fstab(): a field written to (or compared with) an
    # fstab line has backslash, space and ampersand escaped, in that order -
    # the backslash replacement runs first so it never re-escapes the
    # backslashes it just introduced. Without it a mount point whose name
    # contains a space is written raw (`/mnt/a b`) where mount.py writes
    # `/mnt/a\040b` (live-verified vs 2.21.6 + ansible.posix 2.1.0, #2645).
    private def escape_fstab(value : String) : String
      value.gsub('\\', "\\134").gsub(' ', "\\040").gsub('&', "\\046")
    end

    private def escaped_fields(path : String) : Array(String)
      raw_fields(path).map { |value| escape_fstab(value) }
    end

    # One fstab line, split the way mount.py splits it. dump/passno stay nil
    # for a 4- or 5-column line: mount.py pre-seeds them with the int 0 and
    # never overwrites them when the column is absent, and an int never
    # equals a string arg - so every such line counts as changed and gets
    # rewritten with all six columns (live-verified, #2645).
    private record FstabLine, src : String, name : String, fstype : String,
      opts : String, dump : String?, passno : String?

    # mount.py's writer recognises a 4-, 5- or 6-column Linux line.
    private def fstab_entry(line : String) : FstabLine?
      fields = line.split('#').first.strip.split
      return nil unless {4, 5, 6}.includes?(fields.size)

      FstabLine.new(fields[0], fields[1], fields[2], fields[3], fields[4]?, fields[5]?)
    end

    # Its remover is stricter: unset_mount only recognises exactly six
    # columns and counts them on the whole line (a trailing comment makes it
    # a longer line, so the entry is kept), so a short or commented line for
    # the same path survives even state: absent.
    private def fstab_removal_entry(line : String) : FstabLine?
      stripped = line.strip
      return nil if stripped.empty? || stripped.starts_with?('#')

      fields = stripped.split
      return nil unless fields.size == 6

      FstabLine.new(fields[0], fields[1], fields[2], fields[3], fields[4]?, fields[5]?)
    end

    # mount.py's match test, including its swap special case: every swap
    # entry shares the `none` destination, so when `src` is given the line
    # only belongs to this task when the src agrees too - without that, a
    # task for a second swap file rewrote (or removed) the first one's line
    # instead (live-verified vs 2.21.6 for present and absent, #2645).
    private def fstab_line_matches?(line : FstabLine, escaped : Array(String)) : Bool
      return false unless line.name == escaped[1]
      return true unless line.name == "none" && line.fstype == "swap"

      src = @params["src"]?
      src.nil? || line.src == src
    end

    # mount.py merges field by field, replacing only the ones that differ
    # from the wanted (escaped) value.
    private def merge_fstab_line(line : FstabLine, escaped : Array(String)) : {String, Bool}
      changed = false
      values = [line.src.as(String?), line.name.as(String?), line.fstype.as(String?), line.opts.as(String?), line.dump, line.passno]
      merged = values.map_with_index do |value, index|
        if value == escaped[index]
          value.as(String)
        else
          changed = true
          escaped[index]
        end
      end
      {merged.join(" "), changed}
    end

    # Reads `fstab`, updates (or appends) the line for `path`, and writes
    # it back only if something actually changed - matching
    # Ansible's field-by-field comparison (src/fstype/opts/dump/passno),
    # not a whole-line string comparison, so unrelated formatting in an
    # existing line (extra whitespace, a trailing comment) isn't churned.
    private def set_fstab_entry(path : String, fstab : String, check_mode : Bool) : {Bool, String}
      escaped = escaped_fields(path)
      lines = read_fstab(fstab)
      found = false
      changed = false

      new_lines = lines.map do |line|
        entry = fstab_entry(line)
        next line unless entry && fstab_line_matches?(entry, escaped)

        found = true
        merged, line_changed = merge_fstab_line(entry, escaped)
        changed = true if line_changed
        # mount.py tests the module-wide flag here, not this line's own
        # result, so once any entry changed every later matching line is
        # rewritten in its normalised six-column form too.
        changed ? merged + "\n" : line
      end

      unless found
        new_lines << escaped.join(" ") + "\n"
        changed = true
      end

      # mount.py terminates every line it writes, including one the original
      # file ended without a newline - appending an entry after such a line
      # would otherwise glue the two together.
      if changed
        new_lines = new_lines.map { |line| line.ends_with?('\n') ? line : line + "\n" }
      end

      persist_fstab(fstab, new_lines, changed, check_mode)
    end

    private def persist_fstab(fstab : String, lines : Array(String), changed : Bool, check_mode : Bool) : {Bool, String}
      backup_file = ""
      if changed && !check_mode
        backup_file = backup_fstab(fstab) if true?(@params["backup"]?)
        write_fstab(fstab, lines)
      end

      {changed, backup_file}
    end

    private def remove_fstab_entry(path : String, fstab : String, check_mode : Bool) : {Bool, String}
      escaped = escaped_fields(path)
      lines = read_fstab(fstab)
      changed = false

      new_lines = lines.reject do |line|
        entry = fstab_removal_entry(line)
        matches = entry && fstab_line_matches?(entry, escaped)
        changed = true if matches
        matches
      end

      persist_fstab(fstab, new_lines, changed, check_mode)
    end

    private def read_fstab(fstab : String) : Array(String)
      return [] of String unless remote_file_exists?(fstab)
      if local_connection?
        # chomp: false so the trailing newline is kept on every line,
        # letting `lines.join` in write_fstab reproduce the file
        # byte-for-byte (same contract the old `cat ... | lines(chomp:
        # false)` satisfied).
        begin
          File.read_lines(fstab, chomp: false)
        rescue error : File::Error
          raise fstab_open_crash(error, fstab)
        end
      else
        remote_exec("cat #{shell_single_quote(fstab)}")[:stdout].lines(chomp: false)
      end
    end

    private def write_fstab(fstab : String, lines : Array(String)) : Nil
      content = lines.join
      if local_connection?
        begin
          File.write(fstab, content)
        rescue error : File::Error
          raise fstab_open_crash(error, fstab)
        end
      else
        tmp = File.tempname
        File.write(tmp, content)
        remote_upload(tmp, fstab)
        File.delete(tmp)
      end
    end

    # Naming matches Ansible's backup_local() helper (used by
    # mount.py's backup): <fstab>.<file-owner-uid>.<YYYY-MM-DD@HH:MM:SS>~
    # - live-verified against Ansible 2026-09-13.
    private def backup_fstab(fstab : String) : String
      uid = remote_exec("stat -c %u #{shell_single_quote(fstab)}")[:stdout].strip
      backup_path = "#{fstab}.#{uid}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
      if local_connection?
        File.copy(fstab, backup_path)
      else
        remote_exec("cp #{shell_single_quote(fstab)} #{shell_single_quote(backup_path)}")
      end
      backup_path
    end

    private def currently_mounted?(path : String) : Bool
      remote_exec("mountpoint -q #{shell_single_quote(path)}")[:exit_code] == 0
    end

    # Returns {changed, error_message_or_nil, created_dirs}. Proactive
    # audit fix (the same "real command failure silently discarded" shape
    # found and fixed elsewhere this same pass, in sysctl.cr/unarchive.cr/
    # apt_repository.cr) - the actual `mount`/`umount` command's exit
    # code used to be discarded entirely, so a genuinely failed mount
    # (wrong fstype, busy device, nonexistent src, ...) still reported
    # `changed: true, failed: false` as if it had succeeded.
    # ansible.posix.mount fails the task with the mount/umount command's
    # own stderr when it fails - verified against its actual source
    # (`module.fail_json(msg="Error mounting %s: %s" % (name, out +
    # err))`), not assumed. *created* is the mountpoint components this
    # call conjured (real tracks them as `dirs_created` and undoes them
    # when the mount fails).
    private def ensure_mounted(path : String, fstab_changed : Bool, check_mode : Bool) : {changed: Bool, error: String?, created: Array(String)}
      if currently_mounted?(path)
        # Ansible's state: mounted branch remounts a mount point whose fstab
        # line just changed (`if changed: remount()`, mount.py), so the
        # freshly written options reach the running mount: a role's very next
        # task reading the live options (this role's `findmnt /dev/shm`)
        # otherwise sees the old set (issue #2280). `changed` still tracks
        # the fstab edit, which already happened in run_present.
        return {changed: false, error: nil, created: [] of String} unless fstab_changed
        return {changed: true, error: nil, created: [] of String} if check_mode

        if failure = remount_after_fstab_change(path)
          return {changed: false, error: "Error mounting #{path}: #{failure}", created: [] of String}
        end
        return {changed: true, error: nil, created: [] of String}
      end
      return {changed: true, error: nil, created: [] of String} if check_mode

      # Real creates the missing mountpoint components one by one
      # ("Something like mkdir -p but with the possibility to undo",
      # mount.py's mounted branch) and rmdirs exactly the ones it made
      # when the mount then fails - deepest first.
      created = missing_path_components(path)
      if local_connection?
        Dir.mkdir_p(path)
      else
        remote_exec("mkdir -p #{shell_single_quote(path)}")
      end
      result = remote_exec(fresh_mount_cmd(path))
      if result[:exit_code] != 0
        return {changed: false, error: "Error mounting #{path}: #{result[:stdout]}#{result[:stderr]}", created: created}
      end

      {changed: true, error: nil, created: created}
    end

    # Real's mount() mounts BY THE FSTAB ENTRY IT JUST WROTE:
    # `mount [-T <fstab>] <name>` (mount.py's mount(), the -T only for a
    # non-default fstab - _set_fstab_args), with the entry supplying
    # src/fstype/opts. A broken entry therefore surfaces as mount(8)'s own
    # fstab error text ("parse error at line N -- ignored", "can't find in
    # /etc/fstab."), which is what real reports for the same task. The
    # explicit `mount -t <fstype> -o <opts> <src> <path>` form this used to
    # run bypassed fstab entirely and failed with different text ("unknown
    # filesystem type 'x'" for the same task, issue #3112 kpg rows).
    private def fresh_mount_cmd(path : String) : String
      String.build do |builder|
        builder << "mount"
        fstab = @params["fstab"]?
        builder << " -T " << shell_single_quote(fstab) if fstab && fstab != DEFAULT_FSTAB
        builder << " " << shell_single_quote(path)
      end
    end

    # The missing components of *path*, ascending (deepest LAST, so
    # `reverse_each` undoes the deepest first - mount.py's dirs_created).
    private def missing_path_components(path : String) : Array(String)
      components = [] of String
      current = path
      while !current.empty? && !component_exists?(current)
        components << current
        parent = File.dirname(current)
        break if parent == current
        current = parent
      end
      components.reverse!
    end

    private def component_exists?(path : String) : Bool
      if local_connection?
        File.exists?(path)
      else
        remote_exec("test -e #{shell_single_quote(path)}")[:exit_code] == 0
      end
    end

    # mount.py's `remount()` as `state: mounted` reaches it: no options on
    # the command line (only `state: remounted` passes those - a bare
    # `mount -o remount` re-reads the fstab entry just written), plus a
    # `-T fstab` when the task named another fstab. A failed remount falls
    # back to a plain umount + bare `mount <path>` pair, and only a failure
    # of that too fails the task, with the fallback's own output as the
    # message main() wraps in "Error mounting <path>: <msg>". nil on
    # success.
    private def remount_after_fstab_change(path : String) : String?
      cmd = String.build do |builder|
        builder << "mount -o remount"
        fstab = @params["fstab"]?
        builder << " -T " << shell_single_quote(fstab) if fstab && fstab != DEFAULT_FSTAB
        builder << " " << shell_single_quote(path)
      end

      remount = remote_exec(cmd)
      return nil if remount[:exit_code] == 0

      unmount = remote_exec("umount #{shell_single_quote(path)}")
      return unmount[:stdout] + unmount[:stderr] if unmount[:exit_code] != 0

      mount = remote_exec("mount #{shell_single_quote(path)}")
      return nil if mount[:exit_code] == 0

      mount[:stdout] + mount[:stderr]
    end

    private def ensure_unmounted(path : String, check_mode : Bool) : {Bool, String?}
      return {false, nil} unless currently_mounted?(path)
      return {true, nil} if check_mode

      result = remote_exec("umount #{shell_single_quote(path)}")
      return {false, "Error unmounting #{path}: #{result[:stdout]}#{result[:stderr]}"} if result[:exit_code] != 0

      {true, nil}
    end

    # `mount -o remount[,opts] [-T fstab] path` - always changed: true on
    # success (a remount is inherently "did something," matching
    # Ansible's own documented RV(ignore:changed=true) here), verified
    # command shape and failure message against Ansible.posix
    # mount.py's own remount() source - see the class doc above for what
    # isn't replicated (the opts-absent-and-failed umount+mount fallback).
    private def ensure_remounted(path : String, check_mode : Bool) : PluginResult
      return success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "") if check_mode

      opts = @params["opts"]?
      custom_opts = opts && opts != "defaults"
      fstab = @params["fstab"]?

      cmd = String.build do |cmd_builder|
        cmd_builder << "mount -o "
        cmd_builder << shell_single_quote(custom_opts ? "remount,#{opts}" : "remount")
        cmd_builder << " -T #{shell_single_quote(fstab.to_s)}" if fstab && fstab != DEFAULT_FSTAB
        cmd_builder << " " << shell_single_quote(path)
      end

      result = remote_exec(cmd)
      if result[:exit_code] != 0
        if custom_opts
          # Real remount()'s fail_json here is msg-only - no name echo.
          return PluginResult.new(
            changed: false, failed: true,
            msg: "Options were specified with remounted, but the remount command failed. " \
                 "Failing in order to prevent an unexpected mount result. Try replacing this " \
                 "command with a \"state: unmounted\" followed by a \"state: mounted\" using " \
                 "the full desired mount options instead."
          )
        end

        # `opts:` absent/`"defaults"`: Ansible.posix mount.py's own
        # `remount()` falls back to a full `umount` + `mount` cycle
        # (both driven by the existing fstab entry - a bare `mount
        # <path>` with no `-t`/`-o` consults fstab for the matching
        # line's fstype/opts) rather than failing outright, since a bare
        # `mount -o remount` can genuinely fail for a mount point that
        # isn't actually in fstab yet (exactly the case `remounted` is
        # commonly used for right after adding the fstab entry in the
        # same task/play). Previously this whole fallback wasn't
        # implemented at all - a failed opts-less remount always
        # reported `changed: true, failed: false` regardless, matching
        # neither Ansible's fallback NOR a real failure.
        return remount_via_umount_mount(path, fstab)
      end

      success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "")
    end

    # Real mount.py: remount()'s umount+mount fallback returns (rc, msg)
    # to main, whose remounted branch fails with
    # "Error remounting %s: %s" (name, out+err) - NOT "Error
    # unmounting"/"Error mounting" (those texts belong to the absent/
    # mounted states' own fail_json calls). msg-only, no name echo.
    private def remount_via_umount_mount(path : String, fstab : String?) : PluginResult
      umount_result = remote_exec("umount #{shell_single_quote(path)}")
      if umount_result[:exit_code] != 0
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Error remounting #{path}: #{umount_result[:stdout]}#{umount_result[:stderr]}"
        )
      end

      mount_cmd = String.build do |cmd_builder|
        cmd_builder << "mount"
        cmd_builder << " -T #{shell_single_quote(fstab.to_s)}" if fstab && fstab != DEFAULT_FSTAB
        cmd_builder << " " << shell_single_quote(path)
      end

      mount_result = remote_exec(mount_cmd)
      if mount_result[:exit_code] != 0
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Error remounting #{path}: #{mount_result[:stdout]}#{mount_result[:stderr]}"
        )
      end

      success_result(true, path, fstab || DEFAULT_FSTAB, "")
    end

    # Mounts without ever touching fstab - see the class doc above for
    # the full breakdown. `src`/`fstype` are guaranteed present by
    # #execute's own validation before this is ever called.
    private def ensure_ephemeral(path : String, check_mode : Bool) : PluginResult
      src = @params["src"]? || ""
      fstype = @params["fstype"]? || ""

      if currently_mounted?(path)
        return ensure_ephemeral_remount(path, src, fstype, check_mode)
      end

      return success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "", msg: "Would mount (check mode)") if check_mode

      if local_connection?
        Dir.mkdir_p(path)
      else
        remote_exec("mkdir -p #{shell_single_quote(path)}")
      end

      result = remote_exec("mount -t #{shell_single_quote(fstype)} -o #{shell_single_quote(desired_opts)} #{shell_single_quote(src)} #{shell_single_quote(path)}")
      if result[:exit_code] != 0
        return PluginResult.new(changed: false, failed: true, msg: "Error mounting #{path}: #{result[:stdout]}#{result[:stderr]}")
      end

      success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "")
    end

    # Ansible compares the mount table's actual current source
    # device against the requested src: before touching an already-
    # mounted ephemeral mount point - a match triggers a remount, a
    # mismatch fails clearly rather than risking an unwanted unmount or
    # override of a mount point this task doesn't actually own.
    private def ensure_ephemeral_remount(path : String, src : String, fstype : String, check_mode : Bool) : PluginResult
      unless current_mount_source(path) == src
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Ephemeral mount point is already mounted with a different source than the specified one. " \
               "Failing in order to prevent an unwanted unmount or override operation. Try replacing this " \
               "command with a \"state: unmounted\" followed by a \"state: ephemeral\", or use a different " \
               "destination path."
        )
      end

      return success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "") if check_mode

      result = remote_exec(ephemeral_remount_command(path, src, fstype))
      if result[:exit_code] != 0
        return PluginResult.new(changed: false, failed: true, msg: "Error mounting #{path}: #{result[:stdout]}#{result[:stderr]}")
      end

      success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "")
    end

    # `mount -o remount -t <fstype> [-o <opts>] <src> <path>` - a
    # distinctly different shape from state: remounted's own `mount -o
    # remount[,opts] [-T fstab] path`, verified against Ansible's
    # own `remount()` source: for `state: ephemeral` specifically, the
    # `-o remount` from the opts-aware branch (only taken for
    # `state: remounted`) is skipped in favor of a second, separate
    # `-o <opts>` coming from the same `_set_ephemeral_args` helper the
    # fresh-mount path above also uses, and `fstype`/`src` are appended
    # too (Ansible's own `remount()` needs both regardless of
    # `state:`, since `mount -o remount` alone can't re-derive them the
    # way an fstab-backed remount can).
    private def ephemeral_remount_command(path : String, src : String, fstype : String) : String
      opts = desired_opts
      String.build do |cmd|
        cmd << "mount -o remount -t " << shell_single_quote(fstype)
        cmd << " -o " << shell_single_quote(opts) if opts != "defaults"
        cmd << " " << shell_single_quote(src) << " " << shell_single_quote(path)
      end
    end

    # Reads /proc/mounts (no `findmnt` dependency, matching this
    # codebase's general preference for not requiring extra binaries)
    # for the source device currently mounted at *path*, or nil if
    # nothing is.
    private def current_mount_source(path : String) : String?
      content = local_connection? ? read_proc_mounts : remote_exec("cat /proc/mounts")[:stdout]

      content.each_line do |line|
        fields = line.split
        next unless fields.size >= 2 && fields[1] == path
        return fields[0]
      end

      nil
    end

    private def read_proc_mounts : String
      File.exists?("/proc/mounts") ? File.read("/proc/mounts") : ""
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MountPlugin.new(config)
plugin.run
