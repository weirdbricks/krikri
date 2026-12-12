module Krikri
  module PluginHelpers
    # AnsibleModule.set_fs_attributes_if_different (basic.py) and
    # the add_path_info its result passes through - the shared protocol
    # layer behind `add_file_common_args`, for the plugins that hand-roll
    # their owner:/group:/mode: application instead of going through the
    # copy/lineinfile file-* helpers.
    #
    # Own one implementation of all three details, which are easy to get
    # subtly wrong per-plugin:
    #
    # - ORDER. basic.py applies secontext, then owner, then group, then
    #   mode, then attributes. Owner before group matters: a task with
    #   both a rejected chown and a rejected chgrp reports the CHOWN one.
    # - FAILURE SHAPE. An unresolvable owner:/group: name fails with
    #   "chown failed: failed to look up user X" / "chgrp failed: failed
    #   to look up group X" (base_plugin's OwnerLookupFailure already
    #   raises exactly those, and its run_and_capture rescue surfaces
    #   them verbatim). A rejected chown syscall fails with the bare
    #   "chown failed" in the fatal msg and the OSError's own text
    #   appended in the [ERROR] block - Ansible's
    #   `fail_json(path=..., msg='chown failed', exception=ex)` pair.
    #   chgrp carries no detail at all (`fail_json(msg='chgrp failed')`).
    #   A rejected chmod is only a warning: set_mode_if_different logs it
    #   and carries on.
    # - WHEN. The walk runs at module-exit on an UNCHANGED result too, so
    #   an owner:/group:/mode: that drifted from the file is itself a
    #   change, and an existing path's stat fields (uid/gid/owner/group/
    #   mode/state/size) ride along on the result either way.
    #
    # Live-verified against ansible-core 2.19.11 for ini_file (kpg32
    # seed 32) and htpasswd.
    module FileAttrs
      # Which file-common setter failed. Besides the verb, the two setters
      # do NOT share a failure shape: basic.py's set_owner_if_different
      # calls fail_json(msg='chown failed', exception=ex), so the errno
      # text reaches the [ERROR] block, while set_group_if_different calls
      # fail_json(msg='chgrp failed') and throws the OSError away
      # (live-verified against ansible-core 2.21.6, issue #2343: a
      # `file: path=/var/log group=adm recurse=true` task run without
      # privileges prints "chgrp failed" alone). Every krikri emitter of
      # these two messages reads them from here, so the asymmetry can only
      # be regressed in one place.
      enum Attr
        Owner
        Group
      end

      LOOKUP_FAILURE    = /\A(?:chown failed: failed to look up user|chgrp failed: failed to look up group) (.+)\z/
      TASK_FAILED_BRIEF = /\ATask failed: Module failed: /

      # The fatal msg of a refused chown/chgrp syscall.
      def self.syscall_msg(attr : Attr) : String
        attr.owner? ? "chown failed" : "chgrp failed"
      end

      # The fatal msg of a failed owner:/group: NAME lookup - basic.py's
      # own wording, which says "user"/"group" and keeps the trailing
      # space of an empty name.
      def self.lookup_msg(attr : Attr, name : String) : String
        attr.owner? ? "chown failed: failed to look up user #{name}" : "chgrp failed: failed to look up group #{name}"
      end

      # The exception text a refused syscall hands over - str(OSError), or
      # nil when Ansible passes no exception at all: fail_json's
      # exception= key is display-only past the fatal line, and the
      # "<msg>: <exception>" join is the renderer's job.
      def self.syscall_exception(attr : Attr, path : String, ex : File::Error) : String?
        return nil if attr.group?
        os_error_text(ex, path)
      end

      # The whole [ERROR]-block text, for the emitters that hand the
      # renderer one finished string rather than a msg/exception pair.
      def self.syscall_block_text(attr : Attr, path : String, ex : File::Error) : String
        exception = syscall_exception(attr, path, ex)
        exception ? "#{syscall_msg(attr)}: #{exception}" : syscall_msg(attr)
      end

      # Whether an already-rendered failure msg is one of these two
      # setters' syscall failures (the errno detail may follow, and the
      # executor may have prefixed its "Task failed: Module failed: " brief).
      def self.syscall_failure?(msg : String) : Bool
        stripped = msg.sub(TASK_FAILED_BRIEF, "")
        stripped.starts_with?("chown failed") || stripped.starts_with?("chgrp failed")
      end

      # The owner:/group: name a lookup failure names, nil when msg is not
      # one of those failures.
      def self.lookup_failure_name(msg : String) : String?
        msg.sub(TASK_FAILED_BRIEF, "").match(LOOKUP_FAILURE).try &.[1]
      end

      def self.lookup_failure?(msg : String) : Bool
        !lookup_failure_name(msg).nil?
      end

      # Formats the Errno the way Python's str(OSError) does over a
      # BYTES path - the b'...' repr included, since that is literally
      # what Ansible's os.lchown(b_path, ...) raises with.
      def self.os_error_text(ex : File::Error, path : String) : String
        errno = ex.os_error.try(&.value)
        return ex.message || "OSError" unless errno
        strerror = ex.os_error.try(&.message) || "Unknown error"
        "[Errno #{errno}] #{strerror}: b'#{path}'"
      end

      # The same str(OSError) from the errno alone, for the emitters that
      # reproduce an OSError text real ansible produced without krikri
      # raising one (a probe that answers an errno, not an exception) -
      # Python's str() does not depend on how the errno was learned.
      def self.os_error_text(errno : Int32 | UInt16 | UInt32, path : String) : String
        "[Errno #{errno}] #{String.new(LibC.strerror(errno))}: b'#{path}'"
      end

      # Returns {changed, failure}: failure a failed PluginResult when an
      # owner:/group: could not be applied, nil otherwise.
      def apply_file_attrs(path : String, check_mode : Bool) : {Bool, PluginResult?}
        return {false, nil} if check_mode || !File.exists?(path)

        changed = false

        if owner = @params["owner"]?
          owner_changed, failure = apply_named_attr(path, Attr::Owner, owner, before_uid(path))
          return {false, failure} if failure
          changed = changed || owner_changed
        end

        if group = @params["group"]?
          group_changed, failure = apply_named_attr(path, Attr::Group, group, before_gid(path))
          return {false, failure} if failure
          changed = changed || group_changed
        end

        if mode = @params["mode"]?
          # A symbolic mode has no value to compare against, so real
          # chmods it unconditionally - but set_mode_if_different only
          # reports changed when the octal form actually differs.
          if numeric = parse_mode(mode)
            if before_mode(path) != numeric
              chmod(path, mode)
              changed = true
            end
          else
            chmod(path, mode)
          end
        end

        {changed, nil}
      end

      # One owner:/group: value against the path's current id, basic.py's
      # set_owner_if_different/set_group_if_different pair. The lookup
      # fails the task with fail_json(path=..., msg=...), whose
      # add_path_info grafts the stat block onto the result (issue #2546:
      # ini_file and the other FileAttrs users reported the msg alone).
      private def apply_named_attr(path : String, kind : Attr, name : String, current : Int32?) : {Bool, PluginResult?}
        target = begin
          kind.owner? ? resolve_owner_uid(name) : resolve_group_gid(name)
        rescue ex : OwnerLookupFailure
          return {false, file_attr_lookup_failure(path, ex)}
        end
        return {false, nil} if current == target
        failure = kind.owner? ? chown(path, target) : chgrp(path, target)
        return {false, failure} if failure
        {true, nil}
      end

      # Ansible parses ANY all-digit mode string as octal, leading zero or
      # not ("640" and "0640" are identical); a symbolic mode ("u+x") has
      # no libc equivalent and goes to the real chmod binary, exactly
      # like copy.cr's own apply_file_attributes.
      def parse_mode(mode : String) : Int32?
        return mode.to_i(8) if mode =~ /\A0?[0-7]{3,4}\z/
        nil
      end

      def before_uid(path : String) : Int32?
        raw_stat(path).try { |stat| stat.st_uid.to_i }
      end

      def before_gid(path : String) : Int32?
        raw_stat(path).try { |stat| stat.st_gid.to_i }
      end

      def before_mode(path : String) : Int32?
        raw_stat(path).try { |stat| (stat.st_mode & 0o7777).to_i }
      end

      def raw_stat(path : String) : LibC::Stat?
        s = uninitialized LibC::Stat
        LibC.stat(path, pointerof(s)) == 0 ? s : nil
      rescue
        nil
      end

      # Each returns nil on success and the failure Ansible reports
      # otherwise, with the fatal msg and the [ERROR] block text split
      # the way Ansible's own fail_json(msg=..., exception=...) pair
      # renders them.
      def chown(path : String, uid : Int32) : PluginResult?
        File.chown(path, uid: uid, gid: -1)
        nil
      rescue ex : File::Error
        attrs_failure(path, Attr::Owner, ex)
      end

      def chgrp(path : String, gid : Int32) : PluginResult?
        File.chown(path, uid: -1, gid: gid)
        nil
      rescue ex : File::Error
        attrs_failure(path, Attr::Group, ex)
      end

      def chmod(path : String, mode : String) : Nil
        if numeric = parse_mode(mode)
          File.chmod(path, numeric)
        else
          Process.run("chmod", [mode, path], output: Process::Redirect::Close, error: Process::Redirect::Close)
        end
      rescue
      end

      # Ansible's fail_json(path=..., msg=..., exception=...) routes through
      # add_path_info, so the file's stat fields ride along on the
      # failure too - exactly as on a successful result.
      def attrs_failure(path : String, attr : Attr, ex : File::Error) : PluginResult
        result = PluginResult.new(changed: false, failed: true, msg: FileAttrs.syscall_msg(attr), path: path,
          _ansible_error_detail: FileAttrs.syscall_block_text(attr, path, ex))
        add_path_info(result, path)
        result
      end
    end
  end
end
