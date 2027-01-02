require "../param_sentinels"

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
    #   A rejected chmod re-raises as an uncaught module crash (basic.py
    #   only swallows symlink/broken-link errnos).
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

      # Python's base-10 int() as basic.py applies it before pwd/grp lookups:
      # surrounding whitespace, a leading sign, and single underscores between
      # digits are accepted, and any such string is an id even when it would
      # also match a name (owner: "05" is uid 5, never the name "05").
      # CPython's int() also takes any Unicode decimal digit (category Nd), so
      # owner: "١٢" is uid 12, never a user name.
      # Python ints are unbounded and uid_t allows up to UInt32, so keep the
      # parsed id out of Int32 (issue #4011).
      def self.python_int(value : String) : Int64?
        stripped = value.strip { |char| Krikri.python_int_whitespace?(char) }
        sign, digits = split_python_int_sign(stripped)
        magnitude = parse_python_int_digits(digits)
        return nil unless magnitude
        sign * magnitude
      end

      private def self.split_python_int_sign(text : String) : {Int64, String}
        if text.starts_with?('+')
          {1_i64, text[1..]}
        elsif text.starts_with?('-')
          {-1_i64, text[1..]}
        else
          {1_i64, text}
        end
      end

      private def self.parse_python_int_digits(text : String) : Int64?
        magnitude = 0_i64
        digit_count = 0
        previous_underscore = false
        text.each_char do |char|
          if char == '_'
            return nil if digit_count == 0 || previous_underscore
            previous_underscore = true
          elsif digit = Krikri.python_decimal_digit_value(char)
            return nil if magnitude > (Int64::MAX - digit) // 10
            magnitude = magnitude * 10 + digit
            digit_count += 1
            previous_underscore = false
          else
            return nil
          end
        end
        return nil if digit_count == 0 || previous_underscore
        magnitude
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
        "[Errno #{errno}] #{strerror}: #{python_bytes_repr(path)}"
      end

      # The same str(OSError) from the errno alone, for the emitters that
      # reproduce an OSError text real ansible produced without krikri
      # raising one (a probe that answers an errno, not an exception) -
      # Python's str() does not depend on how the errno was learned.
      def self.os_error_text(errno : Int32 | UInt16 | UInt32, path : String) : String
        "[Errno #{errno}] #{String.new(LibC.strerror(errno))}: #{python_bytes_repr(path)}"
      end

      # Python's repr of a bytes object, which is how an OSError filename
      # reaches the message: single-quoted unless the path contains a
      # single quote (and no double quote), where CPython switches to
      # double quotes - `command: chdir: [/tmp]` renders the converted str
      # arg as b"['/tmp']" (live-verified vs 2.21.6). Backslashes, control
      # bytes and non-ASCII bytes are escaped the way bytes_repr does in
      # CPython (live-verified: chdir '/tmp/a\b' renders b'/tmp/a\\b').
      def self.python_bytes_repr(path : String) : String
        quote = path.includes?('\'') && !path.includes?('"') ? '"' : '\''
        String.build do |io|
          io << 'b' << quote
          path.each_byte do |byte|
            char = byte.unsafe_chr
            case char
            when quote then io << '\\' << char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            else
              if byte < 0x20 || byte >= 0x7f
                io << "\\x" << byte.to_s(16).rjust(2, '0')
              else
                io << char
              end
            end
          end
          io << quote
        end
      end

      # Returns {changed, failure}: failure a failed PluginResult when an
      # owner:/group: could not be applied, nil otherwise.
      #
      # report_in_check_mode is for the modules whose real counterpart calls
      # set_fs_attributes_if_different under --check too (yum_repository):
      # basic.py's setters still STAT and compare there, and return True on
      # a difference without applying it, so a drifted mode/owner/group is a
      # reported change. A name lookup still fails in check mode, as in
      # real (the lookup happens before the check_mode short-circuit).
      def apply_file_attrs(path : String, check_mode : Bool, report_in_check_mode : Bool = false) : {Bool, PluginResult?}
        return {false, nil} if !File.exists?(path) || (check_mode && !report_in_check_mode)

        apply_attrs(path, check_mode)
      end

      # basic.py's set_fs_attributes_if_different order: owner, then group,
      # then mode (a rejected owner lookup/env wins over a bad mode).
      private def apply_attrs(path : String, check_mode : Bool) : {Bool, PluginResult?}
        changed = false

        if owner = file_attr_param("owner")
          owner_changed, failure = apply_named_attr(path, Attr::Owner, owner, before_uid(path), check_mode)
          return {false, failure} if failure
          changed = changed || owner_changed
        end

        if group = file_attr_param("group")
          group_changed, failure = apply_named_attr(path, Attr::Group, group, before_gid(path), check_mode)
          return {false, failure} if failure
          changed = changed || group_changed
        end

        if mode = file_attr_param("mode")
          mode_changed, failure = apply_mode(path, mode, check_mode)
          return {false, failure} if failure
          changed = changed || mode_changed
        end

        {changed, nil}
      end

      # basic.py's set_mode_if_different: an all-octal string is that many
      # bits, anything else is a symbolic mode resolved against the CURRENT
      # mode (_symbolic_mode_to_octal), and only a genuinely different mode
      # is applied/reported. An unparseable clause fails the task with
      # fail_json(path=..., msg='mode must be in octal or symbolic form',
      # details=to_native(ValueError)).
      private def apply_mode(path : String, mode : String, check_mode : Bool) : {Bool, PluginResult?}
        stat = raw_lstat(path)
        current = stat ? (stat.st_mode & 0o7777).to_i32 : nil

        if numeric = PluginHelpers::FileAttrs.parse_mode(mode)
          return {false, nil} if current == numeric
          return {true, nil} if check_mode

          return apply_mode_change(path, numeric, current)
        end

        if clause = FileAttrs.invalid_symbolic_clause(mode)
          return {false, mode_failure(path, clause)}
        end
        return {false, nil} unless stat

        target = resolve_symbolic_mode(stat.st_mode.to_i32, mode)
        return {false, nil} if current == target
        return {true, nil} if check_mode

        apply_mode_change(path, target, current)
      end

      # basic.py's set_mode_if_different: os.lchmod/os.chmod's OSError is
      # only swallowed for a symlink (EACCES/EPERM/EROFS) or a broken one
      # (ENOENT/ELOOP); anything else propagates as an uncaught module
      # exception. After a successful chmod the mode is re-stat'ed and
      # changed only when it really moved.
      private def apply_mode_change(path : String, target : Int32, current : Int32?) : {Bool, PluginResult?}
        begin
          File.chmod(path, target)
        rescue ex : File::Error
          errno = ex.os_error
          if errno == Errno::ENOENT || errno == Errno::ELOOP
            return {false, nil}
          end
          if File.symlink?(path) &&
             (errno == Errno::EACCES || errno == Errno::EPERM || errno == Errno::EROFS)
            return {false, nil}
          end
          return {false, PluginResult.module_crash(FileAttrs.os_error_text(ex, path))}
        end
        new_mode = before_mode(path)
        {(current.nil? || new_mode != current), nil}
      end

      # basic.py's _symbolic_mode_to_octal validation: USERS_RE ^[ugo]+$ (an
      # empty user list or "a" means all) and PERMS_RE ^[rwxXstugo]*$ for each
      # operator-separated permission section. Returns the offending clause,
      # which the ValueError text names verbatim. The empty leading section of
      # a clause like "+x" is real ansible's implicit "all users" and must be
      # kept; dropping it turns those perms into the user list and rejects
      # every mode with no explicit user list.
      def self.invalid_symbolic_clause(mode : String) : String?
        mode.split(',').each do |clause|
          sections = clause.split(/[+=-]/)
          users = sections.shift? || ""
          users = "ugo" if users.empty? || users == "a"
          return clause unless users.matches?(/\A[ugo]+\z/)
          sections.each { |perms| return clause unless perms.matches?(/\A[rwxXstugo]*\z/) }
        end
        nil
      end

      # fail_json(path=..., msg='mode must be in octal or symbolic form',
      # details=to_native(e)) - add_path_info grafts the stat block onto the
      # failure, and the [ERROR] block carries the msg alone.
      private def mode_failure(path : String, clause : String) : PluginResult
        result = PluginResult.new(changed: false, failed: true,
          msg: "mode must be in octal or symbolic form", path: path)
        result.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{clause}")
        add_path_info(result, path)
        result
      end

      # One owner:/group: value against the path's current id, basic.py's
      # set_owner_if_different/set_group_if_different pair. The lookup
      # fails the task with fail_json(path=..., msg=...), whose
      # add_path_info grafts the stat block onto the result (issue #2546:
      # ini_file and the other FileAttrs users reported the msg alone).
      private def apply_named_attr(path : String, kind : Attr, name : String, current : Int64?,
                                   check_mode : Bool) : {Bool, PluginResult?}
        target = begin
          kind.owner? ? resolve_owner_uid(name) : resolve_group_gid(name)
        rescue ex : OwnerLookupFailure
          return {false, file_attr_lookup_failure(path, ex)}
        end
        return {false, nil} if current == target
        return {true, nil} if check_mode

        failure = kind.owner? ? chown(path, target) : chgrp(path, target)
        return {false, failure} if failure
        {true, nil}
      end

      # basic.py tries Python's int(mode, 8) before the symbolic branch. int()
      # strips surrounding whitespace, accepts an optional sign and a 0o/0O
      # base prefix, and permits underscores between digits - so "0o644",
      # "0000644", "644 ", a wide "77777" and a negative "-755" are all octal
      # modes (the kernel masks the wide or negative value to 07777 on chmod);
      # only a string int() rejects is resolved as symbolic permissions by
      # #apply_mode.
      def self.parse_mode(mode : String) : Int32?
        text = mode.strip
        return nil if text.empty?

        negative = false
        if text[0] == '+' || text[0] == '-'
          negative = text[0] == '-'
          text = text[1..]
          return nil if text.empty?
        end

        prefixed = text.starts_with?("0o") || text.starts_with?("0O")
        text = text[2..] if prefixed
        return nil if text.empty?

        value = parse_octal_digits(text, prefixed)
        return nil if value.nil?
        negative ? -value : value
      end

      private def self.parse_octal_digits(text : String, prefixed : Bool) : Int32?
        value = 0_i64
        digits = 0
        last_underscore = false
        text.each_char do |char|
          if char == '_'
            return nil if last_underscore || (digits == 0 && !prefixed)
            last_underscore = true
            next
          end
          return nil unless char.in?('0', '1', '2', '3', '4', '5', '6', '7')
          digit = char.ord - 48
          return nil if value > (Int32::MAX - digit) // 8
          value = value * 8 + digit
          digits += 1
          last_underscore = false
        end
        return nil if digits == 0 || last_underscore
        value.to_i32
      end

      # basic.py's user_and_group and set_mode_if_different stat with
      # os.lstat (the path itself, not a symlink target).
      def before_uid(path : String) : Int64?
        raw_lstat(path).try { |stat| stat.st_uid.to_i64 }
      end

      def before_gid(path : String) : Int64?
        raw_lstat(path).try { |stat| stat.st_gid.to_i64 }
      end

      def before_mode(path : String) : Int32?
        raw_lstat(path).try { |stat| (stat.st_mode & 0o7777).to_i }
      end

      def raw_lstat(path : String) : LibC::Stat?
        s = uninitialized LibC::Stat
        LibC.lstat(path, pointerof(s)) == 0 ? s : nil
      end

      # Follows symlinks; used by callers that need os.stat semantics
      # (deploy_helper's release ctimes, assemble's atomic replace).
      def raw_stat(path : String) : LibC::Stat?
        s = uninitialized LibC::Stat
        LibC.stat(path, pointerof(s)) == 0 ? s : nil
      end

      # Each returns nil on success and the failure Ansible reports
      # otherwise, with the fatal msg and the [ERROR] block text split
      # the way Ansible's own fail_json(msg=..., exception=...) pair
      # renders them.
      def chown(path : String, uid : Int64) : PluginResult?
        File.chown(path, uid: uid, gid: -1_i64)
        nil
      rescue ex : File::Error
        attrs_failure(path, Attr::Owner, ex)
      end

      def chgrp(path : String, gid : Int64) : PluginResult?
        File.chown(path, uid: -1_i64, gid: gid)
        nil
      rescue ex : File::Error
        attrs_failure(path, Attr::Group, ex)
      end

      def chmod(path : String, mode : Int32) : Nil
        File.chmod(path, mode)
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
