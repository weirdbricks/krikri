#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"

module Krikri
  # ansible.posix.mount: manages fstab entries and (optionally) the
  # live mount. Linux only (no vfstab/BSD variants).
  #
  # Parameters: path (required; `name` alias - wins over path when both
  # are given, as in AnsibleModule), state (required: present, absent,
  # absent_from_fstab, mounted, unmounted, remounted, ephemeral), src/
  # fstype (required for present/mounted/ephemeral), opts (default
  # "defaults"; boot: false appends noauto), dump/passno (default "0"),
  # boot (default true), fstab (default /etc/fstab), backup (default
  # false), opts_no_log (accepted; mount.py only adds opts to no_log
  # values, an engine-level concern).
  #
  # fstab editing matches mount.py: lines are matched by (escaped) name
  # - plus src for swap/none lines - and merged field-by-field in place,
  # preserving every other line byte-for-byte. Every mount/umount exit
  # code is propagated as a task failure with the command's output.
  #
  # state: remounted runs `mount -o remount[,opts] [-T fstab] path` and
  # always reports changed. With custom opts a failure fails outright;
  # without, mount.py falls back to umount + bare mount.
  #
  # state: ephemeral ignores fstab entirely (fstab/backup/dump/passno
  # accepted but inert), mounts with -t/-o/src on the command line, and
  # fails rather than overriding an already-mounted different source.
  #
  # Local connections use native File/Dir calls; remote ones shell out
  # over SSH. The mount/umount/mountpoint calls stay shelled-out either way.
  class MountPlugin < BasePlugin
    DEFAULT_FSTAB = "/etc/fstab"

    def execute : PluginResult
      with_validated_path_and_state do |path, state|
        run(path, state)
      end
    end

    # Argument validation mirrors AnsibleModule's order, verified
    # against real ansible-core 2.21.6 + ansible.posix 2.1.0 (#3403):
    # required arguments (path, then state) -> state choices ->
    # required_if (src/fstype) -> unsupported parameters. Engine-internal
    # keys (leading "_", incl. __krikri_remote_tty and
    # _ansible_check_mode) are exempt from the last step (#1771).
    # Yields the (tilde-expanded) path and state, or returns the
    # argument-failure result without yielding.
    private def with_validated_path_and_state(&) : PluginResult
      # `name:` is path's only alias in the 2.1.0 argument_spec (the old
      # `dest`/`destfile` aliases are gone), and when both are given the
      # alias wins - AnsibleModule's _validate_argument_types applies
      # alias values over the canonical name. The engine has already
      # coalesced name->path upstream when only name is present, so the
      # alias only needs reading here when path is also present.
      path = @params["path"]?
      path = @params["name"]? if @params["name"]?
      state = @params["state"]?
      missing = [] of String
      missing << "path" unless path
      missing << "state" unless state
      return argument_failure("missing required arguments: #{missing.join(", ")}") unless path && state

      if failure = argument_failure_for_state(state.as(String))
        return failure
      end

      yield expand_tilde(path.as(String)), state.as(String)
    end

    # The choices -> required_if -> unsupported steps, in AnsibleModule
    # order; nil when all pass.
    private def argument_failure_for_state(state : String) : PluginResult?
      unless %w[present absent absent_from_fstab mounted unmounted remounted ephemeral].includes?(state)
        return argument_failure("value of state must be one of: absent, absent_from_fstab, mounted, present, unmounted, remounted, ephemeral, got: #{state}")
      end

      if %w[present mounted ephemeral].includes?(state)
        required_missing = [] of String
        required_missing << "src" unless @params["src"]?
        required_missing << "fstype" unless @params["fstype"]?
        unless required_missing.empty?
          return argument_failure("state is #{state} but all of the following are missing: #{required_missing.join(", ")}")
        end
      end

      mount_supported = {"backup", "boot", "dump", "fstab", "fstype", "opts", "opts_no_log", "passno", "path", "src", "state", "name"}
      unsupported = @params.keys.reject { |k| mount_supported.includes?(k) || k.starts_with?("_") }
      unless unsupported.empty?
        return argument_failure("Unsupported parameters for (ansible.posix.mount) module: #{unsupported.sort.join(", ")}. " \
                                "Supported parameters include: backup, boot, dump, fstab, fstype, opts, opts_no_log, " \
                                "passno, path, src, state (name).")
      end
      nil
    end

    private def argument_failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def run(path : String, state : String) : PluginResult
      fstab = @params["fstab"]? || DEFAULT_FSTAB
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Real mount.py creates a missing fstab file before any state
      # handling (except ephemeral), even in check mode. A bare relative
      # filename makes os.makedirs('') raise an uncaught FileNotFoundError,
      # rendered as a module crash (see ensure_fstab_file).
      unless state == "ephemeral"
        if failure = ensure_fstab_file(fstab)
          # A module crash never reaches exit_json/fail_json, so it drops
          # module.warn's list; open failures are fail_json calls and keep it.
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

    # Real mount.py opens the fstab with bare open() calls and no
    # try/except, so an unopenable fstab crashes the module with an
    # uncaught OSError ("[Errno 13] Permission denied: '/etc/fstab'").
    # Crystal's File::Error text differs, so the reason travels out to
    # run() as this exception and is rebuilt into the crash result there.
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

      # os.path.dirname(bare-name) == '' (Crystal's would say "."); Python's
      # os.path.exists('') is False, so the makedirs('') crash case below.
      dirname = fstab.includes?('/') ? File.dirname(fstab) : ""
      parent_exists = !dirname.empty? && remote_dir_exists?(dirname)
      unless parent_exists
        if dirname.empty?
          # os.makedirs('') raises FileNotFoundError, uncaught.
          detail = "[Errno 2] No such file or directory: ''"
          return PluginResult.module_crash(detail)
        end
        if local_connection?
          begin
            Dir.mkdir_p(dirname)
          rescue error : File::Error
            # mount.py's os.makedirs failure is likewise uncaught.
            return PluginResult.module_crash(errno_detail(error, dirname))
          end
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

    private def run_present(path : String, state : String, fstab : String, check_mode : Bool) : PluginResult
      # set_fstab_entry reads the file itself; only re-read here via the
      # lines it returns for the failure rollback.
      fstab_changed, backup_file, pre_lines = set_fstab_entry(path, fstab, check_mode)
      if state == "mounted"
        mount_result = ensure_mounted(path, fstab_changed, check_mode)
        # Bare fail_json(msg=...): no result echo, and changed defaults
        # false even though the fstab edit already happened.
        if error = mount_result[:error]
          # Undo like mount.py: restore the pre-edit fstab (through
          # write_fstab again, so backup: true leaves a second backup
          # holding the post-edit fstab - #3112) and rmdir the created
          # mountpoint components, deepest first. Both steps swallow
          # failures, as mount.py's try/except does.
          if fstab_changed && !check_mode
            begin
              backup_fstab(fstab) if true?(@params["backup"]?)
              write_fstab(fstab, pre_lines)
            rescue
            end
          end
          unless check_mode
            mount_result[:created].reverse_each do |dir|
              begin
                rmdir_created_dir(dir)
              rescue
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

      _, error = ensure_unmounted(path, false)
      # Bare fail_json shape: changed defaults false on every failure.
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
    # Best-effort rmdir of a component this task created; failures
    # surface as exceptions locally and as ignored exit codes remotely,
    # both swallowed by callers (mount.py's undo pass).
    private def rmdir_created_dir(path : String) : Nil
      if local_connection?
        Dir.delete(path)
      else
        remote_exec("rmdir #{shell_single_quote(path)}")
      end
      nil
    end

    private def rmdir_path(path : String) : String?
      if local_connection?
        begin
          Dir.delete(path)
          return nil
        rescue error : File::Error
          return errno_detail(error, path)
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

    # mount.py's exit_json echo: name, fstab, backup_file, boot
    # ("yes"/"no"), opts, dump, passno - plus src/fstype only when the
    # task passed them (mount.py copies params into args only when not
    # None). Values come from raw_fields, the same computation that
    # builds the fstab entry.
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
      # Key order is mount.py's exit_json: changed, then args (name,
      # opts, dump, passno, fstab, boot, backup_file), then the
      # user-specified src/fstype. ansible.posix 2.1.x also passes its
      # `warnings` list to exit_json, which ansible-core deprecates on
      # every success (#1027; 2.2.0 warns via AnsibleModule.warn instead,
      # #906) - modeled only for the resolved 2.1.x line (#1060).
      # fail_json (msg only) never carries it.
      result.key_order = ["changed", "name", "opts", "dump", "passno", "fstab", "boot", "backup_file", "src", "fstype"]
      add_exit_json_warnings_deprecation(result) if resolved_collection_version_before?(2, 2, 0)
      result
    end

    # Same helper as firewalld_info.cr: the structured deprecation entry
    # for the 2.1.x line's warnings-in-exit_json kwarg (see success_result).
    CORE_WARNINGS_DEPRECATION_TEXT = "Passing `warnings` to `exit_json` or `fail_json` is deprecated. " \
                                     "This feature will be removed from ansible-core version 2.23. " \
                                     "Use `AnsibleModule.warn` instead."

    private def add_exit_json_warnings_deprecation(result : PluginResult) : Nil
      # Key order msg, collection_name, version, deprecator matches
      # ansible-core's _return_formatted.
      result.extra["deprecations"] = JSON.parse([{
        "msg"             => "Passing `warnings` to `exit_json` or `fail_json` is deprecated.",
        "collection_name" => "ansible.builtin",
        "version"         => "2.23",
        "deprecator"      => {"resolved_name" => "ansible.builtin", "type" => nil},
      }].to_json)
      result.extra["_ansible_core_deprecations"] = JSON.parse([CORE_WARNINGS_DEPRECATION_TEXT].to_json)
    end

    # mount.py appends `noauto` for boot: false unconditionally (no
    # duplicate check), so opts: noauto + boot: false yields noauto,noauto
    # (#2645).
    private def desired_opts : String
      opts = @params["opts"]? || "defaults"
      return opts if true?(@params["boot"]?, default: true)

      (opts.split(",") << "noauto").join(",")
    end

    # mount.py warns (and ignores boot) when opts already contains
    # noauto and boot is true (#2504). Fires before the state dispatch,
    # so every exit_json/fail_json result carries it; the split is not
    # stripped, exactly like `'noauto' in args['opts'].split(',')`.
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

    # mount.py's _escape_fstab(): escape backslash, space, ampersand, in
    # that order so introduced backslashes aren't re-escaped (#2645).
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

    # Reads `fstab`, merges/updates (or appends) the line for `path`,
    # writes back only on a field-by-field change, and returns
    # {changed, backup_file, pre-edit lines} for the failure rollback.
    private def set_fstab_entry(path : String, fstab : String, check_mode : Bool) : {Bool, String, Array(String)}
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

      changed_flag, backup_file = persist_fstab(fstab, new_lines, changed, check_mode)
      {changed_flag, backup_file, lines}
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
        # chomp: false keeps trailing newlines so write_fstab's join
        # reproduces the file byte-for-byte.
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

    # Ansible's backup_local() naming: <fstab>.<owner-uid>.<timestamp>~.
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

    # {changed, error, created_dirs}: on failure the error is mount.py's
    # "Error mounting <path>: <out+err>" and created_dirs are the
    # mountpoint components this call made (mount.py's dirs_created,
    # undone on failure). A failed mount command fails the task - its
    # exit code is never discarded.
    private def ensure_mounted(path : String, fstab_changed : Bool, check_mode : Bool) : {changed: Bool, error: String?, created: Array(String)}
      if currently_mounted?(path)
        # mount.py remounts when the fstab line just changed, so the new
        # options reach the running mount (#2280), and marks changed.
        return {changed: false, error: nil, created: [] of String} unless fstab_changed
        return {changed: true, error: nil, created: [] of String} if check_mode

        if failure = remount_after_fstab_change(path)
          return {changed: false, error: "Error mounting #{path}: #{failure}", created: [] of String}
        end
        return {changed: true, error: nil, created: [] of String}
      end
      return {changed: true, error: nil, created: [] of String} if check_mode

      # mount.py creates the missing components one by one so a failed
      # mount can rmdir exactly the ones it made.
      created = missing_path_components(path)
      if error = make_mountpoint_dirs(path)
        return {changed: false, error: error, created: created}
      end
      result = remote_exec(fresh_mount_cmd(path))
      if result[:exit_code] != 0
        return {changed: false, error: "Error mounting #{path}: #{result[:stdout]}#{result[:stderr]}", created: created}
      end

      {changed: true, error: nil, created: created}
    end

    # mount.py's _set_fstab_args: " -T <fstab>" for a non-default fstab.
    private def fstab_t_arg(fstab : String?) : String
      fstab && fstab != DEFAULT_FSTAB ? " -T #{shell_single_quote(fstab)}" : ""
    end

    # Real mounts by the fstab entry it just wrote (`mount [-T <fstab>]
    # <path>`), so a broken entry surfaces as mount(8)'s fstab text (#3112).
    private def fresh_mount_cmd(path : String) : String
      "mount#{fstab_t_arg(@params["fstab"]?)} #{shell_single_quote(path)}"
    end

    # mkdir -p for the mount point, or mount.py's "Error making dir ..."
    # fail_json text (errno rebuilt locally, mkdir's stderr remotely).
    # Nil on success, including when another creator won the race.
    private def make_mountpoint_dirs(path : String) : String?
      if local_connection?
        begin
          Dir.mkdir_p(path)
          nil
        rescue error : File::Error
          return nil if File.directory?(path)

          # mount.py mkdirs component by component and reports that
          # component's str(OSError): DirectoryExists on the blocking
          # file component itself, ENOTDIR on the leaf ("/file/inner")
          # when it tries to mkdir beneath the file. Dir.mkdir_p reports
          # File::Error on the leaf instead, so rebuild from the blocking
          # component. The bytes path gives the b'...' repr either way.
          if blocking = blocking_file_component(path)
            if blocking == path
              "Error making dir #{path}: [Errno 17] File exists: b'#{path}'"
            else
              "Error making dir #{path}: [Errno 20] Not a directory: b'#{path}'"
            end
          else
            "Error making dir #{path}: #{errno_detail(error, path).sub(": '#{path}'", ": b'#{path}'")}"
          end
        end
      else
        result = remote_exec("mkdir -p #{shell_single_quote(path)}")
        result[:exit_code] == 0 ? nil : "Error making dir #{path}: #{result[:stdout]}#{result[:stderr]}"
      end
    end

    # The component of *path* that exists but is not a directory (the
    # file blocking mkdir -p), or nil when *path* descends wholly
    # through directories (failure cause is then something else, e.g.
    # permissions).
    private def blocking_file_component(path : String) : String?
      current = path
      while current.includes?('/')
        return current if File.exists?(current) && !File.directory?(current)

        current = File.dirname(current)
      end
      nil
    end

    # "[Errno N] <strerror>: '<path>'" rebuild from a local File::Error.
    private def errno_detail(error : File::Error, path : String) : String
      if errno = error.os_error
        "[Errno #{errno.value}] #{errno.message}: '#{path}'"
      else
        error.message.to_s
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

    # mount.py's remount() as state: mounted reaches it: bare
    # `mount -o remount [-T fstab] <path>` (no CLI options - the fstab
    # entry just written supplies them), falling back to umount + bare
    # mount. Only a fallback failure fails, with its own output (the
    # caller wraps it in "Error mounting <path>: ..."). Nil on success.
    private def remount_after_fstab_change(path : String) : String?
      fstab_arg = fstab_t_arg(@params["fstab"]?)
      remount = remote_exec("mount -o remount#{fstab_arg} #{shell_single_quote(path)}")
      return nil if remount[:exit_code] == 0

      unmount = remote_exec("umount #{shell_single_quote(path)}")
      return unmount[:stdout] + unmount[:stderr] if unmount[:exit_code] != 0

      mount = remote_exec("mount#{fstab_arg} #{shell_single_quote(path)}")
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

    # state: remounted always reports changed: true on success. With
    # custom opts a failed remount fails outright; without, it falls
    # back to umount + mount (see remount_via_umount_mount).
    private def ensure_remounted(path : String, check_mode : Bool) : PluginResult
      return success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "") if check_mode

      opts = @params["opts"]?
      custom_opts = opts && opts != "defaults"
      fstab = @params["fstab"]?

      cmd = "mount -o #{shell_single_quote(custom_opts ? "remount,#{opts}" : "remount")}#{fstab_t_arg(fstab)} #{shell_single_quote(path)}"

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

        # Without custom opts mount.py falls back to umount + mount
        # (a bare remount can fail for a point not yet in fstab).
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

      mount_result = remote_exec("mount#{fstab_t_arg(fstab)} #{shell_single_quote(path)}")
      if mount_result[:exit_code] != 0
        return PluginResult.new(
          changed: false, failed: true,
          msg: "Error remounting #{path}: #{mount_result[:stdout]}#{mount_result[:stderr]}"
        )
      end

      success_result(true, path, fstab || DEFAULT_FSTAB, "")
    end

    # Mounts without ever touching fstab; src/fstype are guaranteed by
    # #execute's validation. In check mode mount.py still runs the
    # already-mounted source comparison (and fails on mismatch) but
    # skips directory creation and mounting, reporting changed: true.
    private def ensure_ephemeral(path : String, check_mode : Bool) : PluginResult
      src = @params["src"]? || ""
      fstype = @params["fstype"]? || ""

      if currently_mounted?(path)
        return ensure_ephemeral_remount(path, src, fstype, check_mode)
      end

      return success_result(true, path, @params["fstab"]? || DEFAULT_FSTAB, "") if check_mode

      if error = make_mountpoint_dirs(path)
        return PluginResult.new(changed: false, failed: true, msg: error)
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

    # The source device in /proc/mounts mounted at *path*, or nil.
    # (mount.py compares via /proc/self/mountinfo + `mount -v`, which
    # resolves bind-mount sources; see the filed sub-issue.)
    private def current_mount_source(path : String) : String?
      content = local_connection? ? File.read("/proc/mounts") : remote_exec("cat /proc/mounts")[:stdout]

      content.each_line do |line|
        fields = line.split
        next unless fields.size >= 2 && fields[1] == path
        return fields[0]
      end

      nil
    rescue File::Error
      nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MountPlugin.new(config)
plugin.run
