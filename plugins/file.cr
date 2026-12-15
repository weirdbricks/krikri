#!/usr/bin/env crystal

require "json"
require "file_utils"
require "system/user"
require "system/group"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/stat_fields"
require "../src/krikri/plugin_helpers/file_attrs"

module Krikri
  # File plugin - manages files and file properties
  # Compatible with Ansible's ansible.builtin.file module
  #
  # Supported states:
  # - file: Ensure path exists and is a file
  # - directory: Create directory (like mkdir -p)
  # - link: Create symbolic link
  # - hard: Create hard link
  # - touch: Touch file (create if not exists, update timestamp)
  # - absent: Remove file/directory/link
  #
  # Supported parameters:
  # - path: Path to file/directory (required)
  # - state: Desired state (default: file)
  # - src: Source for links
  # - owner: File owner
  # - group: File group
  # - mode: Permissions (octal or symbolic)
  # - recurse: Recursively apply permissions (directories only)
  # - force: Force symlink creation
  # - follow: Follow symlinks
  # - modification_time: Set modification time (now, preserve, or timestamp)
  # - access_time: Set access time (now, preserve, or timestamp)
  # - modification_time_format: strptime format for modification_time
  #   (default %Y%m%d%H%M.%S)
  # - access_time_format: strptime format for access_time (default %Y%m%d%H%M.%S)
  # - seuser/serole/setype/selevel: SELinux context parts - silently
  #   accepted and no-op'd on non-SELinux hosts (Ansible's own
  #   graceful behavior), applied via chcon on SELinux-enabled hosts
  # - unsafe_writes: accepted (Ansible's file module takes it via
  #   the file-common args; it has no observable effect for this module,
  #   which never writes content atomically)
  # - check_mode: Dry-run mode
  #
  # Examples:
  #   file:
  #     path: /opt/myapp
  #     state: directory
  #     mode: '0755'
  #
  #   file:
  #     path: /etc/nginx/sites-enabled/default
  #     src: /etc/nginx/sites-available/default
  #     state: link
  #
  # Entirely native: existence/type checks (`Dir.exists?`/`File.exists?`/
  # `File.file?`), directory creation (`Dir.mkdir_p`), removal
  # (`File.delete?`/`FileUtils.rm_rf`), symlink/hardlink creation
  # (`File.symlink`/`File.link`/`File.readlink`), timestamps
  # (`File.utime`), and numeric-mode chown/chmod (`File.chown`/
  # `File.chmod`) replace what used to be 27 separate `remote_exec`
  # calls - `mkdir -p`/`test -f`/`test -e`/`readlink`/`rm -f`/`rm -rf`/
  # `ln -s`/`ln`/`touch` (all four variants)/`stat -c '%U'`/`'%G'`/`'%a'`/
  # `chown`/`chgrp`/`chmod`. Current owner/group/mode are read via a raw
  # `LibC.lstat` (matching what `stat -c` without `-L` does: it does NOT
  # follow symlinks, unlike `test -e`/`test -f`/`File.exists?` which do -
  # this file replicates that same split rather than "fixing" it, since
  # the goal is a mechanical shell->native conversion, not a behavior
  # change).
  #
  # One genuine, narrow gap remains: *symbolic* mode strings (`u+x`,
  # `go-w`, etc.) still shell to the real `chmod` binary to apply, since
  # correctly reimplementing chmod(1)'s symbolic-mode grammar (scopes,
  # `+`/`-`/`=`, `X`, comma-clauses) natively is real, separate scope -
  # numeric mode (the overwhelming majority of real playbooks) is fully
  # native. This matches the *existing* (pre-conversion) limitation
  # documented in `normalize_mode` below, not a new one introduced here.
  class FilePlugin < BasePlugin
    # The shared file-common attribute helpers: this plugin and every other
    # one applying owner:/group:/mode: read their failure wording from there,
    # so the chown/chgrp asymmetry basic.py has (and the walked entry a
    # refused syscall names) lives in exactly one place.
    alias FileAttrs = PluginHelpers::FileAttrs
    # ansible-core 2.19.11's registered file result key order -
    # live-verified via `{{ r | to_json }}` on registered file: tasks
    # (the -v dump sorts alphabetically, so the order is only observable
    # programmatically). The module's ensure_* helpers build their dict
    # as path|dest, changed (, diff - present only under --diff, popped
    # otherwise: `if not module._diff: result.pop('diff', None)`), then
    # AnsibleModule.add_path_info merges uid/gid/owner/group/mode/state/
    # secontext/size (secontext on SELinux hosts only) and _return_formatted
    # appends failed: false. Verified across
    # state=directory/touch/absent (changed and unchanged), state=link/
    # hard (created and already-correct), check mode on existing and
    # absent paths, and state=file with a mode change under --diff.
    # `path` and `dest` are both listed because the lead key differs per
    # state (touch/link/hard report under dest, the rest under path) -
    # exactly one of the two is ever present, and Ansible never emits both.
    # `src` trails dest on the link/hard results (real: dest, src,
    # changed, ... - live-verified); no success result carries path and
    # src together.
    private SUCCESS_KEY_ORDER = %w[path dest src changed diff uid gid owner group mode state secontext size failed]

    # state=absent's variant: ensure_absent builds its dict with a
    # module-level `state: absent` echo BEFORE add_path_info runs, and a
    # Python dict assignment to an existing key keeps its insertion
    # position - so add_path_info's overwritten `state` stays right
    # after changed, ahead of uid (live-verified: a state=absent --check
    # on an existing directory reports path, changed, state, uid, gid,
    # owner, group, mode, size, failed - state BEFORE uid, unlike every
    # other state where add_path_info appends it after mode).
    private ABSENT_KEY_ORDER = %w[path dest changed diff state uid gid owner group mode secontext size failed]

    # ansible.builtin.file's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.file). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[follow force recurse unsafe_writes]
    end

    # A chown/chgrp syscall that failed for a reason no argument validation
    # catches (EPERM on an unprivileged user, EACCES, ...). Ansible's file
    # module fails with the bare "chown failed" msg and hands the OSError
    # to fail_json(exception=...) - the errno text rides a display-only
    # key, so krikri carries the original File::Error along for
    # dispatch_state_rescued to compose that shape (issue #603). The
    # attribute is carried too: chgrp's wording and its missing errno
    # detail come from the same shared helper every other plugin uses
    # (issue #2343).
    class AttributeSyscallError < Exception
      getter attr : FileAttrs::Attr
      getter original : File::Error
      # The path the refused syscall was issued on: file.py's
      # recursive_set_attributes swaps each walked entry's path into
      # file_args, so a `recurse: true` failure names THAT entry (and real's
      # fail_json(path=...) stats it) rather than the task's own path - a
      # walk that dies on a symlink's target reports the target (issue
      # #2343, elan.monitoring_promtail's /var/log walk reaching /dev/null).
      getter path : String
      # Whether that path is the follow-resolved top-level dest
      # (load_file_common_arguments' realpath) or a walked entry lchown'd
      # as itself.
      getter? follow : Bool

      def initialize(@attr : FileAttrs::Attr, @path : String, @follow : Bool, @original : File::Error)
        super(original.message || "file syscall failed")
      end
    end

    # An OSError from os.chmod that basic.py's set_mode_if_different does
    # NOT swallow (everything but a SYMLINK's EACCES/EPERM/EROFS and any
    # path's ENOENT/ELOOP): it re-raises, so the module dies with an
    # UNCAUGHT exception and the controller reports the generic
    # "Task failed: Module failed: <errno text>" brief - no module result
    # at all, hence no path/stat block, unlike the chown failure above
    # (issue #2237).
    class AttributeSyscallCrash < Exception
      getter detail : String

      def initialize(@detail : String)
        super(@detail)
      end
    end

    # A chcon failure while applying seuser:/serole:/setype:/selevel:.
    # Ansible's set_context_if_different fails with the full
    # 'invalid selinux context: <err>' shape (msg plus path,
    # cur_context/new_context/input_was and the stat block), which
    # BasePlugin#selinux_context_failure builds - but the failure is
    # detected deep inside apply_single_file_attributes's callers, so the
    # shaped result rides the exception up to dispatch_state_rescued's
    # and create_directory's own rescues (issue #913; the previous
    # 'set selinux context failed' wording is basic.py's NON-raising
    # branch, which real only reaches when lsetfilecon returns nonzero
    # without raising - the chcon failure krikri sees is the raising
    # case, the same one every other secontext-consuming plugin renders).
    class SelinuxContextError < Exception
      getter result : PluginResult

      def initialize(@result : PluginResult)
        super(result.msg)
      end
    end

    # file.py's get_timestamp_for_time fail_json: a modification_time:/
    # access_time: value its format cannot parse. It carries no path (and so
    # no stat block) and fires before the state handler touches anything -
    # check mode and an absent path included.
    class TimestampError < Exception
    end

    property? check_mode : Bool
    property? diff_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
      @diff_mode = true?(@params["_ansible_diff"]?)
    end

    def execute : PluginResult
      # Get path (required). Ansible's file module accepts `path`,
      # `dest`, and `name` interchangeably; dest is what many roles write
      # (dev-sec os_hardening's rhosts/netrc cleanup uses `dest:`).
      path = @params["path"]? || @params["dest"]? || @params["name"]?
      unless path
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: path"
        )
      end
      validate_bool_params!
      path = expand_tilde(path)

      # additional_parameter_handling's directory rewrite: for every state
      # but link/absent a path that IS a directory names the file inside it
      # - the action plugin's _original_basename, else src:'s basename.
      if member = directory_member_path(path)
        path = member
      end

      # file.py's additional_parameter_handling lstats the path before it
      # looks at state:, and get_state() only catches ENOENT/EACCES - see
      # stat_crash_result. Real ansible therefore never reaches any state
      # handler's own fail_json for such a path (issue #2398).
      if crash = stat_crash_result(path)
        return crash
      end

      recurse = true?(@params["recurse"]?)
      state = resolve_state(path, recurse)

      # Validate state
      valid_states = ["file", "directory", "link", "hard", "touch", "absent"]
      unless valid_states.includes?(state)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Invalid state: #{state}. Must be one of: #{valid_states.join(", ")}"
        )
      end

      # Ansible checks this UNCONDITIONALLY after state resolution,
      # whether state: was explicit or defaulted - `recurse: yes` against
      # anything that isn't (or wouldn't become) a directory is a hard
      # failure, not silently ignored (live-verified against ansible-core
      # 2.19.4: an existing FILE with `recurse: yes` and no state: fails
      # "recurse option requires state to be 'directory'", even though
      # the same task against an existing DIRECTORY, or a genuinely
      # absent path, succeeds).
      if recurse && state != "directory"
        result = PluginResult.new(
          changed: false,
          failed: true,
          msg: "recurse option requires state to be 'directory'",
          path: path
        )
        # fail_json(path=...) runs add_path_info: an existing path's uid/gid/
        # owner/group/mode/state/size ride along (live-verified vs 2.19.11)
        add_path_info(result, path)
        return result
      end

      # additional_parameter_handling's src gate, after the state default
      # has been applied: src: only ever belongs to a link. fail_json
      # carries path=, so an existing path's stat block rides along - the
      # same merge the recurse gate above does.
      if @params["src"]? && !state.in?("link", "hard")
        result = PluginResult.new(
          changed: false,
          failed: true,
          msg: "src option requires state to be 'link' or 'hard'",
          path: path
        )
        add_path_info(result, path)
        return result
      end

      # A path that is PRESENT but resolves to '' must fail like
      # Ansible, not silently "succeed" (round900912 rolehippie.storage:
      # storage_path defaults to '', so its "Create required path" task
      # has to fail the play - this engine used to create a directory at
      # '' instead and carry on). The message is state-specific
      # (live-verified against ansible-core 2.19.4): state=directory
      # aborts out of ensure_directory's os.makedirs with the OSError str
      # - "There was an issue creating  as requested: ..." (double space:
      # the empty path interpolates to nothing; errno text via the same
      # b'' bytes-repr convention as oserror_repr); state=file fails
      # ensure_file's "file () is absent, cannot continue" with the
      # result echoing state "absent"; state=touch fails "Error, could
      # not touch target.". state=absent with an empty path is a genuine
      # no-op ok in Ansible (changed: false), and state=link/hard
      # fail later inside their own symlink/link syscall handling, so
      # those three fall through untouched here. Checked AFTER state
      # resolution for exactly that reason - a pre-state check would
      # break the absent no-op that Ansible still performs.
      if empty_path_failure = empty_path_result(path, state)
        # Ansible warns about the unknown owner:/group: (its
        # check_owner_exists runs before ensure_* ever fails) - ride the
        # same warnings on this failure as on any other check-mode result.
        attach_unknown_owner_group_warnings(empty_path_failure)
        return empty_path_failure
      end

      decorate_exit_result(dispatch_state_rescued(state, path), path)
    end

    # The decoration AnsibleModule's exit path applies to whatever the
    # state handler returned: the add_path_info stat merge and the warnings
    # collected along the way.
    private def decorate_exit_result(result : PluginResult, path : String) : PluginResult
      # NO resolved-state echo here: file.py never writes one itself. Every
      # "state" in a real result comes from add_path_info below (which keys
      # on the path still existing at module-exit time, so a dangling
      # symlink gets none - its target is what os.path.exists stats), or
      # from the handler's own dict (ensure_absent's state: absent). An
      # echo would invent "state": "link" on a link whose target is gone
      # and "state": "directory"/"hard" on check-mode paths that were never
      # created.
      #
      # Ansible's AnsibleModule.add_path_info
      # merges the file-common stat fields (uid/gid/owner/group/mode/
      # state/size) into EVERY result whose path still exists at module
      # exit time - so a state=absent --check on an existing file reports
      # the file's PRE-removal stats with state "file", while the same task
      # in a real run reports only the handler's own state "absent" (the
      # path is gone by exit time). No checksum
      # here ever - Ansible's file module result has no checksum
      # field for any state, file or otherwise.
      #
      # Gated for FAILURES: Ansible's add_path_info keys on the RESULT
      # carrying a path/dest key (basic.py: `if 'path' in kwargs or
      # 'dest' in kwargs`), and a fail_json(msg=...) without a path=
      # kwarg - e.g. the touch timestamp parse error - merges nothing
      # even when the task's own path exists (live-verified vs
      # 2.19.11: {"changed": false, "msg": ...} exactly). Success
      # results always carry path/dest in real, so they keep the
      # unconditional merge.
      add_path_info(result, stat_path_for(result, path)) unless path_less_failure?(result)
      attach_file_warnings(result)
      # Ansible's check_owner_exists/check_group_exists warn before the
      # state handlers run, so their warnings ride EVERY check-mode result
      # (failures included), whatever the state handler returned.
      attach_unknown_owner_group_warnings(result)
      remove_created_touch_target(result)
      result
    end

    # Warnings accumulated during state resolution (2.21's
    # EACCES-as-absent warning) - attached to whatever result execute
    # returns; the controller dedups identical warning texts.
    private def attach_file_warnings(result : PluginResult) : Nil
      return unless (warnings = @file_warnings) && !warnings.empty?
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      result.extra["warnings"] = JSON::Any.new(existing + warnings.map { |warning| JSON::Any.new(warning) })
    end

    # A result may name a different path than the task's - the first created
    # ancestor (see create_directory) or the target of a follow:ed symlink
    # (see handle_file) - and the stat follows it.
    private def stat_path_for(result : PluginResult, path : String) : String
      result.extra["path"]?.try(&.as_s?) || path
    end

    # A failed result that carries neither path nor dest (see the note in
    # execute): real merges no stat fields into it.
    private def path_less_failure?(result : PluginResult) : Bool
      result.failed? && !result.extra.has_key?("path") && !result.extra.has_key?("dest")
    end

    # A path that is PRESENT but resolves to '' must fail like
    # Ansible, not silently "succeed" (round900912 rolehippie.storage:
    # storage_path defaults to '', so its "Create required path" task
    # has to fail the play - this engine used to create a directory at
    # '' instead and carry on). The message is state-specific
    # (live-verified against ansible-core 2.19.4): state=directory
    # aborts out of ensure_directory's os.makedirs with the OSError str
    # - "There was an issue creating  as requested: ..." (double space:
    # the empty path interpolates to nothing; errno text via the same
    # b'' bytes-repr convention as oserror_repr); state=file fails
    # ensure_file's "file () is absent, cannot continue" with the
    # result echoing state "absent"; state=touch fails "Error, could
    # not touch target.". state=absent with an empty path is a genuine
    # no-op ok in Ansible (changed: false), and state=link/hard
    # fail later inside their own symlink/link syscall handling, so
    # those three fall through untouched here (return nil). In CHECK
    # mode only state=file still fails this way: ensure_directory and
    # execute_touch both answer an absent path with changed:true before
    # any syscall.
    private def empty_path_result(path : String, state : String) : PluginResult?
      return nil unless path.empty?

      case state
      when "directory"
        # Ansible's ensure_directory returns its `changed: True` verdict
        # for an ABSENT path before it splits the path and mkdirs each
        # component, so --check never reaches the empty-path os.mkdir
        # abort (milad.ansible_role_create_dot_env_file leaves
        # dot_env_directory "" and runs its file: task in check mode:
        # real ansible reports changed, krikri used to fail the play).
        if @check_mode
          return PluginResult.new(
            changed: true,
            failed: false,
            msg: "",
            path: "",
            diff: directory_transition_diff("", "absent"),
            key_order: SUCCESS_KEY_ORDER
          )
        end
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "There was an issue creating  as requested: #{oserror_text(2, "")}",
          path: ""
        )
      when "file"
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "file () is absent, cannot continue",
          path: "",
          state: "absent"
        )
      when "touch"
        # Same plain failure wording as any other touch open() failure
        # (see handle_touch); the empty path can never exist, so
        # add_path_info merges nothing. In check mode real ansible never
        # opens the path at all: execute_touch returns changed:true for
        # an absent path before its open(), so let handle_touch's own
        # check-mode-shape branch answer ({dest: "", changed: true}).
        return nil if @check_mode
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Error, could not touch target.",
          path: ""
        )
      end
    end

    # Ansible does NOT default to "file" unconditionally
    # (additional_parameter_handling in its file module): with no state:
    # given, the default is the path's CURRENT type (file/directory/
    # link) when it exists at all, or - only when the path is genuinely
    # absent (lstat misses, so a dangling symlink still isn't "absent")
    # - "directory" if recurse: yes else "file". Found on dev-sec.
    # nginx-hardening: `file: {path: /etc/nginx, mode: o-rw, recurse:
    # yes}` against a host without nginx installed must create
    # /etc/nginx, not fail.
    private def resolve_state(path : String, recurse : Bool) : String
      explicit_state = @params["state"]?

      # 2.21's get_state() switched from os.path.lexists to a raw
      # os.lstat and treats EACCES as absent-with-warning (2.19 kept it
      # a silent absent). krikri's exists? probe already reports false
      # behind an unreadable ancestor, so only the warning is new here.
      #
      # Ansible's additional_parameter_handling calls get_state()
      # BEFORE it looks at state:, so an explicit state: earns the same
      # warning (live-verified vs 2.21.6: state=absent under a mode-0000
      # ancestor warns and stays ok/changed=false). Only an implicit
      # state becomes "absent" from the EACCES - an explicit one keeps
      # its requested value, exactly like real.
      if lstat_errno(path) == Errno::EACCES
        (@file_warnings ||= [] of String) << "Insufficient permissions to access #{path}. Treating as absent"
        return "absent" if explicit_state.nil? || explicit_state.empty?
      end

      return explicit_state unless explicit_state.nil? || explicit_state.empty?

      # get_state()'s own order - link, directory, then nlink > 1 as "hard"
      # (a hard link's attributes are applied by ensure_hardlink, which needs
      # no src: for an already-linked dest), and "file" for everything else.
      resolved = path_state(path)
      return resolved unless resolved == "absent"
      recurse ? "directory" : "file"
    end

    # additional_parameter_handling's directory rewrite (see execute): the
    # file inside *path* this task means, or nil when path isn't a directory
    # or the state is one that manages the directory itself.
    private def directory_member_path(path : String) : String?
      state = @params["state"]?
      return nil if state == "link" || state == "absent"
      return nil unless directory_entry?(path)

      basename = @params["_original_basename"]?
      if basename.nil? || basename.empty?
        basename = @params["src"]?.try { |src| posix_basename(expand_tilde(src)) }
      end
      return nil if basename.nil? || basename.empty?
      File.join(path, basename)
    end

    # Python's os.path.basename, which file.py's directory rewrite keys on:
    # it simply takes the last '/'-separated component, so a src: with a
    # trailing slash (".../adir/") answers "" and the rewrite is skipped -
    # while Crystal's File.basename strips that slash and would hand the
    # rewrite a basename real never sees (a `path: <dir> src: <dir>/`
    # state=hard then stopped being real's inode-equal no-op).
    private def posix_basename(path : String) : String
      return "" if path.empty?
      path.split('/', remove_empty: false).last
    end

    # Raw lstat errno, or nil when the lstat succeeds. Crystal's
    # exists?/symlink? probes swallow every errno into `false`, which is
    # the right outcome everywhere except this EACCES-as-absent warning.
    private def lstat_errno(path : String) : Errno?
      stat = LibC::Stat.new
      return nil if LibC.lstat(path, pointerof(stat)) == 0
      errno = Errno.value
      errno == Errno::ENOENT ? nil : errno
    end

    # file.py's get_state() wraps only its os.lstat call and catches
    # FileNotFoundError and PermissionError; every OTHER errno escapes as
    # an uncaught exception, which AnsibleModule's top-level handler turns
    # into a task-level module crash whose brief is str(OSError) - no
    # module result, so none of the state handlers' own fail_json wording
    # (or its path/stat block) can ever be reached. The errno a role
    # actually hits is ENOTDIR: a parent component is a regular file, like
    # Primexz.sp_utm_node_exporter's /root/node_exporter, which its own
    # `tar --strip-components=1` had left holding the binary rather than
    # the directory the role expects (issue #2398). ENOENT is absent and
    # EACCES is the warn-as-absent pair resolve_state already answers.
    #
    # It crashes before state: is even looked at (additional_parameter_
    # handling calls get_state unconditionally), so check it in execute
    # rather than inside one state handler.
    private def stat_crash_result(path : String) : PluginResult?
      errno = lstat_errno(path)
      return nil if errno.nil? || errno == Errno::EACCES
      PluginResult.module_crash(oserror_text(errno.value, path), include_detail: false)
    end

    private def dispatch_state(state : String, path : String) : PluginResult
      case state
      when "directory" then handle_directory(path)
      when "file"      then handle_file(path)
      when "link"      then handle_link(path)
      when "hard"      then handle_hard_link(path)
      when "touch"     then handle_touch(path)
      when "absent"    then handle_absent(path)
      else
        PluginResult.new(changed: false, failed: true, msg: "Unhandled state: #{state}")
      end
    end

    # dispatch_state with the failure-mode rescues: the InvalidModeError
    # branch is Ansible's own mode-validation wording; the generic
    # branch exists because helper raises like resolve_uid's "chown
    # failed: failed to look up user <name>" are meant to surface as the
    # task's own msg (Ansible's basic.py set_owner_if_different
    # fails with exactly that string) - left unrescued they fell through
    # to plugin_manager.cr's generic top-level handler, which prepends
    # its own "Plugin execution failed: " wrapper Ansible never produces
    # (found via the podman-diff file_edge_cases F2 case). Every
    # deliberate raise inside this plugin's call chain is already a
    # user-facing failure message, so surface it verbatim - the
    # AttributeSyscallError branch is the one exception, because Ansible
    # splits a failed chown syscall into a bare msg plus an OSError
    # `exception` key rather than one combined string; a re-raised chmod
    # OSError (AttributeSyscallCrash) is the other, since the module never
    # returns a result for it at all.
    private def dispatch_state_rescued(state : String, path : String) : PluginResult
      dispatch_state(state, path)
    rescue InvalidModeError
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "mode must be in octal or symbolic form"
      )
    rescue ex : AttributeSyscallError
      # Ansible follows the top-level dest before chown and names that
      # resolved target, while a `recurse: true` walk hands the setters
      # each entry's own path - so the failure's path (and the stat block
      # add_path_info merges onto it) is the failing entry itself, never
      # the task's path (issue #603 for the resolved dest, issue #2343 for
      # the walked entry). The bare msg plus, for a chown, the errno text
      # in the display-only `exception` key is exactly the shape real
      # emits.
      failing_path = ex.follow? ? follow_resolved_path(ex.path) : ex.path
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: FileAttrs.syscall_msg(ex.attr),
        path: failing_path
      )
      if exception = FileAttrs.syscall_exception(ex.attr, failing_path, ex.original)
        result.extra["exception"] = JSON::Any.new(exception)
      end
      result
    rescue ex : AttributeSyscallCrash
      attribute_crash_result(ex.detail)
    rescue ex : SelinuxContextError
      ex.result
    rescue ex : TimestampError
      # fail_json(msg=...) with no path: the result is {changed, msg} only,
      # even when the task's path exists (add_path_info keys on the
      # path/dest kwarg).
      PluginResult.new(changed: false, failed: true, msg: ex.message || "")
    rescue ex
      # The remaining raises are the owner:/group: LOOKUP failures
      # ("chown failed: failed to look up user <name>"), which name the
      # follow-resolved path exactly like the syscall failures above -
      # basic.py's fail_json(path=...) carries the resolved target when
      # the dest is a symlink and follow: is true.
      PluginResult.new(
        changed: false,
        failed: true,
        msg: ex.message || "Unknown error",
        path: follow_resolved_path(path)
      )
    end

    # The path Ansible's load_file_common_arguments resolves to: only when
    # follow: true (the default) AND the dest itself is a symlink does it
    # resolve to the link's target (a broken link keeps the dest itself,
    # like Ansible failing on the link). A regular dest under a symlinked
    # parent directory keeps its own path, matching Ansible's file module.
    # A failure result names this path, and so does a directory's diff.
    private def follow_resolved_path(path : String) : String
      return path unless follow_symlinks? && File.symlink?(path)
      File.realpath(path)
    rescue File::Error
      path
    end

    # The same realpath, but nil when there is nothing to resolve to - a
    # broken symlink, whose target Crystal's realpath refuses to name.
    # Python's os.path.realpath is lenient there and returns the target
    # path anyway, which is what a followed dangling link resolves to.
    private def resolved_link_target(path : String) : String?
      File.realpath(path)
    rescue File::Error
      dangling_link_target(path)
    end

    # Where a broken symlink points: the readlink chain applied to the
    # link's own directory, with whatever parent directory does exist
    # canonicalized. Bounded like the kernel's own symlink limit, so a
    # cycle answers nil rather than spinning, and only a genuinely missing
    # target qualifies - a realpath failure from an unreadable ancestor
    # must not turn into a path this engine then creates.
    private def dangling_link_target(path : String) : String?
      current = path
      hops = 0
      while File.symlink?(current)
        hops += 1
        return nil if hops > 40
        target = File.readlink(current)
        current = target.starts_with?('/') ? target : File.join(File.dirname(current), target)
      end
      return nil if hops == 0
      return nil unless missing_path?(current)
      parent = File.dirname(current)
      File.join(Dir.exists?(parent) ? File.realpath(parent) : parent, File.basename(current))
    rescue File::Error
      nil
    end

    # An lstat that misses (ENOENT) - not a path hidden behind an
    # unreadable or non-directory ancestor.
    private def missing_path?(path : String) : Bool
      stat = uninitialized LibC::Stat
      LibC.lstat(path, pointerof(stat)) != 0 && Errno.value == Errno::ENOENT
    end

    # Handle state=directory
    private def handle_directory(path : String) : PluginResult
      validate_timestamps!

      # ensure_directory resolves a FOLLOWED symlink before it decides
      # anything: real reassigns both `path` and prev_state to the link's
      # target, and a broken link resolves to its (missing) target rather
      # than to itself, which is why this engine then CREATES that target.
      # Doing it up front is what makes a link to an EXISTING directory
      # report (and diff) the target's path, mode and state "directory" -
      # resolving only after the update branch left the link's own 0777
      # lstat in the result while the setters had already chmod'ed through
      # it (issue #2554).
      prev_state = path_state(path)
      if follow_symlinks? && prev_state == "link"
        if target = resolved_link_target(path)
          path = target
          prev_state = path_state(path)
        end
      end

      # Check if directory exists. A symlink to a directory counts only
      # when it is FOLLOWED: the resolution above has already replaced a
      # followed link with its target, while follow: false leaves the link
      # itself, which the prev_state check below then rejects.
      exists = Dir.exists?(path) && (follow_symlinks? || !File.symlink?(path))

      return update_existing_directory(path) if exists

      # ensure_directory's `elif prev_state != 'directory'` branch: a path
      # that already exists as something else fails BEFORE any mkdir, and
      # in check mode too (only an ABSENT path earns the check-mode
      # changed: true). Found in round 29942368 - Primexz's node exporter
      # role's warm run had the binary where its home directory belonged,
      # and the uncovered os.mkdir EEXIST leaked Crystal's own "Unable to
      # create directory" text instead of real's message (issue #2398).
      # fail_json(path=...) makes add_path_info merge the existing path's
      # stat block, which execute's central merge does.
      unless prev_state == "absent"
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "#{path} already exists as a #{prev_state}",
          path: path
        )
      end

      if @check_mode
        return PluginResult.new(
          changed: true,
          failed: false,
          msg: "",
          # ensure_directory's check-mode return is its own literal dict -
          # {'path': path, 'changed': True, 'diff': diff} - so the path
          # echoes even though nothing exists yet (and add_path_info
          # therefore merges no stat fields, leaving no "state" key).
          path: path,
          # The check-mode return happens right after that seeding, so only
          # the state transition diffs - no mode:/owner: entry even when
          # they were requested (issue #1482).
          diff: directory_transition_diff(path, prev_state),
          key_order: SUCCESS_KEY_ORDER
        )
      end

      create_directory(path, prev_state)
    end

    # ensure_directory's `prev_state == 'directory'` branch: update the
    # directory's own attributes, and its whole tree when recurse: is set.
    private def update_existing_directory(path : String) : PluginResult
      # Directory exists, just update attributes if needed
      changed = update_attributes_if_needed(path, is_directory: true)

      # `recurse: true` real bug found benchmarking bitintheskud.
      # ansible-role-ecs-agent's own "Create ecs directory (volume)"
      # (owner/group/mode: 0755 on /etc/ecs, recurse: yes) - a LATER
      # task in the same role writes /etc/ecs/ecs.env with its own
      # (different) mode, so on the very next run the directory
      # itself already matched (top-level `changed` above stayed
      # false) but the file inside did not. `changed` here only ever
      # checked the TOP-level path, never anything nested, so the
      # recursive apply just below (gated on `changed`) never even
      # ran - `recurse: true` was effectively a no-op unless the
      # directory's OWN attributes also happened to be stale, and the
      # stale file inside was silently left wrong forever while still
      # reporting `ok`/"Directory attributes updated" every run.
      # Ansible's own file module walks the whole tree to decide
      # `changed`, not just the top entry.
      if !changed && true?(@params["recurse"]?)
        changed = recursive_attributes_need_update?(path)
      end

      # ...and then runs update_timestamp_for_file unconditionally, so a
      # converged directory with modification_time:/access_time: is changed
      # even when no attribute moved.
      changed = update_times(path) || changed

      # file.py's ensure_directory seeds initial_diff() before applying
      # anything and lets each set_*_if_different setter add its own
      # before/after pair as it runs, so the diff is built while the
      # attributes are still stale. A follow:-resolved dest symlink is
      # what real diffs (its `path` is reassigned to the target).
      diff_data = changed ? get_attribute_diff(follow_resolved_path(path)) : nil

      if @check_mode
        result = PluginResult.new(
          changed: changed,
          failed: false,
          diff: diff_data,
          path: path,
          key_order: SUCCESS_KEY_ORDER
        )
        add_path_info(result, path)
        return result
      end

      if changed
        apply_file_attributes(path, recursive: true?(@params["recurse"]?))
      end

      # Ansible's file module result carries NO msg at all on an
      # unchanged directory - just the stat fields (round900902
      # juju4.adduser: this engine reported "Directory attributes
      # updated" alongside changed: false on every converged re-run,
      # where Ansible's result has no msg key). msg: ""
      # serializes as no msg key - PluginResult omits empty msgs
      # unless include_empty_msg.
      PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        diff: diff_data,
        path: path,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # file.py's initial_diff(): both sides seeded with the path, plus the
    # state pair ONLY when the requested state differs from prev_state. A
    # directory that would be created diffs absent -> directory; nothing
    # else, because ensure_directory's check-mode return comes first.
    private def directory_transition_diff(path : String, prev_state : String) : JSON::Any?
      return nil unless @diff_mode
      skeleton = attribute_diff_skeleton(path)
      before = skeleton[:before]
      after = skeleton[:after]
      before["state"] = JSON::Any.new(prev_state)
      after["state"] = JSON::Any.new("directory")
      generate_attribute_diff(before, after)
    end

    private def create_directory(path : String, prev_state : String) : PluginResult
      # Create directory (like mkdir -p), applying owner/group/mode to
      # each newly-created path COMPONENT along the way, not just the
      # leaf. Ansible's own file module (ensure_directory) walks
      # the path component-by-component with a bare os.mkdir per
      # missing dir, explicitly applying attributes to each one it
      # creates; a single Dir.mkdir_p call has no such per-component
      # hook, so a task creating a *nested* path whose intermediate
      # components don't exist yet left every newly-created ancestor
      # directory owned by whoever this process runs as (root) except
      # the leaf, which #apply_file_attributes below still handles.
      #
      # Found benchmarking geerlingguy.solr: "Ensure Solr conf
      # directories exist." (path: .../data/collection1/conf, owner:
      # solr_user, recurse: true) needed a LATER become_user: solr
      # task (`bin/solr create`) to delete/recreate that same conf/
      # subdirectory - which needs WRITE permission on its parent
      # (collection1), and a root-owned 0755 ancestor denies that to a
      # non-root user ("Unable to delete file").
      create_failure_msg = nil
      create_failure_exception = nil
      create_failure_result = nil
      components = ensure_directory_components(path)
      failing_component = components.last? || path
      diff_data : JSON::Any? = nil
      created = begin
        leaf = components.last?
        components.each do |component|
          next if Dir.exists?(component)
          failing_component = component
          diff_data = create_component(component, leaf, prev_state, diff_data)
        end
        true
      rescue ex : AttributeSyscallError
        # A failed chown/chgrp on a just-created ancestor keeps the same
        # split shape as every other syscall failure: bare "<attr> failed"
        # msg plus, for a chown, the OSError under `exception` (issue
        # #603). The lookup failures below stay on the combined-string
        # form because Ansible raises those as plain strings in basic.py.
        create_failure_msg = FileAttrs.syscall_msg(ex.attr)
        create_failure_exception = FileAttrs.syscall_exception(ex.attr, ex.path, ex.original)
        false
      rescue ex : AttributeSyscallCrash
        # A re-raised chmod OSError is an uncaught module exception, so
        # real never reports the component path or its stat block.
        create_failure_result = attribute_crash_result(ex.detail)
        false
      rescue ex : SelinuxContextError
        # A failed chcon on a just-created ancestor keeps the FULL
        # 'invalid selinux context' shape (issue #913) -
        # selinux_context_failure already statted the component and set
        # path: to it, so hand the composed result straight through.
        create_failure_result = ex.result
        false
      rescue ex
        # apply_file_attributes -> apply_single_file_attributes can raise
        # a real, specific failure (owner:/group: naming a system user/
        # group that doesn't exist - see that method's own comment) that
        # must reach the user, not be discarded behind a generic "Failed
        # to create directory" the way an actual Dir.mkdir permission
        # failure is - keep ex.message when there is one.
        create_failure_msg = ex.message
        false
      end
      unless created
        if prebuilt = create_failure_result
          return prebuilt
        end
        # Ansible's ensure_directory fails on the first created ancestor
        # whose owner/group can't be applied, and fail_json(path=<that
        # ancestor>) makes add_path_info stat THAT directory (live-verified
        # vs 2.19.11: nested new path /x/n1/a/b with an unknown owner
        # reports path /x/n1 plus its uid/gid/mode/size/state). The
        # leaf `path` here would not exist yet, so no stat fields rode along.
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: create_failure_msg || "Failed to create directory",
          path: failing_component
        ).tap do |result|
          if create_failure_exception
            result.extra["exception"] = JSON::Any.new(create_failure_exception)
          end
        end
      end

      # Apply attributes
      apply_file_attributes(path, recursive: true?(@params["recurse"]?))
      update_times(path)

      PluginResult.new(
        changed: true,
        failed: false,
        diff: diff_data,
        path: path,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # Create one missing path component and apply its attributes. file.py
    # diffs each newly created component BEFORE applying them, so the before
    # side is the umask-derived mode the bare mkdir just produced. The leaf
    # is created last and its entries are the ones real's diff ends up
    # carrying, so earlier components keep the diff they were handed.
    private def create_component(component : String, leaf_path : String?, prev_state : String, diff_data : JSON::Any?) : JSON::Any?
      Dir.mkdir(component) unless Dir.exists?(component)
      diff = component == leaf_path ? get_attribute_diff(component, prev_state, "directory") : diff_data
      apply_file_attributes(component, recursive: false)
      diff
    end

    # file.py's ensure_directory rebuilds the path one component at a time
    # (`path.strip('/').split('/')`, each joined back on with '/'), so a
    # trailing slash never reaches the curpath it mkdirs and reports in a
    # failure's path: a newly-created "/etc/traefik/" fails with
    # "path": "/etc/traefik" (arillso.traefik, issue #2031). A relative
    # path also loses the leading slash that the join adds.
    private def ensure_directory_components(path : String) : Array(String)
      absolute = path.starts_with?('/')
      cursor = ""
      path.strip('/').split('/').map do |dirname|
        cursor = "#{cursor}/#{dirname}"
        cursor = cursor.lstrip('/') unless absolute
        cursor
      end
    end

    # Handle state=file
    private def handle_file(path : String) : PluginResult
      validate_timestamps!

      # ensure_file_attributes resolves a FOLLOWED symlink first and then
      # rejects every prev_state but file/hard - which is what makes an
      # explicit state: file on a directory (or on a link with follow:
      # false) a hard failure. The implicit state never gets here for those:
      # resolve_state already answered the path's own type.
      prev_state = path_state(path)
      if follow_symlinks? && prev_state == "link"
        if target = resolved_link_target(path)
          path = target
          prev_state = path_state(path)
        end
      end

      unless prev_state.in?("file", "hard")
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "file (#{path}) is #{prev_state}, cannot continue",
          path: path,
          state: prev_state
        )
      end

      # Anything that exists and isn't a directory or a link (socket, fifo,
      # device node, ...) still gets its owner/group/mode managed here -
      # Ansible's own `get_state()` defaults every such path to "file" for
      # exactly this reason (its own comment: "could be many other things,
      # but defaulting to file"), which is why
      # `file: path=/var/run/docker.sock group=docker` on a Unix socket
      # works against ansible-playbook.
      attrs_changed = update_attributes_if_needed(path, is_directory: false)

      # Generate diff for attribute changes
      diff_data = attrs_changed ? get_attribute_diff(path) : nil

      apply_file_attributes(path) if attrs_changed && !@check_mode

      # set_fs_attributes_if_different is followed by
      # update_timestamp_for_file UNCONDITIONALLY, so a converged file with
      # modification_time: now is changed even though no attribute moved.
      times_changed = update_times(path)
      changed = attrs_changed || times_changed

      PluginResult.new(
        changed: changed,
        failed: false,
        # Ansible's file module result carries NO msg on any success path -
        # attribute updates included (live-verified vs 2.19.11: a mode
        # change on an existing file serializes as path, changed, the
        # stat block, failed - no msg key). msg: "" serializes as no msg
        # key - PluginResult omits empty msgs unless include_empty_msg.
        msg: "",
        diff: diff_data,
        path: path,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # Ansible's file.py (ensure_symlink) skips set_fs_attributes_if_different
    # and calls module.warn when follow: is true and the dest symlink's
    # target does not exist - chowning through the dangling link would
    # fail with ENOENT, where Ansible only warns, on both the created-link
    # and the already-correct-link success paths (its check_mode return
    # happens before this point, so check mode never warns).
    DANGLING_FOLLOW_LINK_WARNING = "Cannot set fs attributes on a non-existent symlink target. follow should be set to False to avoid this."

    private def dangling_follow_link?(path : String) : Bool
      follow_symlinks? && File.symlink?(path) && !File.exists?(path)
    end

    # The warning fires on every non-check-mode run over a dangling
    # follow link, changed or not.
    private def attach_dangling_follow_warning(result : PluginResult, path : String) : Nil
      return unless dangling_follow_link?(path)
      result.extra["warnings"] = JSON::Any.new([JSON::Any.new(DANGLING_FOLLOW_LINK_WARNING)])
    end

    # Handle state=link (symbolic link)
    private def handle_link(path : String) : PluginResult
      validate_timestamps!

      # A dest that is ALREADY a symlink needs no src: - real's
      # ensure_symlink reads it off the link ("If src is None that means we
      # are expecting to update an existing link") and only runs the
      # attribute setters, so rhel9_stig's `file: path={{ item }} owner:
      # root` loop over /lib and /lib64 (both symlinks into /usr) is `ok`
      # for real. krikri instead aborted the play at "src parameter
      # required for state=link", cutting 220 tasks off the round's
      # transcript (round29939660).
      if @params["src"]?.nil? && File.symlink?(path)
        return existing_link_result(path, implied_link_src(path))
      end

      prev_state = path_state(path)
      src = link_conversion_gate(path, prev_state)
      return src if src.is_a?(PluginResult)

      # Check if link already exists and points to correct target
      current_target = try_readlink(path)
      return existing_link_result(path, src) if current_target == src

      # initial_diff(path, 'link', prev_state): the state pair for a
      # non-link dest, before/after src for a re-point.
      diff_pair = link_diff_pair(path, prev_state, current_target, src)

      # Link doesn't exist or points to wrong target
      if @check_mode
        # A dest that still exists (a wrong-target link) goes through
        # Ansible's set_fs_attributes_if_different even in check mode, so
        # the owner:/group: lookup fails on it exactly as a real run's
        # would; a genuinely missing dest stays a plain "changed"
        # (check_mode_owner_group_lookup!'s own existence gate).
        check_mode_owner_group_lookup!(path)
        return PluginResult.new(
          changed: true,
          failed: false,
          msg: "",
          dest: path,
          src: src,
          # A dest that exists (a wrong-target link) still runs real's
          # setters under --check, so their entries belong in the diff; a
          # genuinely missing dest returns before load_file_common_arguments.
          diff: link_diff_json(diff_pair, path, attributes: File.exists?(path)),
          key_order: SUCCESS_KEY_ORDER
        )
      end

      # Create symbolic link
      if prev_state == "absent"
        begin
          File.symlink(src, path)
        rescue ex : File::Error
          return link_creation_failure(path, src, ex)
        end
      elsif failure = replace_link(path, src, prev_state)
        return failure
      end

      created_link_result(path, src, diff_pair)
    end

    # ensure_symlink's src handling up to and including its force gates, in
    # real's own order: the src-exists check when src: is given (skipped by
    # force:), the directory/file/hard conversion gates, and only then the
    # missing-src failure. Answers the tilde-expanded src or the failure.
    private def link_conversion_gate(path : String, prev_state : String) : String | PluginResult
      src = @params["src"]?.try { |value| expand_tilde(value) }
      if src && !true?(@params["force"]?)
        return link_src_missing_result(path, src) unless File.exists?(link_absolute_src(path, src))
      end
      if failure = link_conversion_failure(path, prev_state)
        return failure
      end
      return PluginResult.new(changed: false, failed: true, msg: "src is required for creating new symlinks") unless src
      src
    end

    # ensure_symlink's force gates, which run before its check-mode return
    # too: a non-link dest converts only with force:, and a directory only
    # when it is empty.
    private def link_conversion_failure(path : String, prev_state : String) : PluginResult?
      force = true?(@params["force"]?)
      case prev_state
      when "directory"
        unless force
          return link_conversion_failure_result(path, "refusing to convert from directory to symlink for #{path}")
        end
        unless dir_entries(path).empty?
          return link_conversion_failure_result(path, "the directory #{path} is not empty, refusing to convert it")
        end
      when "file", "hard"
        unless force
          return link_conversion_failure_result(path, "refusing to convert from #{prev_state} to symlink for #{path}")
        end
      end
      nil
    end

    private def link_conversion_failure_result(path : String, msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg, path: path)
    end

    private def dir_entries(path : String) : Array(String)
      Dir.children(path)
    rescue File::Error
      [] of String
    end

    # ensure_symlink's atomic replacement: the new link is created under a
    # temporary name in the dest's own directory and renamed over it, so the
    # dest never goes missing (an empty directory converts via rmdir first).
    # nil on success, the failure result otherwise.
    private def replace_link(path : String, src : String, prev_state : String) : PluginResult?
      temporary = File.join(File.dirname(path), ".#{Process.pid}.#{Time.utc.to_unix_f}.tmp")
      begin
        Dir.delete(path) if prev_state == "directory"
        File.symlink(src, temporary)
        File.rename(temporary, path)
        nil
      rescue ex : File::Error
        File.delete?(temporary)
        link_replacement_failure(temporary, path, src, ex)
      end
    end

    # The src an existing link implies when the task gave none: file.py's
    # `if src is None: if follow and os.path.exists(b_path): src =
    # readlink(b_path)`. follow: defaults to true here, and os.path.exists
    # is false for a dangling link, so that link keeps a null src in the
    # result (live-verified vs 2.21.6: the same task reports `"src":
    # "target"` with follow at its default and `"src": null` with
    # follow: false).
    private def implied_link_src(path : String) : String?
      return nil unless follow_symlinks? && File.exists?(path)
      try_readlink(path)
    end

    private def existing_link_result(path : String, src : String?) : PluginResult
      # Link exists and points to correct target
      attrs_changed = update_attributes_if_needed(path, is_directory: false, skip_mode: skip_link_mode_compare?)
      changed = attrs_changed

      # ensure_symlink still returns its initial_diff on this path (real's
      # set_fs_attributes_if_different is handed it), so --diff's registered
      # result carries at least the {"path": ...} pair even when nothing
      # changes - and even when the link dangles. Built before the apply,
      # against the followed stat the setters see (load_file_common_arguments
      # resolves a link's path).
      diff_data = link_diff_json(link_settled_diff_pair(path), path, attributes: true)

      # Ansible's file.py skips fs attributes and warns when follow is
      # true and the link's target is missing (update_attributes_if_needed
      # already reports nothing to do for a dangling follow link, since
      # stat_follow comes back nil).
      unless dangling_follow_link?(path)
        apply_file_attributes(path) if attrs_changed && !@check_mode
        changed = update_times(path) || attrs_changed
      end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        dest: path,
        src: src,
        diff: diff_data,
        key_order: SUCCESS_KEY_ORDER
      )
      attach_dangling_follow_warning(result, path) unless @check_mode
      result
    end

    # file.py's initial_diff(path, 'link', 'link') for an already-correct
    # link: the seeded {"path": ...} pair, no state pair (same state) and no
    # src pair. A dangling link still gets it (initial_diff never stats).
    private def link_settled_diff_pair(path : String) : LinkDiff?
      return nil unless @diff_mode
      skeleton = attribute_diff_skeleton(path)
      {before: skeleton[:before], after: skeleton[:after]}
    end

    # ensure_symlink ends in Ansible's set_fs_attributes_if_different just
    # like every other state, so its set_mode_if_different runs for an
    # already-correct link too. Which stat that setters sees is decided by
    # load_file_common_arguments: with the default follow: true the path is
    # resolved to the link's TARGET (a mode: difference there is a real,
    # applicable change - chmod goes through the link), while follow: false
    # keeps the link itself, whose own bits are always 0777 and can never be
    # changed on Linux.
    #
    # In a real run over a follow: false link, basic.py chmods through the
    # link, re-reads the link's unchanged 0777 and reports ok, so not
    # comparing mode reproduces what the run leaves behind. Under --check it
    # returns changed before attempting the chmod ("if self.check_mode:
    # return True" after the prev_mode != mode test), which is only ever
    # observable there - buluma.timezone's `mode: '0644'` + `follow: false`
    # symlink task (issue #2133).
    private def skip_link_mode_compare? : Bool
      return false if follow_symlinks?
      !@check_mode
    end

    private def created_link_result(path : String, src : String, diff_pair : LinkDiff?) : PluginResult
      # The setters' diff entries, read before the apply below changes the
      # very mode/owner they compare.
      diff_data = link_diff_json(diff_pair, path, attributes: true)

      # Apply attributes - Ansible's file module defaults follow: to
      # true for every state (including state: link), so it follows the
      # dest symlink and chowns the TARGET, not the link itself; a chown
      # the running user isn't allowed to do on the target therefore
      # fails the task exactly as it would on a plain file. When that
      # target is missing (a dangling link), Ansible instead skips the
      # attributes entirely and only warns - applying them would chown
      # through the link and die on ENOENT.
      unless dangling_follow_link?(path)
        apply_file_attributes(path)
        update_times(path)
      end

      # Ansible's link results carry NO msg on any success path - created,
      # re-pointed or already-correct alike (live-verified vs 2.19.11 at
      # -v: {changed, dest, src} + the add_path_info stat fields only).
      result = PluginResult.new(
        changed: true,
        failed: false,
        msg: "",
        dest: path,
        src: src,
        diff: diff_data,
        key_order: SUCCESS_KEY_ORDER
      )
      attach_dangling_follow_warning(result, path)
      result
    end

    # Real joins a relative src with the DEST's directory for the existence
    # check (file.py's absrc = os.path.join(relpath, src), relpath = dest's
    # dirname unless dest is a non-link directory) - a symlink's relative
    # target resolves against the link's own directory, never the module
    # process's cwd. The old File.exists?(src) checked cwd-relative, so
    # baztian.joplin's `src: Joplin-<v>.AppImage` + `dest: /opt/Joplin.AppImage`
    # failed "src file does not exist" on a file that DID exist next to the
    # dest (round 5250000).
    private def link_absolute_src(path : String, src : String) : String
      return src if src.starts_with?('/')
      relpath = !File.symlink?(path) && Dir.exists?(path) ? path : File.dirname(path)
      File.join(relpath, src)
    end

    private def link_src_missing_result(path : String, src : String) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "src file does not exist, use 'force=yes' if you really want to create the link: #{link_absolute_src(path, src)}",
        path: path,
        src: src
      )
    end

    # ensure_symlink's initial_diff(path, 'link', prev_state): the state
    # pair only when the dest was not already a link, else the src change a
    # re-point records.
    private def link_diff_pair(path : String, prev_state : String, current_target : String?, src : String) : LinkDiff?
      return nil unless @diff_mode
      skeleton = attribute_diff_skeleton(path)
      before = skeleton[:before]
      after = skeleton[:after]
      if prev_state == "link"
        before["src"] = JSON::Any.new(current_target) if current_target
        after["src"] = JSON::Any.new(src)
      else
        before["state"] = JSON::Any.new(prev_state)
        after["state"] = JSON::Any.new("link")
      end
      {before: before, after: after}
    end

    # The diff JSON for a link operation: the pair's own entries, then the
    # attribute setters' ones. ensure_symlink only reaches the setters for a
    # dest that exists and is not a followed DANGLING link (that path warns
    # and skips them) - and it reads them through the followed stat, like
    # load_file_common_arguments. The setters record a mode entry even when
    # their chmod is later swallowed (a follow: false link's 0777 bits), so
    # no skip_mode here: that only decides the changed verdict.
    private def link_diff_json(pair : LinkDiff?, path : String, attributes : Bool) : JSON::Any?
      pair.try do |link_diff|
        if attributes && !dangling_follow_link?(path)
          if info = follow_symlinks? ? stat_follow(path) : lstat(path)
            append_attribute_diff_entries(link_diff[:before], link_diff[:after], info, path)
          end
        end
        generate_attribute_diff(link_diff[:before], link_diff[:after])
      end
    end

    # ensure_hardlink's src setup checks: src: is only required when the
    # dest isn't already a hard link, and a given src must exist (before
    # anything else touches the filesystem, check mode included).
    private def hard_link_src_failure(path : String, prev_state : String) : PluginResult?
      raw_src = @params["src"]?
      if raw_src.nil?
        return nil if prev_state == "hard"
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "src is required for creating new hardlinks"
        )
      end

      src = expand_tilde(raw_src)
      unless File.exists?(src)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "src does not exist",
          dest: path,
          src: src
        )
      end

      nil
    end

    # ensure_hardlink's own "nothing to do" verdicts: prev_state hard with
    # the same inode, or a symlink already spelling exactly the requested
    # src (real compares the raw readlink). Only the attribute/timestamp
    # setters run from there.
    private def hard_link_settled?(path : String, src : String, prev_state : String) : Bool
      case prev_state
      when "hard" then same_inode?(path, src)
      when "link" then try_readlink(path) == src
      else             false
      end
    end

    # Real compares inodes with os.stat, i.e. THROUGH the links, so a src:
    # that is itself a symlink compares its target's inode (lstat would see
    # the symlink's own; a hard-linked dest is never a symlink, so only the
    # src side can differ).
    private def same_inode?(path : String, src : String) : Bool
      dest_stat = stat_follow(path)
      src_stat = stat_follow(src)
      !!(dest_stat && src_stat && dest_stat.st_ino == src_stat.st_ino)
    end

    # A before/after diff pair, still open for the setters' own entries.
    private alias HardLinkDiff = NamedTuple(before: Hash(String, JSON::Any), after: Hash(String, JSON::Any))

    # The same pair for state=link's diffs.
    private alias LinkDiff = NamedTuple(before: Hash(String, JSON::Any), after: Hash(String, JSON::Any))

    # file.py's initial_diff(path, 'hard', prev_state): the path pair, the
    # state pair whenever the dest was not already a hard link, and - for a
    # dest that is a symlink - the src it pointed at before and the src it
    # is being repointed to.
    private def hard_link_diff_pair(path : String, prev_state : String, src : String?) : HardLinkDiff?
      return nil unless @diff_mode
      skeleton = attribute_diff_skeleton(path)
      before = skeleton[:before]
      after = skeleton[:after]
      unless prev_state == "hard"
        before["state"] = JSON::Any.new(prev_state)
        after["state"] = JSON::Any.new("hard")
      end
      if prev_state == "link" && src && (current = try_readlink(path)) != src
        before["src"] = JSON::Any.new(current) if current
        after["src"] = JSON::Any.new(src)
      end
      {before: before, after: after}
    end

    # The setters' entries, added while real applies them - against the
    # FOLLOWED stat, because load_file_common_arguments resolves a symlink
    # dest's path when follow: (the file module's default) is on. Called
    # before the apply so the before side is still the old value.
    private def append_hard_link_attribute_diff(pair : HardLinkDiff, path : String) : JSON::Any
      if info = stat_follow(path)
        append_attribute_diff_entries(pair[:before], pair[:after], info, path)
      end
      generate_attribute_diff(pair[:before], pair[:after])
    end

    # The already-linked verdict: Ansible's result echoes dest/src in check
    # mode too (same result dict as the run path, live-verified vs
    # 2.19.11 via a registered `debug: msg="{{ h.dest }}"`), and carries
    # the diff initial_diff seeded even when nothing changes.
    private def hard_link_existing_result(path : String, src : String?, changed : Bool, diff_pair : HardLinkDiff?) : PluginResult
      # Ansible still runs the owner:/group: lookup on the linked dest
      # and fails it when the name is unknown (its
      # check_file_absent_if_check_mode only skips paths that don't
      # exist) - issue #1041's check-mode class.
      check_mode_owner_group_lookup!(path) if @check_mode
      attrs_changed = update_attributes_if_needed(path, is_directory: false)
      diff_data = diff_pair.try { |pair| append_hard_link_attribute_diff(pair, path) }
      apply_file_attributes(path) if attrs_changed && !@check_mode
      changed = update_times(path) || attrs_changed || changed

      PluginResult.new(
        changed: changed,
        failed: false,
        msg: "",
        dest: path,
        src: src,
        diff: diff_data,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # A refused ensure_hardlink conversion: fail_json(msg=..., dest=path,
    # src=src), so add_path_info merges the dest's own stat block - the
    # dest still exists, which is why every one of these refusals reports
    # it (execute's central merge does that part).
    private def hard_link_conflict(path : String, src : String, msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg, dest: path, src: src)
    end

    # ensure_hardlink's atomic replacement, used for every previous state
    # but absent: the new hard link is made under a temporary name in the
    # dest's own directory and renamed over it. A DIRECTORY dest is
    # os.unlink'd first, which fails (EISDIR on an empty directory real
    # still refuses to rmdir) with "Error while replacing: ...".
    private def replace_hard_link(path : String, src : String, prev_state : String) : PluginResult?
      temporary = File.join(File.dirname(path), ".#{Process.pid}.#{Time.utc.to_unix_f}.tmp")
      begin
        if prev_state == "directory" && File.exists?(path)
          begin
            File.delete(path)
          rescue File::NotFoundError
          rescue ex : File::Error
            return hard_link_unlink_failure(path, ex)
          end
        end
        File.link(src, temporary)
        File.rename(temporary, path)
        nil
      rescue ex : File::Error
        File.delete?(temporary)
        hard_link_replacement_failure(temporary, path, src, ex)
      end
    end

    # os.unlink's own OSError names the one path it was handed, unlike the
    # two-name "src -> temp" text a failed os.link inside the replacement
    # reports.
    private def hard_link_unlink_failure(path : String, ex : File::Error) : PluginResult
      errno = ex.os_error.try(&.value)
      detail = errno ? oserror_text(errno, path) : (ex.message || "OSError")
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Error while replacing: #{detail}",
        path: path
      )
    end

    # os.link/os.rename inside the replacement: the OSError repr carries the
    # two names the call was handed.
    private def hard_link_replacement_failure(temporary : String, path : String, src : String, ex : File::Error) : PluginResult
      errno = ex.os_error.try(&.value)
      detail = errno ? "#{oserror_text(errno, src)} -> b'#{temporary}'" : (ex.message || "OSError")
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Error while replacing: #{detail}",
        path: path
      )
    end

    # ensure_hardlink's prev_state switch up to (not including) the
    # replacement: nil means "go ahead and link", a PluginResult is one of
    # real's refusals or its directory inode-equal no-op. Every branch
    # reaching here has a real change to make - an inode-equal or
    # same-readlink dest was already answered by hard_link_settled?.
    private def hard_link_refusal(path : String, src : String, prev_state : String) : PluginResult?
      case prev_state
      when "absent", "link"
        nil
      when "hard"
        hard_link_conflict(path, src, "Cannot link, different hard link exists at destination") unless true?(@params["force"]?)
      when "file"
        hard_link_conflict(path, src, "Cannot link, #{prev_state} exists at destination") unless true?(@params["force"]?)
      when "directory"
        hard_link_directory_refusal(path, src)
      else
        PluginResult.new(changed: false, failed: true, msg: "unexpected position reached", dest: path, src: src)
      end
    end

    # ensure_hardlink's directory branch: a dest holding the SAME inode is
    # a bare {'path': ..., 'changed': False} no-op returned before the
    # attribute pass; any other directory converts only with force:.
    private def hard_link_directory_refusal(path : String, src : String) : PluginResult?
      return nil unless File.exists?(path)
      if same_inode?(path, src)
        return PluginResult.new(
          changed: false,
          failed: false,
          msg: "",
          path: path,
          key_order: SUCCESS_KEY_ORDER
        )
      end
      hard_link_conflict(path, src, "Cannot link: different hard link exists at destination") unless true?(@params["force"]?)
    end

    # The link-making half of ensure_hardlink. A fresh link gets os.link
    # directly, and file.py rewrites a follow:ed symlink src to the
    # readlink it names first (used as-is, so a relative one stays relative
    # to the module's cwd, exactly like real); every other previous state
    # goes through the atomic temporary-name replacement.
    private def create_or_replace_hard_link(path : String, src : String, prev_state : String) : PluginResult?
      return replace_hard_link(path, src, prev_state) unless prev_state == "absent"
      begin
        link_src = follow_symlinks? && File.symlink?(src) ? File.readlink(src) : src
        File.link(link_src, path)
        nil
      rescue ex : File::Error
        link_creation_failure(path, src, ex)
      end
    end

    # Handle state=hard (hard link).
    #
    # file.py's ensure_hardlink, branch for branch. Unlike state=link, a
    # dest that already exists in another form is NOT silently replaced:
    # only a symlink is repointed without force: - a regular file or a
    # different hard link is refused, and a directory gets its own colon
    # variant. Each refusal is fail_json(msg=..., dest=, src=), so the
    # dest's stat block rides along, and check mode does NOT get to skip
    # those refusals (they run before its early return).
    private def handle_hard_link(path : String) : PluginResult
      validate_timestamps!
      prev_state = path_state(path)
      if failure = hard_link_src_failure(path, prev_state)
        return failure
      end

      # hard_link_src_failure only lets a missing src: through for an
      # already-hard-linked dest, which then has nothing to link.
      raw_src = @params["src"]?
      if raw_src.nil?
        return hard_link_existing_result(path, nil, false, hard_link_diff_pair(path, prev_state, nil))
      end
      src = expand_tilde(raw_src)
      if hard_link_settled?(path, src, prev_state)
        return hard_link_existing_result(path, src, false, hard_link_diff_pair(path, prev_state, src))
      end
      if refusal = hard_link_refusal(path, src, prev_state)
        return refusal
      end

      diff_pair = hard_link_diff_pair(path, prev_state, src)
      unless @check_mode
        if failure = create_or_replace_hard_link(path, src, prev_state)
          return failure
        end
      end

      # file.py's check-mode early return: an absent dest exits with just
      # the changed verdict and initial_diff - no attribute pass, and no
      # stat block (there is nothing to stat).
      if @check_mode && !File.exists?(path)
        return PluginResult.new(
          changed: true,
          failed: false,
          msg: "",
          dest: path,
          src: src,
          diff: diff_pair.try { |pair| generate_attribute_diff(pair[:before], pair[:after]) },
          key_order: SUCCESS_KEY_ORDER
        )
      end

      hard_link_existing_result(path, src, true, diff_pair)
    end

    # Handle state=touch
    private def handle_touch(path : String) : PluginResult
      validate_timestamps!
      prev_state = path_state(path)
      # execute_touch branches on get_state(), NOT os.path.exists: a
      # dangling symlink is prev_state "link", so real never opens (and so
      # never creates) the missing target.
      prev_state == "absent" ? touch_create(path, prev_state) : touch_existing(path, prev_state)
    end

    # execute_touch's already-existing branch (a dangling symlink included:
    # its get_state is "link"). Ansible's own idempotency lives here:
    # touching only actually changes mtime/atime to "now" when
    # modification_time:/access_time: isn't `preserve` (its default, with no
    # param at all, IS "now" - always changed then), so
    # `modification_time: preserve` + `access_time: preserve` (dev-sec
    # os_hardening's own way of using state=touch as a pure
    # create-if-missing-else-fix-attributes op) must be genuinely idempotent
    # on a second run, not unconditionally bump the timestamps to now and
    # report changed regardless.
    private def touch_existing(path : String, prev_state : String) : PluginResult
      attr_path = touch_attribute_path(path)
      if crash = touch_setter_crash(attr_path)
        return crash
      end

      attrs_changed = update_attributes_if_needed(path, is_directory: false)
      attrs_changed = true if touch_check_mode_setter_change?(attr_path)
      diff_data = touch_diff(path, prev_state)
      apply_file_attributes(path) if attrs_changed && !@check_mode
      if failure = touch_time_failure(attr_path)
        return failure
      end

      # Real file: never carries msg on a success path (its result is
      # changed/dest/gid/... attribute fields only), so the wire result
      # omits msg entirely - "File touched" used to leak into both the
      # ad-hoc JSON dump and the playbook-style msg display line.
      # state=touch specifically reports under `dest`, not `path` (live-
      # verified against ansible-core 2.19.4 - touch is the one file:
      # state that uses dest, unlike file/directory/link/absent below).
      PluginResult.new(
        changed: attrs_changed || update_times(path, default_now: true),
        failed: false,
        msg: "",
        diff: diff_data,
        dest: path,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # basic.py's setters lstat their (resolved) path before doing anything,
    # so a mode:/owner:/group: over a missing target is an uncaught
    # FileNotFoundError - a module crash, not a task result - while a
    # follow: false dangling link lstats fine and only its os.stat misses
    # (silently, inside the chmod).
    private def touch_setter_crash(attr_path : String) : PluginResult?
      return nil if @check_mode || !touch_attribute_requested?
      errno = lstat_raw_errno(attr_path)
      return nil unless errno
      PluginResult.module_crash(oserror_text(errno.value, attr_path), include_detail: false)
    end

    # ...and the setters check mode skips (check_file_absent_if_check_mode
    # answers True before their own stat) still report the change they would
    # have made.
    private def touch_check_mode_setter_change?(attr_path : String) : Bool
      return false unless @check_mode && touch_attribute_requested?
      !stat_follow_errno(attr_path).nil?
    end

    private def touch_attribute_requested? : Bool
      !!(requested_attr("owner") || requested_attr("group") || @params["mode"]?)
    end

    # update_timestamp_for_file stats the resolved path and fails the task
    # (naming that path) when it cannot - only a touch preserving BOTH
    # timestamps skips the stat entirely.
    private def touch_time_failure(attr_path : String) : PluginResult?
      return nil unless touch_times_requested?
      errno = stat_follow_errno(attr_path)
      return nil unless errno
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Error while updating modification or access time: #{oserror_text(errno.value, attr_path)}",
        path: attr_path
      )
    end

    # execute_touch's prev_state "absent" branch. Python's open() defaults to
    # 0666 (the process umask then trims it); Crystal's File.open defaults
    # its perm to 0644, so the explicit 0666 here is what makes a fresh touch
    # follow the umask like Ansible (umask 002 -> 0664, umask 022 -> 0644).
    # On an EXISTING path the perm arg is ignored by open(2), so a touch
    # never rewrites an existing file's mode.
    private def touch_create(path : String, prev_state : String) : PluginResult
      if @check_mode
        # Ansible's check-mode touch on an absent path reports
        # changed + dest only - no stat fields (nothing exists to stat),
        # no msg, no state echo (live-verified against ansible-core
        # 2.19.4).
        return PluginResult.new(
          changed: true,
          failed: false,
          msg: "",
          dest: path,
          key_order: SUCCESS_KEY_ORDER
        )
      end

      # On failure Ansible's file module fails with the plain
      # "Error, could not touch target." plus the path echo
      # (fail_json(msg=..., path=path)) - no errno suffix on any
      # open() failure, ENOENT parent or ENOTDIR component alike
      # (live-verified vs 2.19.11 for both cases; the path doesn't
      # exist at exit time, so add_path_info merges nothing).
      created = begin
        File.open(path, "w", 0o666) { }
        true
      rescue ex : File::Error
        # Ansible's fail_json(path=path, exception=ex): the RESULT's msg
        # stays plain, but the OSError str rides the (display-only)
        # `exception` key - Ansible 2.19's error block composes the header
        # as "<msg>: <exception>" while the dumped result keeps the
        # bare msg (live-verified vs 2.19.11).
        @last_error = oserror_repr(path, ex)
        false
      end
      unless created
        result = PluginResult.new(
          changed: false,
          failed: true,
          msg: "Error, could not touch target.",
          path: path
        )
        result.extra["exception"] = JSON::Any.new(@last_error || "")
        return result
      end

      # Ansible's execute_touch builds the diff right after creating the
      # file and before touching its attributes, so a fresh touch diffs an
      # absent -> touch state transition plus the umask-derived mode the
      # new file started with.
      diff_data = touch_diff(path, prev_state)

      # Apply attributes
      apply_created_touch_attributes(path, prev_state)

      PluginResult.new(
        changed: true,
        failed: false,
        msg: "",
        diff: diff_data,
        dest: path,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # The path file.py's load_file_common_arguments hands every attribute
    # setter: the task path itself, or - with follow: (the default) and a
    # symlink dest - its target, which a lenient os.path.realpath names even
    # when it is missing.
    private def touch_attribute_path(path : String) : String
      return path unless follow_symlinks? && File.symlink?(path)
      resolved_link_target(path) || path
    end

    # The raw stat errno of a followed path, nil when it stats.
    private def stat_follow_errno(path : String) : Errno?
      stat = LibC::Stat.new
      return nil if LibC.stat(path, pointerof(stat)) == 0
      Errno.value
    end

    # The raw lstat errno, ENOENT included (lstat_errno above folds it into
    # "no error" for the EACCES warning).
    private def lstat_raw_errno(path : String) : Errno?
      stat = LibC::Stat.new
      return nil if LibC.lstat(path, pointerof(stat)) == 0
      Errno.value
    end

    # execute_touch's timestamps are "now" unless told otherwise, so only a
    # touch preserving BOTH axes reaches update_timestamp_for_file's stat.
    private def touch_times_requested? : Bool
      @params["modification_time"]? != "preserve" || @params["access_time"]? != "preserve"
    end

    # Ansible's execute_touch unwinds a failed attribute apply by removing the
    # file it just created (`if prev_state == 'absent': os.remove(b_path)`,
    # file.py execute_touch's SystemExit handler), so a failed touch of a
    # nonexistent path leaves nothing behind. fNxONE.baseline (#1870) depends
    # on that: its failed cold run used to leave the new /etc/drift in place,
    # and the following --check run then performed the owner:/group: lookup a
    # real 2.21.6 check-mode touch of an ABSENT path never reaches
    # (execute_touch returns changed:true before set_fs_attributes) and failed
    # the play. The removal itself happens in execute, after add_path_info has
    # merged the file's stat block - Ansible's fail_json prints that block
    # while the file still exists, then removes it.
    private def apply_created_touch_attributes(path : String, prev_state : String) : Nil
      apply_file_attributes(path)
      update_times(path, default_now: true)
    rescue ex
      @created_touch_path = path if prev_state == "absent"
      raise ex
    end

    # The cleanup half of Ansible's execute_touch unwind: a state=touch that
    # created the target and then failed has to leave the path absent again
    # (see handle_touch). Best-effort like Ansible's bare os.remove - a removal
    # that itself fails must not replace the task's real failure.
    private def remove_created_touch_target(result : PluginResult) : Nil
      path = @created_touch_path
      return unless path && result.failed?
      @created_touch_path = nil
      begin
        File.delete(path)
      rescue File::Error
      end
    end

    # Handle state=absent
    private def handle_absent(path : String) : PluginResult
      # ensure_absent branches on a single get_state() result, which supplies
      # the changed verdict, initial_diff's prev_state and the
      # rmtree-vs-unlink split. get_state's lstat semantics keep a DANGLING
      # symlink (target gone) a "link" even though File.exists? follows the
      # link and reports false; missing a broken symlink here used to leave
      # it unremoved (Ansible removes those too). lstat is also the
      # non-raising probe: Crystal's File.symlink? goes through
      # File.info? and RAISES File::Error on EACCES rather than returning
      # false, which turned Ansible's ok/absent for a path behind an
      # unreadable ancestor into "Unable to get file info:
      # ...: Permission denied".
      prev_state = path_state(path)

      if prev_state == "absent"
        # Path doesn't exist, nothing to do. ensure_absent's own result
        # dict carries state: "absent" - the one state file.py writes
        # itself rather than leaving it to add_path_info (which merges
        # nothing here, the path being gone).
        return PluginResult.new(
          changed: false,
          failed: false,
          msg: "",
          path: path,
          state: "absent",
          key_order: ABSENT_KEY_ORDER
        )
      end

      # ensure_absent builds initial_diff() from get_state() BEFORE it
      # removes anything, and keeps it on the result in check mode too,
      # so --diff prints the transition for a removal (issue #1749: this
      # engine printed no diff block at all).
      diff_data = absent_diff(path, prev_state)

      # Path exists, remove it
      if @check_mode
        result = PluginResult.new(
          changed: true,
          failed: false,
          diff: diff_data,
          path: path,
          state: "absent",
          key_order: ABSENT_KEY_ORDER
        )
        # Check mode does NOT remove - the file still exists at module
        # exit, so Ansible's add_path_info merges its PRE-removal
        # stats in with state "file" (live-verified against ansible-core
        # 2.19.4), NOT the requested state=absent. #execute's central
        # add_path_info call handles that; nothing else needed here.
        return result
      end

      # Ansible's ensure_absent splits by prev_state: a real directory
      # (symlinks to one included in the unlink branch) goes through
      # shutil.rmtree and fails with "rmtree failed: <OSError>", every
      # other entry through os.unlink and fails with "Unlinking failed.".
      # Crystal's FileUtils.rm_rf rescues every File::Error, so the old
      # code reported changed while leaving the path untouched when the
      # connecting user cannot delete it (issue #1485) - a false success
      # that never converges.
      if prev_state == "directory"
        begin
          FileUtils.rm_r(path)
        rescue ex : File::Error
          # No path:/dest: kwarg here, matching Ansible's bare
          # fail_json(msg=...) - so no add_path_info stat block rides
          # along either.
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "rmtree failed: #{rmtree_oserror_text(path, ex)}"
          )
        end
      else
        begin
          File.delete(path)
        rescue File::NotFoundError
          # Ansible passes over a path that vanished between its
          # lexists check and the unlink, still reporting changed.
        rescue ex : File::Error
          # fail_json(path=...) lets add_path_info merge the (still
          # existing) path's stats; the OSError text never enters the
          # result (the registered exception stays the placeholder) but
          # does ride the failure banner after the msg, as 2.21's
          # fail_json(exception=...) composes it.
          result = PluginResult.new(
            changed: false,
            failed: true,
            msg: "Unlinking failed.",
            path: path
          )
          result.extra["_ansible_error_exception"] = JSON::Any.new(oserror_repr(path, ex))
          return result
        end
      end

      PluginResult.new(
        changed: true,
        failed: false,
        diff: diff_data,
        path: path,
        state: "absent",
        key_order: ABSENT_KEY_ORDER
      )
    end

    # file.py's initial_diff(path, 'absent', prev_state): real seeds both
    # sides with the path, records the state transition whenever the
    # requested state differs from get_state(), and - only for a directory
    # - appends the os.walk listing under "path_content". Built before the
    # delete (issue #1749: --diff printed nothing for a removal).
    private def absent_diff(path : String, prev_state : String) : JSON::Any?
      return nil unless @diff_mode
      return nil if prev_state == "absent"

      before = {"path" => JSON::Any.new(path), "state" => JSON::Any.new(prev_state)} of String => JSON::Any
      after = {"path" => JSON::Any.new(path), "state" => JSON::Any.new("absent")} of String => JSON::Any
      before["path_content"] = directory_path_content(path) if prev_state == "directory"
      generate_attribute_diff(before, after)
    end

    # initial_diff's path_content: every walked subdirectory path, then
    # every walked file path, in os.walk's depth-first order. os.walk
    # classifies an entry with entry.is_dir() (which follows symlinks, so
    # a symlink to a directory lands in "directories") but with
    # followlinks=False never recurses through that symlink.
    private def directory_path_content(path : String) : JSON::Any
      directories = [] of JSON::Any
      files = [] of JSON::Any
      walk_path_content(path, directories, files)
      JSON.parse({
        "directories" => directories,
        "files"       => files,
      }.to_json)
    end

    private def walk_path_content(path : String, directories : Array(JSON::Any), files : Array(JSON::Any)) : Nil
      entries = begin
        Dir.children(path)
      rescue File::Error
        # os.walk's default onerror=None drops a directory it cannot
        # scandir at all (the directory itself was already listed by its
        # parent).
        return
      end

      subdirs = [] of String
      entries.each do |entry|
        full = File.join(path, entry)
        # Distinct from the scandir policy above: os.walk wraps each
        # entry's is_dir() probe in its own OSError rescue and classifies
        # a failed probe as a non-directory, so the rest of the listing
        # survives (a symlink whose target is stat-unreachable is the
        # real-world trigger).
        if directory_entry?(full)
          directories << JSON::Any.new(full)
          subdirs << full unless symlink_entry?(full)
        else
          files << JSON::Any.new(full)
        end
      end
      subdirs.each { |subdir| walk_path_content(subdir, directories, files) }
    end

    private def directory_entry?(path : String) : Bool
      Dir.exists?(path)
    rescue File::Error
      false
    end

    private def symlink_entry?(path : String) : Bool
      File.symlink?(path)
    rescue File::Error
      # os.walk's followlinks=False guard never recurses; treating an
      # unprobeable entry as a link keeps that guarantee.
      true
    end

    # shutil.rmtree's OSError text carries a plain (non-bytes) path repr,
    # unlike os.unlink's b'...' one - live-verified vs ansible-core
    # 2.21.5: "rmtree failed: [Errno 13] Permission denied: '/path'".
    private def rmtree_oserror_text(path : String, ex : File::Error) : String
      failing_path = ex.file || path
      error = ex.os_error
      return ex.message || "OSError" unless error
      "[Errno #{error.value}] #{error.message}: '#{failing_path}'"
    end

    # Check if attributes need updating. Uses a raw `lstat` (not
    # `File::Info`, whose `permissions.value` strips the setuid/setgid/
    # sticky bits) so a requested numeric mode's special bits compare
    # correctly - matches what `stat -c '%U'`/`'%G'`/`'%a'` (no `-L`,
    # i.e. not following symlinks) did before.
    #
    # The follow: parameter (Ansible's file module defaults it to TRUE
    # for every state, so reads follow dest symlinks unless follow:
    # false is given explicitly) flips the read path between lstat and
    # stat (see the stat_follow helper). When true, a `state: file` task
    # with a symlink path compares the TARGET's metadata (owner,
    # group, mode) against the requested values, not the symlink's
    # own. Real bug found benchmarking devsec.hardening.mysql_hardening
    # in round 24 role 2 (the `Protect my.cnf` task has follow: true;
    # previously always used lstat regardless of the follow param, so
    # warm reruns always reported changed because the symlink's
    # permission bits are always 0777 and never match the target's
    # intended 0640 - dev-sec os_hardening's PAM symlinks hit a
    # similar but separate issue handled by the state: link branch
    # below via skip_mode, not this one).
    # `recurse: true`'s own `changed` check - walks the whole tree
    # (mirroring `walk_apply_attributes`'s own walk exactly, so the
    # decision and the eventual apply agree on what "recursive" means),
    # short-circuiting on the first entry that needs anything. A symlink
    # entry does NOT skip the mode check: the walk hands the link's own path
    # to set_fs_attributes_if_different, whose set_mode_if_different compares
    # os.lstat's always-0777 link bits against the requested mode and returns
    # changed in check mode BEFORE any chmod (basic.py:894). The real run's
    # chmod dance follows the link and then restores the target
    # (basic.py:899-912), and basic.py:928-933 only reports changed when the
    # link's own lstat bits moved after that attempt - they never do, so a
    # real run says ok and only --check says changed on a symlink entry.
    # Found benchmarking kurron.php-developer (issue #1152): the
    # JDK tarballs leave ~200 symlinks inside /usr/lib/jvm, so ansible's
    # check-mode "Create privileged folders" (mode: 0755, recurse: yes) says
    # changed on the converged host while this engine, skipping the link's
    # mode, said ok.
    # Entries are checked with lstat semantics (follow: false) even when
    # the task's follow: default is true: Ansible's recursive_set_attributes
    # (file.py) swaps each walked entry's path into the top-level file_args
    # and calls set_fs_attributes_if_different WITHOUT re-resolving it
    # through load_file_common_arguments, and basic.py's
    # set_owner_if_different/set_group_if_different read with os.lstat and
    # change with os.lchown - so for a symlink ENTRY the compare and the
    # chown both hit the LINK ITSELF, not its target. Found benchmarking
    # bmeme.mule (issue #432): install.yml deletes and recreates the
    # version symlink /opt/mule/mule on every run, so at recurse time the
    # link's own owner is still root while its target already belongs to
    # mule - Ansible reports changed (and lchowns the link), while
    # stat-following the link saw the already-correct target and reported
    # ok forever.
    private def recursive_attributes_need_update?(dir : String) : Bool
      recursive_attributes_need_update?(dir, Set(String).new)
    end

    private def recursive_attributes_need_update?(dir : String, seen_targets : Set(String)) : Bool
      Dir.each_child(dir) do |child|
        child_path = File.join(dir, child)
        info = File.info?(child_path, follow_symlinks: false)
        next unless info
        is_symlink = info.symlink?
        is_dir = info.directory? && !is_symlink
        return true if update_attributes_if_needed(child_path, is_directory: is_dir, follow: false)
        return true if is_symlink && follow_symlinks? && symlink_target_needs_update?(dir, child, seen_targets)
        return true if is_dir && recursive_attributes_need_update?(child_path, seen_targets)
      end
      false
    rescue File::Error
      # Permission denied, etc. - matches walk_apply_attributes's own
      # skip-rather-than-fail behavior for the same case.
      false
    end

    # The follow: true half of a walked symlink entry: Ansible additionally
    # resolves the link one level (os.path.join of the walk root and
    # os.readlink - an absolute target stands alone) and applies the same
    # attributes to that target path, recursing into it when it is a
    # directory (os.walk itself never descends through symlinks, so this is
    # the only way an out-of-tree target gets corrected). seen_targets
    # guards against a symlinked cycle, which Ansible only escapes by
    # blowing Python's recursion limit and failing the whole task; the set
    # is shared with (and mutated for) the whole walk.
    private def symlink_target_needs_update?(dir : String, child : String, seen_targets : Set(String)) : Bool
      target = link_target_path(dir, child)
      return false unless target
      target_stat = lstat(target)
      return false unless target_stat
      target_key = "#{target_stat.st_dev}:#{target_stat.st_ino}"
      return false if seen_targets.includes?(target_key)
      seen_targets << target_key
      file_type = target_stat.st_mode & LibC::S_IFMT
      # The resolved target path goes through the same
      # set_fs_attributes_if_different as any walked entry, so a target that
      # is itself a symlink gets the same always-0777 lstat mode compare (no
      # skip) - same verdict rule as the walk entry itself, above.
      return true if update_attributes_if_needed(target, is_directory: file_type == LibC::S_IFDIR, follow: false)
      file_type == LibC::S_IFDIR && recursive_attributes_need_update?(target, seen_targets)
    end

    # The recursion-side equivalent of Ansible's
    # os.path.join(walk_root, os.readlink(entry)): an absolute link target
    # replaces the root entirely, a relative one resolves against the link's
    # own directory.
    private def link_target_path(dir : String, child : String) : String?
      target = try_readlink(File.join(dir, child))
      return nil unless target
      target.starts_with?("/") ? target : File.join(dir, target)
    end

    # owner:/group: as the module sees them. A YAML null (bare `owner:`, or
    # a whole-span `{{ var }}` that resolves to null) is "not requested" -
    # Ansible's basic.py only skips the chown/chgrp when the param is None,
    # so a null owner never reaches the lookup. Only an explicit "" fails
    # the lookup ("chown failed: failed to look up user ").
    private def requested_attr(key : String) : String?
      return nil if explicit_null_param?(key)
      @params[key]?
    end

    private def update_attributes_if_needed(path : String, is_directory : Bool, skip_mode : Bool = false, follow : Bool? = nil) : Bool
      # Recursion overrides this per entry (see
      # recursive_attributes_need_update?): Ansible's recursive walk never
      # re-resolves entry paths through load_file_common_arguments, so its
      # per-entry owner/group compare is os.lstat on the entry itself even
      # when the task's follow: default (true) would resolve the TOP-level
      # path.
      follow = follow_symlinks? if follow.nil?
      changed = false
      info = follow ? stat_follow(path) : lstat(path)
      return false unless info

      # Check mode runs the same owner:/group: lookup the real apply does
      # and fails it on an existing path (Ansible's
      # check_file_absent_if_check_mode skips the lookup only for paths
      # that don't exist yet) - issue #1041.
      check_mode_owner_group_lookup!(path)

      # Check owner - owner: accepts a numeric uid string directly
      # (Ansible tolerates this, e.g. buluma.maven's own `group:
      # "0"` - see apply_single_file_attributes's identical numeric
      # fallback), which must compare against the raw numeric uid, not
      # a resolved name - otherwise an already-correct numeric owner/
      # group (e.g. already gid 0, requested "0") never matched
      # `owner_name(...)`'s own resolved NAME ("root" != "0"), reporting
      # changed: true forever on an already-idempotent directory.
      if owner = requested_attr("owner")
        changed = true if owner_changed?(info.st_uid, owner)
      end

      # Check group - same numeric-vs-name comparison as owner: above.
      if group = requested_attr("group")
        changed = true if group_changed?(info.st_gid, group)
      end

      # `mode:` for `state: link` - see skip_link_mode_compare? for the two
      # halves: a followed link's target mode is compared like any file,
      # while a follow: false link's always-0777 lstat bits are only
      # compared under --check (a real run leaves the target's mode
      # untouched and reports ok, so comparing it there would never
      # converge - dev-sec os_hardening's PAM `system-auth`/`password-auth`
      # symlinks are set up exactly this way).
      if mode = @params["mode"]?
        changed = true if mode_param_changed?(info.st_mode.to_i32, mode, mode_compare_skipped?(path, follow, skip_mode))
      end

      # attr:/attributes: - see attr_changed? below for why this mirrors
      # Ansible's string-comparison semantics (including its own
      # non-idempotent `-`-prefixed quirk) rather than "smarter" per-flag
      # checks.
      changed = true if attr_changed?(path)

      # seuser:/serole:/setype:/selevel: - the shared pending-change probe,
      # basic.py's set_context_if_different first setter.
      changed = true if pending_secontext_change(path)

      changed
    end

    private def mode_param_changed?(current_mode_bits : Int32, mode : String, skip_mode : Bool) : Bool
      return false if skip_mode
      mode_changed?(current_mode_bits, mode)
    end

    # basic.py's set_mode_if_different only reports changed when the lstat mode
    # after its chmod attempt differs from the one before it (basic.py:928-933);
    # Linux has no os.lchmod, so the chmod follows to the target and the
    # underlying_stat dance restores it (basic.py:899-912), leaving a link's own
    # 0777 bits untouched and a real run reporting ok. --check returns changed
    # before that chmod (basic.py:894). Found in round29955127: baztian.java's
    # "Ensure 'man' directory exists." (state: directory, recurse: true,
    # mode: 0755 on /usr/share/man/man1) reported changed on the warm run once
    # apt's openjdk-11 had added man-page symlink entries.
    private def mode_compare_skipped?(path : String, follow : Bool, skip_mode : Bool) : Bool
      skip_mode || (!follow && !@check_mode && File.symlink?(path))
    end

    private def owner_changed?(uid : LibC::UidT, owner : String) : Bool
      owner.matches?(/\A\d+\z/) ? uid != owner.to_u32 : owner_name(uid) != owner
    end

    private def group_changed?(gid : LibC::GidT, group : String) : Bool
      group.matches?(/\A\d+\z/) ? gid != group.to_u32 : group_name(gid) != group
    end

    private def mode_changed?(current_mode_bits : Int32, mode : String) : Bool
      if mode =~ /^0?\d+$/
        # Normalize mode for comparison - perm_octal returns a 3-digit octal
        # for a 0 special digit ("750") but 4 digits otherwise; the task's
        # mode may be written "0750", "750", "0644", etc. Strip a leading
        # zero from BOTH sides so target "0750" vs current "750" compare
        # equal, while setuid/sticky perms (a 4th digit) still match.
        target_mode = normalize_mode(mode)
        current_mode = PluginHelpers::StatFields.perm_octal(current_mode_bits)
        current_mode.lstrip('0') != target_mode.lstrip('0')
      else
        resolve_symbolic_mode(current_mode_bits, mode) != current_mode_bits
      end
    end

    # Normalize mode to octal string
    private def normalize_mode(mode : String) : String
      # If already octal (e.g., "0755"), strip leading zero
      if mode =~ /^0?\d+$/
        return mode.lstrip('0')
      end
      # For symbolic modes, we'd need more complex parsing
      # For now, return as-is
      mode
    end

    # Ansible's file module defaults follow: to true for every state
    # (including state: link), so it follows dest symlinks and applies
    # owner:/group:/mode: to the TARGET unless follow: false is given
    # explicitly - see apply_single_file_attributes for the apply side.
    private def follow_symlinks? : Bool
      true?(@params["follow"]?, true)
    end

    # Apply file attributes
    private def apply_file_attributes(path : String, recursive : Bool = false) : Nil
      apply_single_file_attributes(path)
      return unless recursive
      walk_apply_attributes(path)
    end

    private def walk_apply_attributes(dir : String) : Nil
      walk_apply_attributes(dir, Set(String).new)
    end

    private def walk_apply_attributes(dir : String, seen_targets : Set(String)) : Nil
      Dir.each_child(dir) do |child|
        child_path = File.join(dir, child)
        # Recursion entries are applied with lchown semantics (follow: false)
        # for the same reason the changed-check reads them with lstat: Ansible
        # swaps each walked entry's path into the top-level file_args without
        # re-resolving it through load_file_common_arguments, so a symlink
        # entry gets the LINK ITSELF chowned, not its target (issue #432).
        apply_single_file_attributes(child_path, follow: false)
        info = File.info?(child_path, follow_symlinks: false)
        next unless info
        if info.symlink?
          apply_symlink_target_attributes(dir, child, seen_targets) if follow_symlinks?
        elsif info.directory?
          walk_apply_attributes(child_path, seen_targets)
        end
      end
    rescue File::Error
      # Permission denied, etc. - skip this directory rather than
      # failing the whole task (matches the previous shell implementation
      # not checking chown -R/chmod -R's exit code either).
    end

    # Apply-side twin of symlink_target_needs_update? - the follow: true half
    # of a walked symlink entry: chown the readlink target (recursing into it
    # when it is a directory), guarded against symlinked cycles by the same
    # shared visited-inode set the check uses.
    private def apply_symlink_target_attributes(dir : String, child : String, seen_targets : Set(String)) : Nil
      target = link_target_path(dir, child)
      return unless target
      target_stat = lstat(target)
      return unless target_stat
      target_key = "#{target_stat.st_dev}:#{target_stat.st_ino}"
      return if seen_targets.includes?(target_key)
      seen_targets << target_key
      apply_single_file_attributes(target, follow: false)
      walk_apply_attributes(target, seen_targets) if (target_stat.st_mode & LibC::S_IFMT) == LibC::S_IFDIR
    end

    private def apply_single_file_attributes(path : String, follow : Bool? = nil) : Nil
      # SELinux context runs FIRST, matching the order of Ansible's
      # set_fs_attributes_if_different (set_context_if_different ->
      # owner -> group -> mode -> attributes).
      apply_secontext(path)

      # Recursion entries pass follow: false explicitly (see
      # walk_apply_attributes): basic.py's per-entry setters lstat/lchown the
      # entry itself, symlink or not.
      follow = follow_symlinks? if follow.nil?
      # A requested owner:/group: that doesn't resolve to a real system
      # user/group must FAIL the task - Ansible's own file module
      # raises "chown failed: failed to look up user/group <name>"
      # immediately (before ever attempting the chown syscall). Real bug
      # found benchmarking robertdebock.openbao_agent on Rocky 9.6 (round
      # 162): `owner: openbao` on a directory-creation task, before any
      # earlier task in the role creates that system user -
      # ansible-playbook correctly fails there; this previously left uid
      # at its -1 sentinel (never set, never looked at again) and simply
      # never called File.chown for the owner at all, silently leaving
      # the directory root:root and reporting success.
      # owner:/group: accept EITHER a name (the common case, looked up
      # above) OR a Ansible-tolerated raw numeric uid/gid string
      # (`group: "0"` - buluma.maven's own "Create Maven installation
      # directory" task, Ansible resolves this directly to gid 0
      # rather than treating it as a name lookup at all). Only falls
      # back to the numeric form when the name lookup genuinely finds
      # nothing AND the string is purely digits - a role using a real
      # group NAME that happens to not exist still raises exactly as
      # before. Found live benchmarking buluma.maven (round 165): the
      # owner:/group: strict-lookup-failure fix from round162 (0.9.519)
      # only tried a name lookup, so `group: "0"` (a real, common,
      # numeric-ID idiom) always raised "failed to look up group 0"
      # even though the id itself is perfectly valid.
      # Owner chown runs BEFORE the group is ever resolved: basic.py's
      # set_fs_attributes_if_different calls set_owner_if_different to
      # completion (chown included) before set_group_if_different even
      # looks the group name up, so a task with a resolvable owner and a
      # group name the host can't resolve fails with the chown ALREADY
      # applied on disk - fail_json's exit-time add_path_info then
      # reports the new owner (issue #1166, basserselim.upstart
      # "create pid directory", owner: nobody, group: nogroup on a host
      # without nogroup: real reports owner nobody/uid 65534; resolving
      # both names up front left the path root-owned and the failure
      # reported the pre-chown root/uid 0).
      if owner = requested_attr("owner")
        uid = resolve_uid(owner)
        # basic.py's set_owner_if_different only reaches os.lchown when
        # the file's current uid differs from the resolved one, and
        # set_group_if_different mirrors that for the gid. Beyond the
        # pointless syscalls, an unconditional chown FAILS on a
        # read-only filesystem even when the ownership already matches -
        # exactly how thomaslorentsen.ssh-client's "set permissions for
        # authorised keys" diverged: real skipped the chown on the
        # already root-owned file and died in the mode step instead
        # (issue #2237, cold and warm).
        if current_uid(path, follow) != uid
          begin
            File.chown(path, uid: uid, gid: -1, follow_symlinks: follow)
          rescue ex : File::Error
            raise AttributeSyscallError.new(FileAttrs::Attr::Owner, path, follow, ex)
          end
        end
      end

      if group = requested_attr("group")
        gid = resolve_gid(group)
        if current_gid(path, follow) != gid
          begin
            File.chown(path, uid: -1, gid: gid, follow_symlinks: follow)
          rescue ex : File::Error
            # Attr::Group, not Owner: a refused chgrp reports "chgrp
            # failed" with NO errno text, unlike the chown above (issue
            # #2343, elan.monitoring_promtail's `group: adm` on /var/log).
            raise AttributeSyscallError.new(FileAttrs::Attr::Group, path, follow, ex)
          end
        end
      end

      # Crystal's File.chown defaults `follow_symlinks: false`, which is
      # lchown(2) - changes the symlink's own owner/group, not the
      # target's. Ansible's follow: default is true for every state, so
      # unless follow: false is given explicitly the chown must follow
      # the symlink to change the target. File.chmod is unaffected - the
      # Crystal stdlib's File.chmod always follows (matches the Linux
      # chmod(2) default), so the mode apply was already correct on the
      # target.
      # Real bug found benchmarking devsec.hardening.mysql_hardening
      # in round 24 role 2: the `Protect my.cnf` task (owner: root,
      # group: mysql, follow: true, path: /etc/mysql/my.cnf symlink to
      # .../mariadb.cnf) used lchown, leaving /etc/mysql/mariadb.cnf at
      # root:root with the symlink itself group-changed to mysql -
      # downstream comparisons via the unfixed lstat read path then
      # always reported changed on warm rerun. With follow_symlinks
      # passed through here, the chown now reaches the target.
      # A chown SYSCALL failure (e.g. not running as root/owner) is
      # re-raised as AttributeSyscallError: Ansible's file module fails
      # the task with the bare "chown failed" msg plus the OSError in
      # the display-only `exception` key (basic.py's
      # set_owner_if_different/set_group_if_different), with the result's
      # path/stat fields naming the RESOLVED TARGET when the dest is a
      # symlink and follow: is true - Ansible follows the dest before the
      # chown, so the error and the stat block both come from the target
      # (issue #603). The owner:/group: LOOKUP failures above are
      # Ansible-equivalent task failures too and must also propagate
      # past this method; the swallowing rescues belong only to
      # walk_apply_attributes and the recursive changed-check.
      # set_mode_if_different compares the current bits BEFORE calling
      # chmod, so an already-correct mode never reaches the syscall; and
      # a chmod OSError is mostly RE-RAISED by basic.py, which kills the
      # module with an uncaught exception rather than a "chmod failed"
      # fail_json - the split is in #chmod_error_ignored? (issue #2237).

      if mode = @params["mode"]?
        if mode_apply_needed?(path, mode, follow)
          begin
            apply_mode(path, mode)
          rescue ex : File::Error
            unless chmod_error_ignored?(path, follow, ex)
              raise AttributeSyscallCrash.new(oserror_repr(path, ex))
            end
          end
        end
      end

      apply_attr(path)
    end

    # attr:/attributes: (chattr flags, Ansible's `attributes` param
    # and its `attr` alias). Parsed into the leading operator ('+'/'-',
    # defaulting to '=' when bare) plus the flag letters themselves -
    # Ansible's set_attributes_if_different in
    # the Ansible module does exactly this split before comparing.
    private def attr_args : {Char, String}?
      raw = @params["attr"]? || @params["attributes"]?
      return nil unless raw
      raw = raw.strip
      return nil if raw.empty?
      if raw[0] == '-' || raw[0] == '+'
        {raw[0], raw[1..]}
      else
        {'=', raw}
      end
    end

    # The file's current chattr flags as Ansible reads them:
    # `lsattr -d <path>` output's first whitespace field with the
    # dash-padding stripped (e.g. "--------------e-------" -> "e").
    # Ansible (get_file_attributes) treats an lsattr failure
    # (missing binary, unsupported filesystem like tmpfs) as empty flags
    # rather than an error - the chattr call itself is what surfaces
    # those as task failures later, not the read.
    private def current_attr_flags(path : String) : String
      result = remote_exec("lsattr -d #{shell_single_quote(path)}")
      return "" unless result[:exit_code] == 0
      fields = result[:stdout].strip.split
      return "" if fields.empty?
      fields[0].delete('-').strip
    end

    # Whether the attr:/attributes: param reports changed, mirroring
    # Ansible's set_attributes_if_different exactly: changed when the
    # current lsattr flag string differs from the requested flag letters
    # OR the request is '-'-prefixed - in which case chattr is re-run and
    # changed reported UNCONDITIONALLY, even when the flag being removed
    # isn't actually set. That makes Ansible's `attr: -i` never
    # converge (ansible/ansible#33745), and its `+i`/`i` form report
    # changed whenever OTHER flags coexist (ext4's always-on extents `e`
    # makes "ie" != "i"; ansible/ansible#48839). Krikri previously
    # ignored the param entirely (reporting changed=0 forever), which is
    # UNDER-reporting changed vs Ansible - found on the
    # l3d.resolvconf warm-idempotency round: Ansible's
    # "Resolv.conf is ino longer immutable." task (file: attr: '-i')
    # reports changed on every run; krikri reported ok.
    private def attr_changed?(path : String) : Bool
      parsed = attr_args
      return false unless parsed
      mod, flags = parsed
      return false if flags.empty?
      return false unless chattr_binary
      current_attr_flags(path) != flags || mod == '-'
    end

    # Applies the attr:/attributes: param via the real chattr binary and
    # fails the task (like Ansible's fail_json(msg='chattr failed'))
    # when chattr exits nonzero or writes to stderr - the cold-run form
    # of the same l3d.resolvconf scenario, where chattr on a
    # systemd-resolved-managed /etc/resolv.conf symlink target on tmpfs
    # fails with "Operation not supported while reading flags". A host
    # without chattr reports ok instead (see BasePlugin#chattr_binary).
    private def apply_attr(path : String) : Nil
      parsed = attr_args
      return unless parsed
      mod, flags = parsed
      return if flags.empty?
      return unless current_attr_flags(path) != flags || mod == '-'
      chattr = chattr_binary || return

      result = remote_exec("#{shell_single_quote(chattr)} #{mod}#{flags} #{shell_single_quote(path)}")
      if result[:exit_code] != 0 || !result[:stderr].strip.empty?
        raise "chattr failed - Error while setting attributes: #{result[:stdout]}#{result[:stderr]}"
      end
    end

    # SELinux context (seuser:/serole:/setype:/selevel:): the parsing,
    # merging and chcon live in BasePlugin's shared helpers so copy/
    # template/stat read and write the same context shape. Here only the
    # apply wrapper remains, failing the task the way Ansible's
    # set_context_if_different does on the raising lsetfilecon path -
    # the full 'invalid selinux context: <err>' shape built by
    # selinux_context_failure, carried up on SelinuxContextError because
    # the failure surfaces inside attribute-walking call chains that
    # compose their own results (issue #913).
    private def apply_secontext(path : String) : Nil
      pending = pending_secontext_change(path) || return
      current, desired = pending
      return unless err = set_selinux_context(path, desired)
      raise SelinuxContextError.new(selinux_context_failure(path, err, current, desired, secontext_input_was))
    end

    # The result the controller synthesizes for an uncaught module
    # exception: the "Task failed: Module failed: " brief IS the message
    # (see ResultDisplay#task_error_chain) and there is no module result to
    # merge a path/stat block into, unlike every fail_json path - the wire
    # dump is just changed plus msg (issue #2237).
    private def attribute_crash_result(detail : String) : PluginResult
      PluginResult.module_crash(detail, include_detail: false)
    end

    # Python's str(OSError) shape for a failed file syscall on *path*:
    # "[Errno 2] No such file or directory: b'<path>'" - errno text from
    # strerror(3), path in Python bytes repr (Ansible hands the file
    # module's paths around as bytes, so every OSError it surfaces carries
    # the b'' prefix). Used by the touch failure path and the chmod
    # syscall-crash shape; the formatter itself is the one shared with
    # every other plugin applying file-common attributes.
    private def oserror_repr(path : String, ex : File::Error) : String
      FileAttrs.os_error_text(ex, path)
    end

    # The exception-free sibling of oserror_repr, for failure paths that
    # must reproduce Python's OSError string without an actually raised
    # File::Error - the empty-path aborts in execute fail before any
    # syscall ever runs, and an lstat errno get_state would have raised
    # on arrives here as a bare number (stat_crash_result).
    private def oserror_text(errno : Int32 | UInt16 | UInt32, path : String) : String
      FileAttrs.os_error_text(errno, path)
    end

    # file.py's fail_json(msg=f"Error while linking: {to_native(e)}",
    # path=path), shared by ensure_symlink and ensure_hardlink. The OSError
    # it formats carries Python's b'' repr of TWO names - src first, then
    # the dest path - and the failed result holds no stderr key (the raw
    # strerror text lives only inside msg).
    private def link_creation_failure(path : String, src : String, ex : File::Error) : PluginResult
      errno = ex.os_error.try(&.value)
      detail = errno ? "#{oserror_text(errno, src)} -> b'#{path}'" : (ex.message || "OSError")
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Error while linking: #{detail}",
        path: path
      )
    end

    # ensure_symlink's atomic-replacement failure ("Error while replacing:
    # <OSError>" - the temp link's own pair, unlike the create path's
    # "Error while linking").
    private def link_replacement_failure(temporary : String, path : String, src : String, ex : File::Error) : PluginResult
      errno = ex.os_error.try(&.value)
      detail = errno ? "#{oserror_text(errno, src)} -> b'#{temporary}'" : (ex.message || "OSError")
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Error while replacing: #{detail}",
        path: path
      )
    end

    # Ansible's check mode still resolves owner:/group: through
    # getpwnam/getgrnam (getpwuid/getgrgid for a raw numeric id) and warns
    # that the name is unknown (a role may create the user later in the
    # real play) - file.py's check_owner_exists/check_group_exists, which
    # main() runs for EVERY state but absent, on successes and failures
    # alike. A name and a numeric id get their own text ("user <name>" vs
    # "user with uid <id>"), and an explicit "" is falsy in Python so it
    # warns nothing at all (it still fails the real lookup below - see
    # resolve_uid).
    private def attach_unknown_owner_group_warnings(result : PluginResult) : Nil
      return unless @check_mode
      return if (@params["state"]? || "") == "absent"
      warnings = [] of JSON::Any
      if owner = requested_attr("owner")
        if text = unknown_owner_warning(owner)
          warnings << JSON::Any.new(text)
        end
      end
      if group = requested_attr("group")
        if text = unknown_group_warning(group)
          warnings << JSON::Any.new(text)
        end
      end
      result.extra["warnings"] = JSON::Any.new(warnings) unless warnings.empty?
    end

    # The lookup half of Ansible's basic.py set_owner_if_different/
    # set_group_if_different, which run even in check mode and FAIL the
    # task whenever the target path EXISTS - their
    # check_file_absent_if_check_mode only short-circuits the lookup for
    # paths that don't exist yet (a real run would create those; a check
    # run only pretends to). Issue #1041 (cogini.elixir-release "Create
    # deploy dirs"): the deploy user is created earlier in the real play,
    # so check mode over the dirs a real run already left behind must fail
    # "chown failed: failed to look up user deploy" exactly like the real
    # run does - the old changed: true verdict let the play run on through
    # every later task ansible never reaches.
    private def check_mode_owner_group_lookup!(path : String) : Nil
      return unless @check_mode && File.exists?(path)
      if owner = requested_attr("owner")
        resolve_uid(owner)
      end
      if group = requested_attr("group")
        resolve_gid(group)
      end
    end

    private def resolve_uid(owner : String) : Int32
      if user = System::User.find_by?(name: owner)
        user.id.to_i
      elsif uid = nss_user_uid(owner)
        uid
      elsif owner.matches?(/\A\d+\z/)
        owner.to_i
      else
        raise FileAttrs.lookup_msg(FileAttrs::Attr::Owner, owner)
      end
    end

    private def resolve_gid(group : String) : Int32
      if grp = System::Group.find_by?(name: group)
        grp.id.to_i
      elsif gid = nss_group_gid(group)
        gid
      elsif group.matches?(/\A\d+\z/)
        group.to_i
      else
        # "chgrp failed", not "chown failed" - Ansible's basic.py
        # set_group_if_different (basic.py:830) fails with exactly this
        # string, verified live against ansible-core 2.19.11 (a
        # nonexistent name AND an explicit empty group: "" both produce
        # "chgrp failed: failed to look up group <name>").
        raise FileAttrs.lookup_msg(FileAttrs::Attr::Group, group)
      end
    end

    # The compare halves of basic.py's set_owner_if_different /
    # set_group_if_different / set_mode_if_different, all of which read the
    # current state before touching it. They stat the RESOLVED target when
    # follow: is true (load_file_common_arguments realpaths the dest first,
    # so the setters' own os.lstat then sees the target) and the entry
    # itself otherwise.
    private def current_uid(path : String, follow : Bool) : Int32?
      (follow ? stat_follow(path) : lstat(path)).try { |stat| stat.st_uid.to_i }
    end

    private def current_gid(path : String, follow : Bool) : Int32?
      (follow ? stat_follow(path) : lstat(path)).try { |stat| stat.st_gid.to_i }
    end

    # A symbolic mode compares unequal to the int bits in basic.py's
    # set_mode_if_different, so real always chmods one; only a numeric
    # mode can already match and skip the syscall.
    private def mode_apply_needed?(path : String, mode : String, follow : Bool) : Bool
      # basic.py chmods a symlink path following to its target and then
      # RESTORES the target's previous mode (basic.py:899-912), so applying
      # the mode here would leave the target changed where real leaves it
      # alone - the same round29955127 shape: a recursed symlink entry in a
      # tree that also holds a genuinely stale file.
      return false if !follow && File.symlink?(path)
      numeric = parse_numeric_mode(mode)
      return true unless numeric
      current = follow ? stat_follow(path) : lstat(path)
      return true unless current
      (current.st_mode.to_i & 0o7777) != numeric
    end

    # basic.py's set_mode_if_different swallows the chmod OSErrors it
    # cannot act on: EACCES/EPERM/EROFS while the path is a SYMLINK (the
    # bits there belong to the target) and ENOENT/ELOOP for a broken link.
    # Anything else is re-raised and kills the module. The symlink half
    # needs follow: false - with follow: true, load_file_common_arguments
    # already realpathed the dest, so the setter's own os.path.islink()
    # sees the target and never takes that branch.
    private def chmod_error_ignored?(path : String, follow : Bool, ex : File::Error) : Bool
      errno = ex.os_error
      return false unless errno
      return true if errno.in?(Errno::ENOENT, Errno::ELOOP)
      !follow && File.symlink?(path) && errno.in?(Errno::EACCES, Errno::EPERM, Errno::EROFS)
    end

    private def apply_mode(path : String, mode : String) : Nil
      if numeric = parse_numeric_mode(mode)
        File.chmod(path, numeric)
      else
        # Symbolic mode (e.g. "u+x", "go-w") - see the class doc comment.
        validate_symbolic_mode(mode)
        if copy_syntax_mode?(mode)
          remote_exec("chmod #{shell_single_quote(mode)} #{shell_single_quote(path)}")
        else
          # Ansible's '=' clears the named class's special bit, GNU chmod
          # does not, so delegating to chmod(1) would leave the bit set
          # and the task would never converge with what detection
          # expects; compute and apply the target in-process exactly the
          # way the numeric branch does.
          current = stat_follow(path)
          unless current
            raise File::NotFoundError.new("chmod failed: file not found: #{path}", file: path)
          end
          File.chmod(path, resolve_symbolic_mode(current.st_mode.to_i32, mode) & 0o7777)
        end
      end
    end

    # Copy syntax (`g+u`) has no in-process equivalent, so it still goes
    # through chmod(1), which implements it.
    private def copy_syntax_mode?(mode : String) : Bool
      mode.split(',').any? do |raw_clause|
        clause = raw_clause.strip
        perms = clause.split(/[+\-=]/, 2)[1]?
        !!perms.try(&.matches?(/[ugo]/))
      end
    end

    private def parse_numeric_mode(mode : String) : Int32?
      return nil unless mode =~ /\A0?[0-7]{3,4}\z/
      mode.to_i(8)
    end

    # file.py's update_timestamp_for_file for one path, reporting whether it
    # changed anything: an unset axis ("preserve", the default for every
    # state but touch) keeps its current value, "now" reads the clock, and a
    # specific value is strptime'd in local time. Both axes go to one
    # os.utime, and a check-mode run computes the same verdict without it.
    # "now"/"preserve" are matched EXACTLY (get_timestamp_for_time's own
    # comparisons), so "NOW" is a format failure, not a keyword.
    private def update_times(path : String, default_now : Bool = false) : Bool
      mtime = timestamp_setting(@params["modification_time"]?, modification_time_format, default_now)
      atime = timestamp_setting(@params["access_time"]?, access_time_format, default_now)
      return false if mtime.nil? && atime.nil?

      current = stat(path)
      return false unless current
      previous_mtime = Krikri.stat_mtime_f(current)
      previous_atime = Krikri.stat_atime_f(current)

      # 'now' on both axes is the Sentinel pair: real relies on
      # utime(path, None) there and reports changed unconditionally.
      if timestamp_now?(mtime) && timestamp_now?(atime)
        File.utime(Time.utc, Time.utc, path) unless @check_mode
        return true
      end

      new_mtime = resolved_timestamp(mtime, previous_mtime)
      new_atime = resolved_timestamp(atime, previous_atime)
      return false if new_mtime == previous_mtime && new_atime == previous_atime

      File.utime(unix_time(new_atime), unix_time(new_mtime), path) unless @check_mode
      true
    rescue File::Error
      false
    end

    # get_timestamp_for_time's three answers: nil for "preserve", the :now
    # sentinel, or the parsed value. An unset param is "now" for state=touch
    # and "preserve" for every other state
    # (keep_backward_compatibility_on_timestamps).
    private def timestamp_setting(param : String?, format : String, default_now : Bool) : Time | Symbol | Nil
      case param
      when nil
        default_now ? NOW_TIMESTAMP : nil
      when "now"
        NOW_TIMESTAMP
      when "preserve"
        nil
      else
        parse_touch_timestamp(param, format)
      end
    end

    private NOW_TIMESTAMP = :now

    private def timestamp_now?(setting : Time | Symbol | Nil) : Bool
      setting.is_a?(Symbol)
    end

    private def resolved_timestamp(setting : Time | Symbol | Nil, previous : Float64) : Float64
      return previous if setting.nil?
      return Time.utc.to_unix_f if setting.is_a?(Symbol)
      setting.to_unix_f
    end

    private def unix_time(seconds : Float64) : Time
      Time.unix(seconds.to_i64) + (seconds - seconds.to_i64).seconds
    end

    # Every ensure_* handler in file.py parses BOTH timestamps before it
    # touches the filesystem - check mode and an absent path included - and
    # fails with a msg that carries no path (so no stat block).
    private def validate_timestamps! : Nil
      validate_timestamp(@params["modification_time"]?, modification_time_format)
      validate_timestamp(@params["access_time"]?, access_time_format)
    end

    private def validate_timestamp(param : String?, format : String) : Nil
      return if param.nil? || param == "now" || param == "preserve"
      parse_touch_timestamp(param, format)
    end

    private def stat(path : String) : LibC::Stat?
      s = uninitialized LibC::Stat
      result = LibC.stat(path, pointerof(s))
      result == 0 ? s : nil
    end

    # Ansible's access_time_format:/modification_time_format: defaults
    # (the same `touch -t`-shaped format this plugin hard-coded before
    # those params existed).
    private def default_touch_time_format : String
      "%Y%m%d%H%M.%S"
    end

    private def modification_time_format : String
      @params["modification_time_format"]?.try { |v| v.empty? ? default_touch_time_format : v } || default_touch_time_format
    end

    private def access_time_format : String
      @params["access_time_format"]?.try { |v| v.empty? ? default_touch_time_format : v } || default_touch_time_format
    end

    # Parses a timestamp using Ansible's access_time_format:/
    # modification_time_format: strftime/strptime grammar (Python's
    # time.strptime is what the Ansible module feeds both to - live-verified
    # against ansible-core 2.19.4, including a custom
    # `%Y-%m-%d %H:%M` format). Supports the directives real playbooks
    # actually use (%Y %y %m %d %H %I %M %S %p %j %b %B %a %A %%), with
    # Python strptime's own field defaults for anything the format
    # doesn't cover (year 1900, month/day 1, times 0). A value that
    # doesn't match its format fails the task, mirroring the real
    # module's fail_json("Error while obtaining timestamp for time ...")
    # raised out of get_timestamp_for_time.
    private def parse_touch_timestamp(value : String, format : String) : Time
      fields = {} of String => String
      match = value.match(touch_timestamp_regex(value, format, fields))
      # Python strptime's own wording quotes both strings in single
      # quotes (repr of str, not Crystal's double-quoted inspect).
      raise timestamp_format_error(value, format, "time data '#{value}' does not match format '#{format}'") unless match

      captured = 0
      fields.each_key do |key|
        fields[key] = match[captured + 1]
        captured += 1
      end

      assemble_touch_timestamp(value, format, fields)
    rescue ex : TimestampError
      raise ex
    rescue ex
      raise timestamp_format_error(value, format, ex.message || "invalid timestamp")
    end

    # Each directive's capture group appends to `fields` (insertion order
    # matches the capture order in the built regex) - the assembled
    # pattern is returned as a Regex.
    private def touch_timestamp_regex(value : String, format : String, fields : Hash(String, String)) : Regex
      pattern = String.build do |io|
        io << "\\A"
        pos = 0
        while pos < format.size
          char = format[pos]
          if char == '%' && pos + 1 < format.size
            directive = format[pos + 1]
            pair = regex_and_field(directive)
            if pair
              io << pair[0]
              fields[pair[1]] = ""
            elsif directive != '%'
              raise timestamp_format_error(value, format, "unsupported format directive %{#{directive}}")
            end
            pos += 2
          elsif char.whitespace?
            io << "\\s+"
            pos += 1
          else
            io << Regex.escape(char.to_s)
            pos += 1
          end
        end
        io << "\\z"
      end
      Regex.new(pattern)
    end

    private def regex_and_field(directive : Char) : {String, String}?
      TOUCH_TIMESTAMP_DIRECTIVES[directive]?
    end

    TOUCH_TIMESTAMP_DIRECTIVES = {
      'Y' => {"(\\d{4})", "year"},
      'y' => {"(\\d{2})", "year2"},
      'm' => {"(\\d{1,2})", "month"},
      'd' => {"(\\d{1,2})", "day"},
      'H' => {"(\\d{1,2})", "hour"},
      'I' => {"(\\d{1,2})", "hour12"},
      'M' => {"(\\d{1,2})", "minute"},
      'S' => {"(\\d{1,2})", "second"},
      'j' => {"(\\d{1,3})", "yday"},
      'p' => {"([AaPp][Mm])", "ampm"},
      'b' => {"(" + MONTH_NAMES.join("|") + ")", "month_name"},
      'B' => {"(" + FULL_MONTH_NAMES.join("|") + ")", "full_month_name"},
      'a' => {"(" + WEEKDAY_NAMES.join("|") + ")", "weekday"},
      'A' => {"(" + FULL_WEEKDAY_NAMES.join("|") + ")", "full_weekday"},
    }

    # Python strptime's own field defaults for anything the format
    # doesn't cover (year 1900, month/day 1, times 0).
    private def assemble_touch_timestamp(value : String, format : String, fields : Hash(String, String)) : Time
      year = fields["year"]?.try(&.to_i) || (year_from_two_digit(fields["year2"]?.try(&.to_i) || 0))
      day = fields["day"]?.try(&.to_i) || 1
      hour = fields["hour"]?.try(&.to_i) ||
             twelve_hour_value(fields["hour12"]?.try(&.to_i) || 0, fields["ampm"]?)
      minute = fields["minute"]?.try(&.to_i) || 0
      second = fields["second"]?.try(&.to_i) || 0

      # %j (day of year) replaces %m/%d when a format uses it.
      if yday = fields["yday"]?
        return Time.local(year, 1, 1) + (yday.to_i - 1).days + hour.hours + minute.minutes + second.seconds
      end

      Time.local(year, resolved_month(fields), day, hour, minute, second)
    end

    private def resolved_month(fields : Hash(String, String)) : Int32
      fields["month"]?.try(&.to_i) ||
        fields["month_name"]?.try { |name| MONTH_NAMES.index(name.downcase).try(&.+(1)) } ||
        fields["full_month_name"]?.try { |name| FULL_MONTH_NAMES.index(name.downcase).try(&.+(1)) } ||
        1
    end

    private def timestamp_format_error(value : String, format : String, detail : String) : TimestampError
      TimestampError.new("Error while obtaining timestamp for time #{value} using format #{format}: #{detail}")
    end

    private def year_from_two_digit(two_digit : Int32) : Int32
      # Python time.strptime's own %y mapping: 69-99 -> 19xx, 00-68 -> 20xx
      two_digit < 69 ? 2000 + two_digit : 1900 + two_digit
    end

    private def twelve_hour_value(hour12 : Int32, ampm : String?) : Int32
      return hour12 unless ampm
      lower = ampm.downcase
      return 0 if hour12 == 12 && lower == "am"
      return 12 if hour12 == 12 && lower == "pm"
      lower == "pm" ? hour12 + 12 : hour12
    end

    MONTH_NAMES        = %w[jan feb mar apr may jun jul aug sep oct nov dec]
    FULL_MONTH_NAMES   = %w[january february march april may june july august september october november december]
    WEEKDAY_NAMES      = %w[mon tue wed thu fri sat sun]
    FULL_WEEKDAY_NAMES = %w[monday tuesday wednesday thursday friday saturday sunday]

    private def lstat(path : String) : LibC::Stat?
      stat = uninitialized LibC::Stat
      result = LibC.lstat(path, pointerof(stat))
      result == 0 ? stat : nil
    end

    # Companion to lstat: stat() (not lstat()) - follows symlinks and
    # returns the target's metadata instead of the symlink's own. Used
    # by update_attributes_if_needed when the task has `follow: true`,
    # so a "set owner: group: on /etc/mysql/my.cnf" task reads the
    # target's actual owner/group (root:mysql) for the "is the file
    # already correct?" check, instead of the symlink's owner/group
    # (which is meaningless for ownership purposes - a symlink's
    # owner is whoever its creator was, not who's allowed to traverse
    # it). Real bug found benchmarking devsec.hardening.mysql_hardening
    # in round 24 role 2 (the `Protect my.cnf` task has follow: true
    # and path: /etc/mysql/my.cnf, a symlink to .../mariadb.cnf;
    # lstat returned the symlink's own group=mysql, which was set
    # by a previous run's lchown, while the actual target was still
    # root:root - so warm reruns never converged even after the
    # chown was fixed to follow symlinks, because the read path
    # was still lstat).
    private def stat_follow(path : String) : LibC::Stat?
      stat = uninitialized LibC::Stat
      result = LibC.stat(path, pointerof(stat))
      result == 0 ? stat : nil
    end

    private def try_readlink(path : String) : String?
      File.readlink(path)
    rescue File::Error
      nil
    end

    private def owner_name(uid : LibC::UidT) : String
      System::User.find_by?(id: uid.to_s).try(&.username) || nss_user_name(uid.to_s) || uid.to_s
    end

    private def group_name(gid : LibC::GidT) : String
      System::Group.find_by?(id: gid.to_s).try(&.name) || nss_group_name(gid.to_s) || gid.to_s
    end

    # file.py's get_state(): the path's own lstat type. Every state handler
    # that records a transition or branches on the previous type uses it -
    # execute_touch against the literal "touch" after.state (a touch on an
    # existing file always diffs the transition, even when no attribute
    # changes), ensure_directory against "directory", and ensure_absent for
    # the diff, the changed verdict and the rmtree-vs-unlink split.
    private def path_state(path : String) : String
      info = lstat(path)
      return "absent" unless info
      kind = info.st_mode & LibC::S_IFMT
      return "link" if kind == LibC::S_IFLNK
      return "directory" if kind == LibC::S_IFDIR
      return "hard" if info.st_nlink > 1
      "file"
    end

    # Ansible's execute_touch assigns the diff on every path that gets past
    # its check-mode-on-absent early return, so --diff carries the seeded
    # before/after pair even for a task whose only real change is the
    # implied state transition (the callback still prints it only for a
    # changed result).
    private def touch_diff(path : String, prev_state : String) : JSON::Any?
      return nil unless @diff_mode
      # execute_touch hands the setters file_args['path'], which
      # load_file_common_arguments resolved through a followed symlink - so
      # a touch of a link diffs its TARGET's mode/times against the link's
      # own path (issue #2554: before.mode was the link's 0777 instead of
      # the target's bits).
      diff = get_attribute_diff(path, prev_state, follow: follow_symlinks?)
      return nil unless diff

      info = follow_symlinks? ? stat_follow(path) : lstat(path)
      return diff unless info
      append_touch_time_diff(diff["before"].as_h, diff["after"].as_h, info)
      diff
    end

    # update_timestamp_for_file's diff half: one before/after pair per axis
    # whose value actually changes. For state=touch an ABSENT
    # modification_time:/access_time: means "now" (file.py's
    # keep_backward_compatibility_on_timestamps), and when BOTH axes are
    # "now" Ansible uses a single time.time() value for the pair - which is
    # why a plain touch prints identical mtime/atime numbers on the after
    # side (live-verified vs 2.21.6).
    private def append_touch_time_diff(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), info : LibC::Stat) : Nil
      previous_mtime = Krikri.stat_mtime_f(info)
      previous_atime = Krikri.stat_atime_f(info)
      mtime_param = @params["modification_time"]?
      atime_param = @params["access_time"]?

      if touch_time_now?(mtime_param) && touch_time_now?(atime_param)
        now = Time.utc.to_unix_f
        mtime = now
        atime = now
      else
        return if touch_time_preserved?(mtime_param) && touch_time_preserved?(atime_param)
        mtime = touch_diff_time(mtime_param, modification_time_format, previous_mtime)
        atime = touch_diff_time(atime_param, access_time_format, previous_atime)
        return if mtime == previous_mtime && atime == previous_atime
      end

      if mtime != previous_mtime
        before["mtime"] = JSON::Any.new(previous_mtime)
        after["mtime"] = JSON::Any.new(mtime)
      end
      if atime != previous_atime
        before["atime"] = JSON::Any.new(previous_atime)
        after["atime"] = JSON::Any.new(atime)
      end
    end

    private def touch_time_now?(param : String?) : Bool
      param.nil? || param == "now"
    end

    private def touch_time_preserved?(param : String?) : Bool
      param == "preserve"
    end

    # A single axis' diff value the way update_timestamp_for_file resolves
    # it: "preserve" keeps the current value, "now" reads the clock, and a
    # specific timestamp is strptime'd in local time (Python's
    # time.mktime, which parse_touch_timestamp already mirrors).
    private def touch_diff_time(param : String?, format : String, previous : Float64) : Float64
      return previous if param == "preserve"
      return Time.utc.to_unix_f if param.nil? || param == "now"
      parse_touch_timestamp(param, format).to_unix_f
    end

    # Generate attribute diff for an existing path. Ansible's shape comes
    # from two places: file.py's initial_diff() seeds before/after with
    # {"path": ...} unconditionally (every state handler builds its diff
    # that way), and basic.py's set_*_if_different setters each add their
    # own before/after entry ONLY when that attribute actually differs -
    # a requested-but-already-correct owner:/group: contributes no lines
    # (verified live vs 2.19.11: `mode: "0640" owner: <current user>`
    # diffs just the mode, no owner/group lines). The setter entries are
    # also the raw numeric uid/gid, never the resolved name:
    # diff['before']['owner'] = orig_uid (an int) in
    # set_owner_if_different/set_group_if_different.
    private def get_attribute_diff(path : String, prev_state : String? = nil, new_state : String = "touch", follow : Bool = false, skip_mode : Bool = false) : JSON::Any?
      return nil unless @diff_mode
      # basic.py reads a followed symlink's target here (load_file_common_arguments
      # resolved file_args['path']), while the seeded path stays the task's own.
      info = follow ? stat_follow(path) : lstat(path)
      # initial_diff() seeds the pair before anything is stat'ed, so a
      # requested transition still diffs when the (followed) target is
      # missing - only a caller with neither a transition nor a stat gets
      # nothing.
      return nil unless info || prev_state

      # path first, then the secontext entry when a context change is
      # pending (basic.py's set_context_if_different runs before owner/
      # group/mode/attributes, live-verified vs 2.21.6 on a Rocky 9 guest:
      # `secontext` arrives as a 4-string list on an MLS policy).
      skeleton = attribute_diff_skeleton(path)
      before = skeleton[:before]
      after = skeleton[:after]

      # initial_diff() records the transition whenever the requested state
      # differs from prev_state: touch never matches an existing path's
      # get_state(), and a directory created in this same run transitions
      # from whatever the path was before to "directory".
      if prev_state
        before["state"] = JSON::Any.new(prev_state)
        after["state"] = JSON::Any.new(new_state)
      end

      append_attribute_diff_entries(before, after, info, path, skip_mode) if info
      generate_attribute_diff(before, after)
    end

    # basic.py's attribute setters as diff entries, in their own run order:
    # one before/after pair per attribute that actually differs. Shared by
    # get_attribute_diff and state=hard's diff, which seeds its own
    # path/state/src entries first (file.py runs initial_diff before any
    # setter, so the setters' entries always land after those) and reads
    # the stat through a followed link, like load_file_common_arguments.
    private def append_attribute_diff_entries(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), info : LibC::Stat, path : String, skip_mode : Bool = false) : Nil
      # Get current owner
      if owner = requested_attr("owner")
        if owner_changed?(info.st_uid, owner)
          before["owner"] = JSON::Any.new(info.st_uid.to_i64)
          after["owner"] = JSON::Any.new(resolve_uid(owner).to_i64)
        end
      end

      # Get current group
      if group = requested_attr("group")
        if group_changed?(info.st_gid, group)
          before["group"] = JSON::Any.new(info.st_gid.to_i64)
          after["group"] = JSON::Any.new(resolve_gid(group).to_i64)
        end
      end

      # Get current mode - Ansible formats both sides with Python's
      # '0%03o' (basic.py set_mode_if_different): a literal leading "0"
      # over a >=3-digit octal of the S_IMODE bits, so 0o664 -> "0664"
      # and a setuid 0o4755 -> "04755". The after side is the RESOLVED
      # target (octal strings parsed with int(mode, 8), symbolic modes
      # computed against the current stat), not the task's raw string -
      # a task `mode: "640"` diffs against "0640".
      if mode = @params["mode"]?
        if mode_param_changed?(info.st_mode.to_i32, mode, skip_mode: skip_mode)
          current_bits = info.st_mode.to_i32 & 0o7777
          target_bits = mode =~ /^0?\d+$/ ? mode.to_i(8) : resolve_symbolic_mode(current_bits, mode)
          before["mode"] = JSON::Any.new("0#{current_bits.to_s(8).rjust(3, '0')}")
          after["mode"] = JSON::Any.new("0#{target_bits.to_s(8).rjust(3, '0')}")
        end
      end

      append_attr_diff(before, after, path)
    end

    # attr:/attributes: - Ansible's set_attributes_if_different records
    # the file's CURRENT chattr flags and the RAW requested value,
    # operator included (`attributes: "+i"` diffs an after of "+i", not
    # the resolved "ie"), live-verified vs 2.21.6 on a real ext4 guest.
    private def append_attr_diff(before : Hash(String, JSON::Any), after : Hash(String, JSON::Any), path : String) : Nil
      parsed = attr_args || return
      mod, flags = parsed
      return unless attr_changed?(path)

      before["attributes"] = JSON::Any.new(current_attr_flags(path))
      after["attributes"] = JSON::Any.new(mod == '=' ? flags : "#{mod}#{flags}")
    end

    @last_error : String? = nil
    @file_warnings : Array(String)? = nil
    # Set by handle_touch when it created the target and the attribute apply
    # then failed; execute removes it after the failure result (and its stat
    # block) has been built - see handle_touch.
    @created_touch_path : String? = nil
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::FilePlugin.new(config)
plugin.run
