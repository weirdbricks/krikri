#!/usr/bin/env crystal

require "json"
require "digest/md5"
require "digest/sha1"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/local_tmp"
require "../src/krikri/plugin_helpers/validate_command"
require "../src/krikri/py_dump"

module Krikri
  # Copy plugin - copies files to destinations using native Crystal file
  # operations (PluginManager handles remote upload).
  #
  # decrypt: (vault auto-decryption of src, real default true) is
  # handled CONTROLLER-side, before this plugin ever runs:
  # TaskExecutor#inline_copy_source_content decrypts a vault-encrypted
  # src file (unless the play passes decrypt: false) and forwards the
  # plaintext as content: - or stages the decrypted bytes via SCP when
  # the plaintext is oversized or binary. By the time a src: reaches
  # this plugin it is never vault-armored, so decrypt: is still accepted
  # and ignored here.
  class CopyPlugin < BasePlugin
    # Registered copy result key orders (live-verified vs ansible-core
    # 2.19.11 and 2.21.6 via `{{ r | to_json }}`; the -v dump sorts
    # alphabetically). Changed results (content: and src: paths, with
    # backup_file right after changed) run diff, dest, src, md5sum,
    # checksum, changed, backup_file, then the add_path_info stat block and
    # failed: false. Equal-content and check-mode would-not-change paths
    # dispatch the FILE module, whose result runs diff, path, changed, the
    # stat block, checksum and dest. Directory copies return bare
    # dest/src/changed (local) or the module's res_args (remote_src).
    # Ansible's src on changed results is its staged tempfile path; md5sum
    # is the source content's MD5. The copy diff is the ACTION plugin's
    # _get_diff_data payload: a one-entry LIST with before_header, before,
    # after_header, after - before_header ABSENT (and `before` "") when
    # dest did not exist yet. Headers are bare; the callback adds
    # "before: "/"after: ". Per-side skip markers come from the shared
    # helper because the JSON plugin wire cannot carry raw binary
    # (issue #1064: an .rpm copied with --diff died _connection_failure).
    private def copy_diff(before_content : String, after_content : String, dest : String, after_header : String) : JSON::Any
      JSON::Any.new([action_plugin_diff_entry(before_content, after_content, dest, after_header)])
    end

    # _get_diff_data heads the after side with the DESTINATION when the
    # task's raw content value is truthy; a falsy one (empty string, empty
    # mapping/list) falls through to its controller-side mkstemp dotfile
    # under DEFAULT_LOCAL_TMP. A src: whose content the controller inlined
    # heads with that src path instead (live-verified vs 2.21.6).
    private def content_diff_after_header(dest : String) : String
      if original_src = @params["__original_src_path"]?.presence
        return original_src
      end
      python_param_truthy?("content") ? dest : Krikri::LocalTmp.staged_dotfile
    end

    private CHANGED_KEY_ORDER   = %w[diff dest src md5sum checksum changed backup_file uid gid owner group mode state secontext size failed]
    private UNCHANGED_KEY_ORDER = %w[diff path changed uid gid owner group mode state secontext size checksum dest failed]
    # force: false against an existing dest: Ansible's result is ONLY
    # {dest, src, changed} (live-verified) - dest leads.
    private NOOP_KEY_ORDER = %w[dest src changed failed]
    # check-mode would-change: Ansible's action-level result is
    # {diff: [], changed: true} (live-verified, src and content paths
    # alike).
    private CHECK_KEY_ORDER = %w[diff changed failed]
    # remote_src on a directory: the copy MODULE's own res_args - the
    # user's src echoed under dest, nil checksums (a directory has no
    # file checksum) and add_path_info's stat block - with no msg and no
    # diff key (live-verified against ansible-core 2.21.6, registered
    # result).
    private REMOTE_SRC_DIR_KEY_ORDER = %w[changed failed dest src md5sum checksum uid gid owner group mode state secontext size]
    # Failed results the copy ACTION plugin injects local_checksum into:
    # diff, failed, msg, checksum.
    private FAILED_CHECKSUM_KEY_ORDER = %w[diff failed msg checksum]

    # ansible.builtin.copy's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.copy). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    #
    # `follow` is conditional: Ansible's copy ACTION plugin reads it through
    # boolean(value, strict=False) and hands the MODULE the coerced boolean
    # (copy.py:328-335) - so on that path an invalid spelling is silently
    # False and the module never rejects it. Only the remote_src branch
    # passes the raw args to the module, where the strict spec does apply
    # (live-verified vs 2.19.11). copy.py:422 picks that branch with the
    # SAME boolean(strict=False) as this predicate. Same condition, same
    # reasoning in ArgspecValidator's copy follow normalisation.
    protected def bool_params : Array(String)
      params = %w[backup decrypt follow force local_follow remote_src unsafe_writes]
      return params if Krikri.lenient_boolean_true?(@params["remote_src"]?)
      params.reject { |name| name == "follow" }
    end

    # These default to None in Ansible's argspec, so an explicit null
    # skips type validation there (see BasePlugin#bool_params_none_default).
    protected def bool_params_none_default : Array(String)
      %w[local_follow]
    end

    # A refused owner:/group: syscall (EPERM for an unprivileged user,
    # EACCES, ...). basic.py's set_owner_if_different/set_group_if_different
    # call fail_json(path=..., msg='chown failed'/'chgrp failed',
    # exception=...) for it - a real task failure (see #attribute_failure).
    class AttributeSyscallError < Exception
      getter attr : PluginHelpers::FileAttrs::Attr
      getter original : File::Error
      getter path : String

      def initialize(@attr : PluginHelpers::FileAttrs::Attr, @path : String, @original : File::Error)
        super(original.message || "file syscall failed")
      end
    end

    # A chmod OSError basic.py's set_mode_if_different does NOT swallow
    # (only a symlink's EACCES/EPERM/EROFS and any path's ENOENT/ELOOP
    # are caught): it re-raises, so the module dies with an UNCAUGHT
    # exception and the controller reports the generic
    # "Task failed: Module failed: <errno text>" brief - no module result
    # at all, hence no path/stat block.
    class AttributeSyscallCrash < Exception
      getter detail : String

      def initialize(@detail : String)
        super(@detail)
      end
    end

    property? check_mode : Bool
    property? diff_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
      @diff_mode = true?(@params["_ansible_diff"]?)
    end

    def execute : PluginResult
      # Ansible's argspec failure (a module-level failure, live-verified)
      # is a copy result like any other - it goes through the same
      # post-processing below (notably the always-present `diff` key),
      # so it is caught here rather than left to run_and_capture's
      # generic rescue, which builds a bare result without it.
      result = begin
        execute_copy
      rescue ex : BoolParamError
        PluginResult.new(changed: false, failed: true, msg: ex.message || "invalid boolean parameter")
      end
      # Real copy's wire result carries a `diff` key on the LOCAL flow
      # (the action plugin seeds one before the module runs) - an empty
      # LIST when no diff data was computed (live-verified vs 2.19.11 at
      # -vvv, run and --check alike; the display layer strips it below
      # -vvv, so only -vvv sees it). remote_src runs the module directly,
      # skipping the action plugin's _get_diff_data entirely, so its
      # result has NO diff key (live-verified against ansible-core
      # 2.21.6 for both a file and a directory remote_src copy). Neither
      # does the force-false existing-dest no-op: that diff is seeded
      # inside _copy_file's own result dict, which the action DISCARDS
      # when it takes the early return, so its registered result is only
      # dest/src/changed/failed (live-verified vs 2.21.6 for both the
      # content: and src: paths - issue #1805).
      if result.diff.nil? && !true?(@params["remote_src"]?) && result.key_order != NOOP_KEY_ORDER && !result.omit_diff?
        result.diff = JSON::Any.new([] of JSON::Any)
      end
      # Ansible 2.19.11's CHECK-MODE content copy reports its module
      # invocation in this exact censored shape (live-verified at -vvv):
      # the outer raw task args with content no_log-censored, plus
      # module_args where the content value is replaced by Ansible's
      # VALUE_SPECIFIED_IN_NO_LOG_PARAMETER sentinel. Deterministic - no
      # random staged path (the module never stages in check mode).
      # Only the would-WRITE branch runs the copy module at all: an
      # equal-content dest takes the action plugin's checksum-match path
      # to the FILE module, whose invocation is not the copy args (and
      # whose registered result has no invocation, live-verified vs
      # 2.21.6 - that result carries dest, so it is excluded here).
      if @check_mode && !result.failed? && result.changed? && @params.has_key?("content") && !result.extra.has_key?("dest")
        dest = @params["dest"]?
        if dest
          result.extra["invocation"] = JSON::Any.new({
            "content"     => JSON::Any.new("CENSORED: content is a no_log parameter"),
            "dest"        => JSON::Any.new(dest),
            "module_args" => JSON::Any.new({
              "content" => JSON::Any.new("VALUE_SPECIFIED_IN_NO_LOG_PARAMETER"),
              "dest"    => JSON::Any.new(dest),
            }),
          })
        end
      end
      result
    end

    private def execute_copy : PluginResult
      validate_bool_params! unless copy_module_never_runs?
      # Get destination (required)
      dest = @params["dest"]?
      unless dest
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: dest"
        )
      end
      dest = expand_tilde(dest)

      # `src` and `content` have DIFFERENT presence rules in
      # Ansible - genuinely asymmetric, not a simplification either way
      # (all four live-verified against ansible-core 2.19.11):
      #
      # - `src`: truthiness-checked, matching a real file PATH - an
      #   empty string is never a valid path, so `src: ""` alone fails
      #   "src (or content) is required" exactly like `src:` being
      #   absent, AND `src: "", content: "hello"` succeeds using
      #   content (the empty src is simply ignored, not "provided",
      #   so there's no mutual-exclusivity conflict either).
      # - `content`: presence-checked (nil vs not-nil), since an empty
      #   FILE is a perfectly legitimate thing to write - a bare `{{
      #   empty_var }}`, mixed text (`"prefix{{ e }}"`), a literal
      #   `content: ""`, and even a bare `{{ '' }}` expression all
      #   succeed and write a real empty file (geerlingguy.sanoid's own
      #   `content: "{{ sanoid_conf }}"` with `sanoid_conf: ""` needs
      #   this to keep working) - and `src: "actual/path", content: ""`
      #   DOES hit "src and content are mutually exclusive" (the empty
      #   content still counts as "given"). TWO exceptions fail
      #   "src (or content) is required" or take the src path instead,
      #   both because the templating layer can tell them apart from a
      #   real "": a `{% for %}...{% endfor %}` block tag rendering to
      #   nothing (hbjydev.restic's own `content:`), dropped entirely
      #   upstream in TaskExecutor#substitute_task_params (OMIT_SENTINEL),
      #   and an explicit Python null (`content: "{{ nullvar }}"` with a
      #   null var, or a bare `content:`), which rides NONE_SENTINEL and
      #   is restored to nil below via #explicit_null_param?.
      content = @params["content"]?
      # ansible-core's copy ACTION json.dumps'es a dict/list content before
      # anything writes it (copy.py's `isinstance(content, dict) or
      # isinstance(content, list)` branch): json's default ", "/": "
      # separators and no trailing newline, so `{a: b, n: 1}` is written
      # `{"a": "b", "n": 1}` instead of the wire's compact JSON, and a
      # list `[a, b]` becomes `["a", "b"]` instead of `a,b`. The parser
      # keeps the container's provenance (NON_STRING_PARAM_PREFIX, see
      # parse_module_params) because the flat wire text alone cannot tell
      # it apart from a user-authored JSON STRING, which Ansible writes
      # verbatim. A str content (plain or templated) is never marked, so
      # it stays byte-identical.
      if native_content = non_string_param("content")
        case native_content.raw
        when Hash, Array
          content = Krikri::PyDump.json(native_content)
        end
      end
      # An explicit None content (`content:` with no value, or a
      # whole-span `{{ expr }}` that natively resolved to Python null)
      # rode the wire as NONE_SENTINEL and BasePlugin demoted it to ""
      # above - but Ansible's action plugin reads it with
      # `.get('content', None)` and treats it as "given" only when it is
      # not None, so a null content must NOT reach "src and content are
      # mutually exclusive" when a src is present: the src path runs
      # instead (live-verified vs 2.19.11; the no-src case already fails
      # "src (or content) is required" in the executor's spec check,
      # issue #20). A real empty-string content stays "given".
      content = nil if explicit_null_param?("content")
      # A falsy non-string literal src (false/0/0.0 - the parser marks
      # those, see NON_STRING_PARAM_PREFIX) is ignored by Ansible's action
      # plugin (`not source`), exactly like an absent or empty one - so
      # `src: 0` with content: runs the content path (live-verified vs
      # 2.19.11).
      src = python_param_truthy?("src") ? @params["src"]?.presence : nil

      # copy.py declares src as type='path', so for remote_src the target's
      # AnsibleModule applies os.path.expandvars then os.path.expanduser
      # before its existence check and result echo (check_type_path). The
      # controller-side local flow never expands it: its missing-file
      # error names the literal src (issue #34).
      if src && true?(@params["remote_src"]?)
        src = expand_tilde(expand_dollar_vars(src))
      end

      # Must have either src or content
      if !src && !content
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "src (or content) is required"
        )
      end

      # Can't have both src and content
      if src && content
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "src and content are mutually exclusive"
        )
      end

      # decrypt: (see the class comment above) is handled entirely
      # controller-side - there is deliberately no param read for it
      # here.

      # Handle content-based copy
      if content
        # __original_src_basename - set by TaskExecutor#
        # inline_copy_source_content when a small src: file's content was
        # read on the controller and forwarded as content:. A dest that is
        # an existing directory or ends in "/" gets the basename appended
        # (same condition as #handle_file_copy); Ansible treats both as an
        # explicit directory signal (live-verified vs 2.19.11 and 2.21.6).
        # A BARE content: (no inlined src) with a dir dest fails here
        # ("can not use content with a dir as dest"); an INLINED src:
        # never reaches that check and instead appends the basename and
        # creates a missing destination directory (copy.py's
        # `dest.endswith(os.sep)` makedirs branch).
        dest_signaled_dir = dest.ends_with?('/')
        if (basename = @params["__original_src_basename"]?.presence) && (Dir.exists?(dest) || dest_signaled_dir)
          dest = File.join(dest, basename)
        elsif dest_signaled_dir
          # The two routes to this message are different result shapes in
          # real, and a registered result shows it (live-verified vs
          # 2.21.6): a trailing "/" fails in copy.py's `_run` argument
          # validation, whose bare result is {failed, msg} with NO diff key
          # at all, while an existing directory only reaches _copy_file,
          # which seeds result['diff'] = [] before failing.
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "can not use content with a dir as dest",
            omit_diff: true
          )
        elsif Dir.exists?(dest)
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "can not use content with a dir as dest",
            diff: JSON::Any.new([] of JSON::Any)
          )
        end
        return handle_content_copy(content, dest, dest_signaled_dir)
      end

      # Handle src-based copy
      if src
        result = handle_file_copy(src, dest)

        # __cleanup_after_copy - set by TaskExecutor#stage_large_copy_source
        # when src is a remote scratch path it SCP'd a large source to.
        # Best-effort: a leftover /tmp scratch file must not mask the copy's
        # own result.
        if @params["__cleanup_after_copy"]? == "true"
          File.delete(src) rescue nil
        end

        # __cleanup_after_copy_dir - directory counterpart, set by
        # TaskExecutor#stage_directory_copy_source. src here may carry
        # the trailing "/" that method preserves for the directory-copy
        # dispatch's own convention, which File paths don't need.
        if @params["__cleanup_after_copy_dir"]? == "true"
          FileUtils.rm_rf(src.rstrip('/')) rescue nil
        end

        return result
      end

      # Should never reach here
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Unexpected error in copy module"
      )
    end

    # Ansible's copy ACTION plugin hands the task to the copy MODULE only
    # when there are bytes to move, so the module's own argument spec -
    # and with it the strict `type: bool` conversion of backup/force/... -
    # only ever runs in that case (copy.py, live-verified vs 2.19.11 and
    # 2.21.6):
    #
    # - remote_src: the action plugin dispatches the module right away
    #   (copy.py:466), so the spec always applies;
    # - otherwise _copy_file returns changed=True as soon as it sees the
    #   checksums differ, BEFORE the transfer and the module call, when
    #   the run is a --check one (copy.py:288-293);
    # - ... and when the destination already holds the source's exact
    #   content it skips the transfer altogether and dispatches
    #   ansible.legacy.file with copy's copy-only options stripped, so
    #   those are never validated either - the task just reports ok;
    # - ... and when force is falsy against a dest that already exists,
    #   its dest stat's exists-and-not-force branch returns before any
    #   transfer at all (copy.py:280-283, issue #1805).
    #
    # So a bad `backup:` spelling in any of those states must NOT fail the
    # task: it fails only when the module would really run. This is the
    # same rule the controller-side gate applies before dispatch
    # (TaskExecutor#copy_module_never_runs?); both layers have to agree
    # or the same task would be validated twice.
    private def copy_module_never_runs? : Bool
      return false if true?(@params["remote_src"]?)
      return true if @check_mode
      # force's default is yes and the action reads it through
      # boolean(strict=False), so every present non-true spelling is false
      # there. A dir dest stays undecided: the src: path re-stats
      # dest/<basename> before the force check, so the module may still run.
      if force = @params["force"]?
        if !true?(force, default: true) && (dest_path = @params["dest"]?)
          begin
            return true if File.file?(dest_path)
          rescue File::Error
            # Unreadable dest: leave the module's spec applied, like the
            # equal-content probe below.
          end
        end
      end
      src = @params["src"]?
      dest = @params["dest"]?
      return false unless src && dest
      return false unless File.file?(src) && File.file?(dest)
      same_file_content?(src, dest)
    end

    # `mode: preserve` as Ansible's copy ACTION plugin resolves it before
    # the module ever runs (copy.py:250-254): stat the controller-side
    # source (or the mkstemp tempfile for a bare content: task, always
    # 0600) and hand the module `'0%03o' % stat.S_IMODE(st_mode)`. It stats
    # the CONTROLLER's own source (__original_src_path when inlined), not
    # whatever the plugin was handed on the target; remote_src leaves the
    # module's atomic_move staging to decide the mode (live-verified vs
    # 2.21.6: content -> 0600, a 0644 src -> 0644).
    private def preserved_copy_mode(source : String?) : String?
      return nil unless @params["mode"]? == "preserve"
      # remote_src resolutions run inside the module, where its own
      # atomic_move staging decides the mode - the action's lmode is only
      # computed for the controller-side source.
      return nil if true?(@params["remote_src"]?)
      path = @params["__original_src_path"]?.presence || source
      # A bare content: task has no source file at all: real stats the
      # controller-side mkstemp tempfile it writes the content into, which
      # is always 0600.
      return "0600" if path.nil?
      # An unreadable controller path (a plugin running on a remote
      # target, where only a staged copy exists) leaves the mode alone
      # rather than guessing.
      return nil unless bits = permission_bits(path)
      "0#{bits.to_s(8).rjust(3, '0')}"
    end

    # Ansible's copy module does NOT create a missing single-file
    # destination's parent directory unless dest was directory-signaled
    # (trailing "/"), where copy.py's makedirs branch creates it. Returns nil
    # when dest_dir exists or was created, else the failed result (the
    # action plugin injects local_checksum into failed module results).
    private def ensure_dest_dir(dest_dir : String, dest_signaled_dir : Bool, checksum : String) : PluginResult?
      return nil if Dir.exists?(dest_dir)
      if dest_signaled_dir
        begin
          create_missing_dest_dir(dest_dir, @params["owner"]?, @params["group"]?, @params["directory_mode"]?)
        rescue ex : OwnerLookupFailure | FileAttrSyscallFailure | FileAttrInvalidModeFailure | FileAttrModeCrash
          raise ex
        rescue ex
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Failed to create destination directory #{dest_dir}: #{ex.message}"
          )
        end
        return nil
      end
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Destination directory #{dest_dir} does not exist",
        checksum: checksum,
        key_order: FAILED_CHECKSUM_KEY_ORDER
      )
    end

    # copy.py's pre-check ahead of the write: atomic_move needs write
    # permission on the DEST DIRECTORY, so a read-only dir fails even when
    # dest is writable; unsafe_writes: bypasses it (issue #1841). The
    # checksum rides only on a local flow - remote_src runs the module
    # directly and has no action-injected local_checksum.
    private def dest_not_writable_failure(dest_dir : String, checksum : String?) : PluginResult?
      return nil if true?(@params["unsafe_writes"]?) || File::Info.writable?(dest_dir)
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: "Destination #{dest_dir} not writable",
        key_order: FAILED_CHECKSUM_KEY_ORDER
      )
      result.extra["checksum"] = JSON::Any.new(checksum) if checksum
      result
    end

    # basic.py's set_owner_if_different/set_group_if_different fail_json
    # for an unresolvable owner:/group: name: fail_json(path=..., msg=...),
    # with the path's stat block grafted on by add_path_info and the copy
    # action's local_checksum injected when the flow has one (issue #670).
    private def owner_lookup_failure(ex : OwnerLookupFailure, path : String, checksum : String? = nil) : PluginResult
      failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: ex.message || "owner lookup failed",
        path: path
      )
      add_path_info(failure, path)
      failure.extra["checksum"] = JSON::Any.new(checksum) if checksum
      failure
    end

    # Byte-for-byte file equality without loading both files into memory.
    private def same_file_content?(a : String, b : String) : Bool
      return false unless File.size(a) == File.size(b)
      File.open(a, "rb") do |file_a|
        File.open(b, "rb") do |file_b|
          buf_a = Bytes.new(65536)
          buf_b = Bytes.new(65536)
          loop do
            na = file_a.read(buf_a)
            nb = file_b.read(buf_b)
            return false if na != nb
            break if na == 0
            return false unless buf_a[0, na] == buf_b[0, nb]
          end
        end
      end
      true
    end

    # All-digit mode strings parse as octal (leading zero or not); symbolic
    # modes (`u+x`, `a+x`, ...) go to the real chmod binary.
    private def chmod_path(path : String, mode : String) : Nil
      if numeric = PluginHelpers::FileAttrs.parse_mode(mode)
        File.chmod(path, numeric)
      else
        Process.run("chmod", [mode, path], output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
    end

    # Copy inline content to destination
    private def handle_content_copy(content : String, dest_param : String, dest_signaled_dir = false) : PluginResult
      dest = resolve_follow(dest_param)

      # Calculate the checksums the result fields carry: `checksum:` is a
      # SHA1 (Ansible's own checksum algorithm) used for the result field
      # and idempotency comparison; `md5sum:` is the separate
      # backwards-compat field real copy reports alongside it.
      content_sha1 = Digest::SHA1.hexdigest(content)
      content_md5 = Digest::MD5.hexdigest(content)

      # Get existing content for diff
      existing_content = ""

      # Check if file exists and compare
      if File.exists?(dest)
        # force: false means "only create it if it is not there" -
        # Ansible leaves an existing file completely alone, content and
        # all, and never computes the dest checksum for the equal-content
        # shortcut (the action's _execute_remote_stat gets checksum=force,
        # so a force=false run always takes the transfer branch and the
        # module's own force check exits first - live-verified vs 2.19.11
        # at -v).
        unless true?(@params["force"]?, default: true)
          # Ansible's result here is ONLY {changed, dest, src} - no msg, no
          # file-common stat fields, no checksum (live-verified vs
          # 2.19.11 at -v; src is Ansible's random staged tempfile - the
          # action always stages the content before the module's force
          # check exits). The echo is reported in Ansible's shape via
          # staged_src_echo; no staging temp of krikri's own is needed
          # to produce it.
          return PluginResult.new(
            changed: false,
            failed: false,
            dest: dest,
            src: staged_src_echo(dest),
            key_order: NOOP_KEY_ORDER
          )
        end

        begin
          existing_content = File.read(dest)
          existing_sha1 = Digest::SHA1.hexdigest(existing_content)

          if existing_sha1 == content_sha1
            # Content is identical - Ansible's copy ACTION plugin
            # short-circuits here and calls the FILE module for attribute
            # reconciliation only; the copy module - and its user-checksum
            # validation - never runs (live-verified vs 2.19.11).
            # Reconciling an attribute IS a change (`changed: true` when an
            # identical-content copy fixes mode/owner/group). The attribute
            # diff must be read before the pass applies changes (real's
            # file-module call diff-records entry state). In check mode
            # real only COMPARES and never mutates the target; that module
            # also resolves owner:/group: and warns about unknown names -
            # see #check_mode_attrs_result.
            if @check_mode
              return check_mode_attrs_result(dest, content_sha1, UNCHANGED_KEY_ORDER)
            end
            diff_data = file_attribute_diff(dest)
            attributes_fixed, failure = apply_extended_attributes(dest, content_sha1, preserved_copy_mode(nil))
            return failure if failure
            result = PluginResult.new(
              changed: attributes_fixed,
              failed: false,
              diff: diff_data,
              dest: dest,
              checksum: content_sha1,
              key_order: UNCHANGED_KEY_ORDER
            )
            add_path_info(result, dest)
            result.extra["path"] = JSON::Any.new(dest)
            return result
          end
        rescue File::Error
          # File read failed, continue with copy
        end
      end

      # If we get here, file needs to be written
      changed = true

      # Generate diff if in diff mode
      diff_data = nil
      if @diff_mode
        diff_data = copy_diff(existing_content, content, dest, content_diff_after_header(dest))
      end

      # CHECK MODE: Report what would change
      if @check_mode
        return PluginResult.new(
          changed: true,
          failed: false,
          diff: diff_data,
          key_order: CHECK_KEY_ORDER
        )
      end

      # Handle backup if requested
      backup_file = backup_if_requested(dest)

      # Ansible's copy module does NOT create a missing single-file
      # destination's parent directory - it fails with this exact
      # message - EXCEPT when the dest itself was directory-signaled
      # (trailing "/"), which copy.py's makedirs branch handles below.
      dest_dir = File.dirname(dest)
      if failure = ensure_dest_dir(dest_dir, dest_signaled_dir, content_sha1)
        return failure
      end

      # copy.py's dest-directory writability pre-check (issue #1841).
      if failure = dest_not_writable_failure(dest_dir, content_sha1)
        return failure
      end

      # Write the file (staged + validated first when validate: is given;
      # content_sha1 rides along because Ansible's copy ACTION plugin injects
      # `checksum` (its local_checksum) into any module result that lacks
      # one - failed results included)
      write = write_with_optional_validate(content, dest, content_sha1)
      write_failure = write[:failure]
      return write_failure if write_failure
      staged = write[:staged]

      # Set file permissions if requested
      _attrs_fixed, failure = apply_extended_attributes(dest, content_sha1, preserved_copy_mode(nil))
      return failure if failure

      result = PluginResult.new(
        changed: changed,
        failed: false,
        diff: diff_data,
        dest: dest,
        # Ansible's src is the action's staged content tempfile (.source,
        # live-verified) - krikri's own staging temp is where the bytes
        # actually travelled, but the echo is reported in Ansible's shape
        # (staged_src_echo) so registered values compare.
        src: staged ? staged_src_echo(dest) : dest,
        checksum: content_sha1,
        md5sum: content_md5,
        key_order: CHANGED_KEY_ORDER
      )
      result.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      add_path_info(result, dest)
      result
    end

    # Copy file from src to dest
    private def handle_file_copy(src : String, dest : String) : PluginResult
      # __precomputed_match - set by TaskExecutor#precomputed_copy_match
      # when a checksum-first remote check (run BEFORE ever staging src
      # to the remote host at all) already proved the destination holds
      # identical content. `src` here is still the ORIGINAL, controller-
      # only local path in this case (nothing was staged) - checked and
      # returned first, before any of the `src`-dependent logic below
      # ever runs, since evaluating `Dir.exists?(src)`/`File.exists?(src)`
      # against a path that only exists on the controller, from a plugin
      # process actually running on the remote host, would be meaningless
      # at best. Mirrors the "content already identical" branch further
      # down exactly (still applies file attributes - owner/group/mode
      # can differ even when content matches).
      if @params["__precomputed_match"]? == "true"
        basename = @params["__original_src_basename"]?.presence || File.basename(src)
        dest = File.join(dest, basename) if Dir.exists?(dest) || dest.ends_with?('/')
        if @check_mode
          # The checksum match sends real down the copy ACTION plugin's
          # "already correct hash" branch, which runs the FILE module -
          # so check mode still resolves owner:/group: and reports stale
          # attributes as changed (see #check_mode_attrs_result).
          return check_mode_attrs_result(dest, @params["__precomputed_checksum"]?.presence || "", UNCHANGED_KEY_ORDER)
        end

        attributes_fixed, failure = apply_extended_attributes(dest, @params["__precomputed_checksum"]?.presence)
        return failure if failure
        result = PluginResult.new(
          changed: attributes_fixed,
          failed: false,
          dest: dest,
          checksum: @params["__precomputed_checksum"]? || "",
          key_order: UNCHANGED_KEY_ORDER
        )
        add_path_info(result, dest)
        result.extra["path"] = JSON::Any.new(dest)
        return result
      end

      # Directory src - dispatched before any of the file-specific dest
      # resolution below, which doesn't apply to a directory copy (its
      # own trailing-"/" convention decides the dest layout instead).
      return handle_directory_copy(src, dest) if Dir.exists?(src)

      # Ansible.builtin.copy: "If dest is a directory, either the file or
      # content will be copied there" - an existing dir dest gets the basename
      # appended; a trailing "/" dest is the same explicit directory signal
      # even when the directory doesn't exist yet. A dest without a trailing
      # slash that doesn't exist stays a literal target filename.
      # __original_src_basename - set by TaskExecutor#stage_large_copy_source
      # when src is a random-named remote scratch path for the real source.
      basename = @params["__original_src_basename"]?.presence || File.basename(src)
      dest_signaled_dir = dest.ends_with?('/')
      dest = File.join(dest, basename) if Dir.exists?(dest) || dest_signaled_dir
      dest = resolve_follow(dest)

      # Check if source exists
      unless File.exists?(src)
        # remote_src: true's missing-src failure comes from the module
        # itself (the executor deliberately skips all controller-side
        # staging for remote_src, so nothing has run before this point)
        # - Ansible 2.19.4's exact message is "Source <src> not
        # found" (live-verified), with <src> formatted by Python str()
        # of the module arg - so a non-string YAML literal reports its
        # native text (a bool prints True/False, not the demoted
        # "true"/"false") and a list its Python repr. The local-src
        # variant never reaches the module in Ansible (the
        # controller-side action plugin fails first), so its message
        # stays as it was.
        missing_src_msg = true?(@params["remote_src"]?) ? "Source #{python_module_src_text(src)} not found" : "Source file not found: #{src}"
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: missing_src_msg
        )
      end

      # Calculate source file checksums (SHA1 for the `checksum:` result
      # field and the idempotency comparison - Ansible's own
      # algorithm; MD5 for the backwards-compat `md5sum:` field).
      begin
        src_sha1 = native_checksum(src, "sha1")
        src_md5 = native_checksum(src, "md5")
      rescue ex
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to read source file: #{ex.message}"
        )
      end

      # copy.py validates a user-supplied `checksum:` against the source
      # hash BEFORE any dest or idempotency handling (its check sits just
      # above the dest-directory/`force` logic), and a remote_src task
      # always runs that module (the action plugin's `elif remote_src:
      # _execute_module`, with no matching-checksum shortcut), so an
      # already-matching dest, a `force: false` one and a --check run all
      # still fail there - live-verified vs 2.21.6. Only remote_src is
      # checked here: the local-src equal-content flow calls the FILE
      # module from the action plugin, which drops the user's checksum
      # entirely (live-verified: a local copy with equal content and a
      # wrong checksum reports ok), and its would-write flow keeps the
      # module's own validation at the write (#atomic_write).
      if true?(@params["remote_src"]?)
        if given_checksum = expected_checksum_param
          unless src_sha1 == given_checksum
            return checksum_mismatch_failure(src_sha1, given_checksum)
          end
        end
      end

      # Check if dest exists and compare
      changed = true
      force = true?(@params["force"]?, default: true)

      if File.exists?(dest)
        # force: false exits first - Ansible's action never computes the
        # dest checksum on a force=false run (checksum=force in
        # _execute_remote_stat), so the equal-content shortcut below
        # can only fire when force is true (see #handle_content_copy's
        # note).
        if !force
          # Ansible's result here is ONLY {dest, src, changed} - no msg, no
          # file-common stat fields, no checksum, no diff (live-verified
          # vs 2.19.11 at -v; src is the user's own src: path for a src
          # copy, and the action's staged content tempfile for a content
          # copy - the registered-result capture shows the raw dict).
          return PluginResult.new(
            changed: false,
            failed: false,
            dest: dest,
            src: src,
            key_order: NOOP_KEY_ORDER
          )
        end

        # Compare checksums for idempotency (only on a force=true run)
        begin
          dest_sha1 = native_checksum(dest, "sha1")

          if dest_sha1 == src_sha1
            # Files are identical
            changed = false
          end
        rescue File::Error
          # Ignore, continue with copy
        end
      end

      # Ansible's copy diff is built by the ACTION plugin on every
      # connection type - including local, where krikri's controller-side
      # inlining never rewrites src and this src-path branch is the one
      # that runs. The payload must reproduce _get_diff_data's shape:
      # before_header is the dest path when the dest exists (bare
      # "before" when it does not) and after_header is the source path -
      # the controller's own src:, which __original_src_path carries when
      # the controller staged this file under a scratch name. remote_src
      # is excluded: real's module-side copy result carries no diff (the
      # action returns early for remote_src and never calls
      # _get_diff_data), and the module never builds one itself.
      diff_data = nil
      if @diff_mode && !true?(@params["remote_src"]?)
        existing_content = ""
        begin
          existing_content = File.read(dest) if File.exists?(dest)
        rescue File::Error
          # Unreadable dest: diff from an empty before side, like the
          # content path does
        end
        diff_data = copy_diff(existing_content, File.read(src), dest,
          @params["__original_src_path"]?.presence || src)
      end

      # CHECK MODE: Report what would change
      if @check_mode
        unless changed
          # remote_src never takes the action plugin's checksum-match
          # shortcut: the copy MODULE runs, and its own exit-time
          # set_fs_attributes_if_different still resolves owner:/group: in
          # check mode - without file.py's "Create group up to this point"
          # warning, which only the file module emits (live-verified vs
          # 2.21.6). Its result is the module's own dest/src/md5sum/
          # checksum/changed shape.
          if true?(@params["remote_src"]?)
            return remote_src_check_mode_result(dest, src, src_md5, src_sha1)
          end
          # Otherwise the action's "already correct hash" branch runs the
          # FILE module, whose result carries dest/path, the SHA1 checksum
          # (added by the action's `if not module_return.get('checksum')`
          # fill-in) and the add_path_info stat fields - and whose
          # owner:/group: lookups and attribute comparison run too, so an
          # unknown name fails the task and a stale attribute is
          # `changed` (see #check_mode_attrs_result). Live-verified
          # against ansible-core 2.19.4/2.21.6.
          return check_mode_attrs_result(dest, src_sha1, UNCHANGED_KEY_ORDER)
        end
        # A would-CHANGE check result is Ansible's copy ACTION PLUGIN's own
        # bare `changed: true` (no dest, no stat fields).
        return PluginResult.new(
          changed: true,
          failed: false,
          msg: "",
          diff: diff_data,
          key_order: CHECK_KEY_ORDER
        )
      end

      # If file is identical, just update attributes if requested - and
      # report changed if that reconciliation actually fixed anything (see
      # #handle_content_copy's equal-content note).
      unless changed
        # remote_src: has no controller-side local_checksum for the copy
        # action to inject into a failed result (its flow runs the module
        # directly), so the stat-carrying failure must omit checksum there.
        attributes_fixed, failure = apply_extended_attributes(dest, true?(@params["remote_src"]?) ? nil : src_sha1,
          preserved_copy_mode(src))
        return failure if failure
        # Ansible's equal-content src path result (the action's
        # already-correct-hash branch calls the FILE module): dest + path
        # echo + stat fields, NO checksum key (live-verified vs 2.19.11
        # at -v; unlike the content path, whose equal result does carry
        # the action-injected checksum).
        result = PluginResult.new(
          changed: attributes_fixed,
          failed: false,
          dest: dest,
          key_order: UNCHANGED_KEY_ORDER
        )
        add_path_info(result, dest)
        result.extra["path"] = JSON::Any.new(dest)
        return result
      end

      # Create backup if requested
      backup_file = backup_if_requested(dest)

      # Ansible's copy module does NOT create a missing single-file
      # destination directory unless dest was directory-signaled (trailing
      # "/"), where copy.py's makedirs branch creates it.
      dest_dir = File.dirname(dest)
      if failure = ensure_dest_dir(dest_dir, dest_signaled_dir, src_sha1)
        return failure
      end

      # copy.py's dest-directory writability pre-check (see
      # #handle_content_copy's note); remote_src runs the module directly
      # and has no action-injected local_checksum.
      if failure = dest_not_writable_failure(dest_dir, true?(@params["remote_src"]?) ? nil : src_sha1)
        return failure
      end

      # Copy the file through write_with_optional_validate (validate: stages
      # the temp file first). src_sha1 was already computed above, so this
      # reads src a second time only for the write. The staged temp path is
      # not echoed here: on the src path Ansible's registered result echoes
      # the user's own src: path (see the src: below), unlike the content
      # path whose src IS the staging temp.
      # copy.py hands atomic_move `keep_dest_attrs=not remote_src`, which
      # also decides the context the written dest is relabelled to (issue
      # #911). With keep_dest_attrs false the module's own remote_src
      # staging is mkstemp + shutil.copystat(src, tmp), so the mode the
      # rename carries across is the SOURCE file's, never the existing
      # dest's (issue #2051).
      keep_dest_attrs = !true?(@params["remote_src"]?)
      src_mode = keep_dest_attrs ? nil : permission_bits(src)
      write = write_with_optional_validate(File.read(src), dest, src_sha1, keep_dest_attrs, src_mode)
      write_failure = write[:failure]
      return write_failure if write_failure

      # Set ownership and permissions
      _attrs_fixed, failure = apply_extended_attributes(dest, true?(@params["remote_src"]?) ? nil : src_sha1,
        preserved_copy_mode(src))
      return failure if failure

      result = PluginResult.new(
        changed: true,
        failed: false,
        diff: diff_data,
        dest: dest,
        # Ansible's src here is the action's staged .source.txt tempfile
        # (live-verified); krikri echoes the source path it actually copied
        # from (the same on remote_src and the user's own path locally).
        src: src,
        checksum: src_sha1,
        md5sum: src_md5,
        key_order: CHANGED_KEY_ORDER
      )
      result.extra["backup_file"] = JSON::Any.new(backup_file) if backup_file
      add_path_info(result, dest)
      result
    end

    # Directory src - Ansible copy: "if src is a directory, it is copied
    # recursively", with a `src:` trailing "/" meaning "copy the CONTENTS of
    # src", no trailing "/" meaning "copy src itself as a subdirectory of
    # dest" (rsync's convention). Idempotency is a per-file
    # existence+checksum check rather than Ansible's fuller
    # directory-diff/prune semantics (extra dest files aren't removed).
    # The module-arg src as Ansible's copy module formats it into its
    # missing-src message: Python str() of the value. A parser-marked
    # non-string literal keeps its native text (bools print True/False,
    # see Krikri.python_str_scalar) and a comma-joined list with marked
    # members reports its Python list repr - the demoted wire text alone
    # would print "true"/"false" or the bare join.
    private def python_module_src_text(src : String) : String
      if members = non_string_member_list("src")
        return python_list_repr(members)
      end
      if native = non_string_param("src")
        return Krikri.python_str_scalar(native)
      end
      src
    end

    private def python_list_repr(members : Array(JSON::Any)) : String
      "[" + members.join(", ") do |member|
        case raw = member.raw
        when String
          raw.includes?("'") && !raw.includes?('"') ? %("#{raw}") : "'#{raw}'"
        when Bool then raw ? "True" : "False"
        when Nil  then "None"
        else           raw.to_s
        end
      end + "]"
    end

    private def handle_directory_copy(src : String, dest : String) : PluginResult
      # __original_src_basename - set by TaskExecutor#
      # stage_directory_copy_source when src is a random-named remote
      # scratch path it SCP'd the tree to; the staged dir's contents are the
      # user's source, so mirror the user's basename at dest/<basename>.
      basename = @params["__original_src_basename"]?.presence || File.basename(src.rstrip('/'))
      dest_root = src.ends_with?('/') ? dest : File.join(dest, basename)

      dest_root_preexisted = Dir.exists?(dest_root) rescue false
      directory_mode = @params["directory_mode"]?.presence
      remote_src_directory = true?(@params["remote_src"]?)
      # copy.py's checksum check sits above its dest logic and hashes the
      # source only `if os.path.isfile(src)` - for a directory checksum_src
      # is None, so every truthy `checksum:` fails with checksum None. A
      # remote_src task always runs that module, even in --check, and fails
      # before anything is created; the local tree copy has no up-front
      # module run (live-verified vs 2.21.6).
      if remote_src_directory
        if given_checksum = expected_checksum_param
          return checksum_mismatch_failure(nil, given_checksum)
        end
      end
      begin
        # --check creates NOTHING: real short-circuits each file copy with
        # `changed: true` before any write (copy.py:288-293) and the
        # per-directory file-module call only compares, so a recursive copy
        # leaves the target untouched while still reporting changed
        # (live-verified vs 2.21.6).
        unless @check_mode
          if remote_src_directory
            Dir.mkdir_p(dest_root)
          else
            # copy.py's `dest.endswith(os.sep)` makedirs branch applies
            # directory_mode to EVERY missing directory it creates
            # (adjust_recursive_directory_permissions; live-verified vs
            # 2.21.6).
            create_missing_dest_dir(dest_root, nil, nil, directory_mode)
          end
        end
      rescue ex
        return PluginResult.new(changed: false, failed: true, msg: "Failed to create destination directory: #{ex.message}")
      end

      # dest_root itself is a directory copy just created when it wasn't
      # there before - directory_mode applies to it like any other (only
      # when it didn't already exist: pre-existing dirs stay untouched
      # on the local path, where real never runs the module at all -
      # the action plugin returns changed/dest/src by itself). The local
      # path already covered every created directory above through
      # #create_missing_dest_dir.
      if remote_src_directory && directory_mode && !dest_root_preexisted && !@check_mode
        apply_directory_mode(dest_root, directory_mode)
      end

      # 2.21 delta (live-verified vs real 2.19.11 and 2.21.6 with
      # remote_src=true): the module now runs with dest=dest_root and
      # applies directory_mode to it unconditionally - a PRE-EXISTING
      # dest_root is chmod'd to directory_mode too (2.19 left it alone).
      # Local dir copies never reach that code (no module run). Check mode
      # skips the real chmod (set_fs_attributes_if_different's no-write branch).
      changed_by_attributes = false
      if dest_root_preexisted && directory_mode && remote_src_directory && !@check_mode
        current = File.info?(dest_root, follow_symlinks: false)
        apply_directory_mode(dest_root, directory_mode)
        after = File.info?(dest_root, follow_symlinks: false)
        if current && after && current.permissions != after.permissions
          changed_by_attributes = true
        end
      end

      changed = changed_by_attributes

      # directory_mode: on a LOCAL directory copy Ansible applies this
      # to every directory the copy itself CREATES (live-verified
      # against ansible-core 2.19.4: created dirs get exactly
      # directory_mode, pre-existing dirs are left untouched, and the
      # file's own mode: is NOT applied to created directories - they
      # get the umask default instead).
      #
      # remote_src is different (live-verified against ansible-core
      # 2.21.6): the copy module's own shutil.copytree keeps each source
      # directory's mode, and directory_mode is applied to the
      # top-level destination directory only. Applying it down the tree
      # (issue #1388) chmod'd subdirectories ansible left at the source
      # modes.

      # local_follow: Ansible's default (None) follows symlinks in
      # the SOURCE tree - the target's content arrives as a regular file
      # (live-verified against ansible-core 2.19.4, same result for
      # local_follow: true). Only an explicit local_follow: false
      # recreates the symlink at dest instead.
      local_follow_false = false?(@params["local_follow"]?)

      # match_hidden: Ansible walks the whole tree with os.walk,
      # dotfiles included - the default glob silently dropped `.env`,
      # `.gitignore`, `.ssh/` etc. from a directory copy.
      Dir.glob(File.join(src, "**", "*"), match: File::MatchOptions.glob_default | File::MatchOptions::DotFiles, follow_symlinks: false).sort.each do |entry|
        relative = entry.sub(src.rstrip('/') + "/", "")
        dest_path = File.join(dest_root, relative)

        if File.symlink?(entry) && local_follow_false
          # Recreate the source symlink verbatim (same link target,
          # relative links stay relative) instead of copying its
          # target's content. Ansible runs the file module with
          # state=link/force=true for each one, and that reports UNCHANGED
          # for a dest link already pointing at the same target
          # (ensure_symlink compares readlink(b_path) with the requested
          # src).
          link_target = File.readlink(entry)
          unless File.symlink?(dest_path) && File.readlink(dest_path) == link_target
            unless @check_mode
              File.delete(dest_path) if File.exists?(dest_path) || File.symlink?(dest_path)
              File.symlink(link_target, dest_path)
            end
            changed = true
          end
          next
        end

        if File.directory?(entry)
          unless Dir.exists?(dest_path)
            unless @check_mode
              Dir.mkdir_p(dest_path)
              if remote_src_directory
                # shutil.copytree/copy_left_only run shutil.copystat, so a
                # created remote_src subdirectory carries the source
                # directory's permission bits (umask/default creation
                # above would otherwise leave it at 0755).
                File.chmod(dest_path, File.info(entry).permissions)
              elsif directory_mode
                apply_directory_mode(dest_path, directory_mode)
              end
            end
            changed = true
          end
          # Owner/group apply to EVERY directory in the tree, created or
          # pre-existing: remote_src has copy_directory's own
          # chown_recursive, a local copy has the ACTION plugin's
          # file-module call per directory (both live-verified). Only the
          # MODES differ between the two paths (source modes for remote_src,
          # directory_mode for the local one; issue #1797).
          begin
            changed = true if apply_owner_group(dest_path, check_only: @check_mode)
          rescue ex : OwnerLookupFailure
            return owner_lookup_failure(ex, dest_path)
          rescue ex : AttributeSyscallError
            return attribute_failure(ex, nil)
          end
          next
        end

        if File.exists?(dest_path) && same_file_content?(dest_path, entry)
          if @check_mode
            # The equal-content path dispatches the file module, whose
            # check-mode branch only COMPARES the attributes - applying
            # them here would chmod/chown the target during --check.
            begin
              if info = File.info?(dest_path, follow_symlinks: false)
                changed = true if check_mode_attrs_differ?(dest_path, info)
              end
            rescue ex : OwnerLookupFailure
              return owner_lookup_failure(ex, dest_path)
            end
            next
          end
          attrs_fixed, failure = apply_extended_attributes(dest_path)
          return failure if failure
          changed = true if attrs_fixed
          next
        end

        # A would-change file: real's check mode returns its verdict
        # before the transfer, so nothing is written (and the dest's
        # parent directory is never created either - it only exists
        # because a previous write/attribute step made it).
        if @check_mode
          changed = true
          next
        end

        # copy.py's checksum check runs inside the copy MODULE, which the
        # local tree copy's action walks file by file with the user's
        # checksum still attached (`_create_remote_copy_args` keeps it),
        # so a checksum that does not match the file being written fails
        # with THAT file's sha1. Files whose content already matches take
        # the file module path, which drops the checksum, and --check
        # never transfers - both live-verified vs 2.21.6.
        if given_checksum = expected_checksum_param
          actual = sha1_of(entry)
          unless actual == given_checksum
            return checksum_mismatch_failure(actual, given_checksum)
          end
        end

        Dir.mkdir_p(File.dirname(dest_path))

        begin
          File.copy(entry, dest_path)
        rescue ex
          return PluginResult.new(changed: changed, failed: true, msg: "Failed to copy #{entry}: #{ex.message}")
        end

        _attrs_fixed, failure = apply_extended_attributes(dest_path)
        return failure if failure
        changed = true
      end

      if remote_src_directory
        # copy.py's exit-time set_fs_attributes_if_different over the task's
        # dest: for a remote_src directory copy the module's file_args path
        # is `dest` itself (not dest/<basename>), with directory_mode
        # replacing mode: when given. Local directory copies never reach that
        # code (the ACTION plugin walks the tree file by file), so this is
        # remote_src-only (live-verified vs 2.21.6, issue #1797).
        attrs_changed, failure = apply_directory_exit_attributes(dest)
        return failure if failure
        changed = true if attrs_changed

        # The module's own res_args for a directory source: the expanded
        # src echoed back (remote_src's type='path' conversion), nil
        # checksums (a directory has no file checksum) and - via
        # add_path_info below - the top-level dest's stat block. Its
        # successful exit_json carries no msg.
        result = PluginResult.new(
          changed: changed,
          failed: false,
          dest: dest_root,
          src: src,
          md5sum: JSON::Any.new(nil),
          checksum: JSON::Any.new(nil),
          key_order: REMOTE_SRC_DIR_KEY_ORDER
        )
      else
        # A local tree copy's root directory is created by the ACTION
        # plugin's file-module call, which carries owner:/group: but sets
        # mode: to directory_mode (not the task's mode:), so the dest
        # keeps the umask default mode while its ownership is
        # reconciled. Live-verified against ansible-core 2.21.6.
        begin
          changed = true if apply_owner_group(dest_root, check_only: @check_mode)
        rescue ex : OwnerLookupFailure
          return owner_lookup_failure(ex, dest_root)
        rescue ex : AttributeSyscallError
          return attribute_failure(ex, nil)
        end

        result = PluginResult.new(
          changed: changed,
          failed: false,
          msg: changed ? "Directory copied successfully" : "Directory already up to date",
          dest: dest_root,
          key_order: CHANGED_KEY_ORDER
        )
      end
      # Ansible's add_path_info runs over the directory-copy result
      # too (dest is an existing directory at exit time) - stat fields
      # with state "directory", no checksum (its checksum: field is the
      # SRC file's SHA1, nil for a directory source).
      add_path_info(result, dest_root)
      result
    end

    # The errnos real's atomic_move works around (module_utils/basic.py:
    # EPERM/EACCES/ETXTBSY/EXDEV/EBUSY); any other first-rename errno
    # crashes the module with "Could not replace ..." while a workaround
    # errno renames through a stage next to dest (see
    # #atomic_move_workaround).
    private ATOMIC_MOVE_WORKAROUND_ERRNOS = [
      Errno::EPERM.value, Errno::EACCES.value, Errno::ETXTBSY.value,
      Errno::EXDEV.value, Errno::EBUSY.value,
    ]

    # The fatal dump's key order for an atomic_move crash: the copy ACTION
    # plugin backfills local_checksum into any result lacking one, failures
    # included, so real prints {"changed", "checksum", "msg"} (live-verified
    # vs ansible-core 2.21.6 on the bind-mounted-dest EBUSY, issue #1841).
    private RENAME_CRASH_KEY_ORDER = ["changed", "checksum", "msg"]

    private ANSIBLE_TMP_RANDOM_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789_"

    private def ansible_tmp_random(count : Int) : String
      String.build(count) do |io|
        count.times { io << ANSIBLE_TMP_RANDOM_CHARS[Random::Secure.rand(ANSIBLE_TMP_RANDOM_CHARS.size)] }
      end
    end

    # The mode shutil.copystat() would settle on a staging temp for *path*:
    # its own st_mode bits, following a symlinked path exactly as Python's
    # os.stat/shutil.copystat do.
    private def permission_bits(path : String) : Int32?
      File.info(path).permissions.value.to_i32
    rescue File::Error
      nil
    end

    # The existing dest's owner/group/mode, applied to a fresh stage path -
    # the same stance the temp-side keep_dest_attrs half takes.
    private def apply_dest_attrs(path : String, dest : String) : Nil
      begin
        if !File.symlink?(dest) && (info = File.info?(dest, follow_symlinks: false))
          begin
            File.chown(path, uid: info.owner_id.to_i, gid: info.group_id.to_i)
          rescue File::Error
            # Best-effort like atomic_move's EPERM-only tolerance: non-root
            # can't chown, and the rename still lands correct-mode content.
          end
          if bits = lstat_mode_bits(dest)
            File.chmod(path, bits)
          end
        end
      rescue File::Error
        # Stat/chmod failed (broken dest?) - proceed without preservation.
      end
    end

    # basic.py atomic_move's post-rename creating block: a destination that
    # did not exist before the move is reset to 0666 & ~umask even when the
    # staging temp carried another mode - remote_src copystat()s the source
    # file's mode onto it, which only describes an overwritten dest (issue
    # #3961).
    private def chmod_created_dest(dest : String, creating : Bool) : Nil
      File.chmod(dest, 0o666 & ~creation_umask) if creating
    end

    # The src real's atomic_move crash details echo: a content/src copy's
    # module was handed the action plugin's staged `.source<ext>` (see
    # BasePlugin#staged_src_echo), while a remote_src copy mkstemps its own
    # `tmp` + 8-random candidate NEXT TO dest and moves that (copy.py's
    # remote_src branch), so its crash names that shape instead.
    private def atomic_move_src_echo(dest : String) : String
      if true?(@params["remote_src"]?)
        File.join(File.dirname(dest), "tmp#{ansible_tmp_random(8)}")
      else
        staged_src_echo(dest)
      end
    end

    # The [Errno N] text the way Python's str(OSError) renders it, from the
    # failing call's own errno - the kernel's wording ("Device or resource
    # busy" onto a bind mount, "Operation not permitted" for a sticky
    # directory, ...) is what real echoed, and os.rename's OSError repr
    # carries the byte paths it was called with.
    private def rename_errno_text(ex : File::Error, from_path : String, to_path : String? = nil) : String
      errno = ex.os_error
      base = errno.is_a?(Errno) ? "[Errno #{errno.value}] #{errno.message}" : ex.message.to_s
      return "#{base}: #{PluginHelpers::FileAttrs.python_bytes_repr(from_path)} -> #{PluginHelpers::FileAttrs.python_bytes_repr(to_path)}" if to_path
      "#{base}: #{PluginHelpers::FileAttrs.python_bytes_repr(from_path)}"
    end

    # The crash shape for every atomic_move failure: real's module crash
    # wrapper joins the raise's message with its underlying OSError the way
    # _text_utils.concat_message does (outer message's trailing period
    # stripped, ": " between), and ResultDisplay splits the pair back out
    # under "<<< caused by >>>" via its failed-final-rename rule - the same
    # shapes template.cr/blockinfile.cr/lineinfile.cr/authorized_key.cr ride
    # for their own rename ladders. The checksum rides because copy's action
    # plugin backfills it into any result lacking one (issue #1841).
    private def atomic_move_crash(detail : String, cause_text : String, content_sha1 : String) : PluginResult
      joined = "#{detail.rstrip(". ")}: #{cause_text}"
      result = PluginResult.module_crash(joined, key_order: RENAME_CRASH_KEY_ORDER)
      result.extra["checksum"] = JSON::Any.new(content_sha1)
      result
    end

    # AnsibleModule.atomic_move's rename ladder (module_utils/basic.py): on
    # one of the workaround errnos, a stage mkstemp'd NEXT to dest
    # (`.ansible_tmp` + an 8-char Python-tempfile run + dest's own basename
    # - the name matters for output parity, the crash detail names it), the
    # staged content moved into it, then the final rename into place. When
    # even that cannot land (EBUSY onto a container's bind-mounted
    # /etc/resolv.conf, issue #1841, or EPERM onto a foreign-owned dest in a
    # root-owned sticky directory) real crashes the whole MODULE with
    # "Unable to make ... failed final rename from ..." rather than
    # reporting a softer local failure. unsafe_writes keeps real's escape
    # hatches: a direct in-place dest write for the stage-creation and move
    # failures, and - real's inner handler is EBUSY-only there - the final
    # rename. nil on success.
    private def atomic_move_workaround(temp_file : String, dest : String, content : String,
                                       content_sha1 : String, keep_dest_attrs : Bool,
                                       secontext : Array(String?)?, first_error : File::Error) : PluginResult?
      src_echo = atomic_move_src_echo(dest)
      errno = first_error.os_error.try(&.value)
      unless errno && ATOMIC_MOVE_WORKAROUND_ERRNOS.includes?(errno)
        return atomic_move_crash(
          "Could not replace #{PythonRepr.string(dest)} with #{PluginHelpers::FileAttrs.python_bytes_repr(src_echo)}.",
          rename_errno_text(first_error, src_echo, dest), content_sha1)
      end

      stage_path = File.join(File.dirname(dest), ".ansible_tmp#{ansible_tmp_random(8)}#{File.basename(dest)}")
      begin
        File.write(stage_path, "")
      rescue err : File::Error
        if true?(@params["unsafe_writes"]?)
          return unsafe_write_fallback(content, dest, secontext)
        end
        return atomic_move_crash(
          "The destination directory #{PythonRepr.string(File.dirname(dest))} is not writable by the current user.",
          rename_errno_text(err, stage_path), content_sha1)
      end

      begin
        FileUtils.mv(temp_file, stage_path)
      rescue err : File::Error
        File.delete(stage_path) if File.exists?(stage_path)
        if true?(@params["unsafe_writes"]?)
          return unsafe_write_fallback(content, dest, secontext)
        end
        return atomic_move_crash(
          "Failed to replace #{PythonRepr.string(dest)} with #{PluginHelpers::FileAttrs.python_bytes_repr(src_echo)}.",
          rename_errno_text(err, src_echo, stage_path), content_sha1)
      end

      apply_dest_attrs(stage_path, dest) if keep_dest_attrs
      begin
        File.rename(stage_path, dest)
      rescue err : File::Error
        File.delete(stage_path) if File.exists?(stage_path)
        if true?(@params["unsafe_writes"]?) && err.os_error.try(&.value) == Errno::EBUSY.value
          return unsafe_write_fallback(content, dest, secontext)
        end
        return atomic_move_crash(
          "Unable to make #{PluginHelpers::FileAttrs.python_bytes_repr(src_echo)} into to #{PythonRepr.string(dest)}, failed final rename from #{PythonRepr.string(stage_path)}.",
          rename_errno_text(err, stage_path, dest), content_sha1)
      end
      nil
    end

    # `validate:` support - Ansible's copy: supports it like template::
    # stage the content in a temp file under Dir.tempdir (TMPDIR, else
    # /tmp), run the validate command against the staged file, then move
    # it into place. Returns {failure: PluginResult?, staged: String?} -
    # failure is set on error, staged the temp path the content travelled
    # through. Without validate: this delegates to #atomic_write.
    # Failure shape: copy.py's validate site (fail_json(msg="failed to
    # validate", exit_status=rc, stdout=out, stderr=err)) plus the action
    # plugin's checksum injection, stdout/stderr unstripped with their
    # _lines splitters (live-verified vs 2.19.11).
    private def write_with_optional_validate(content : String, dest : String, content_sha1 : String, keep_dest_attrs : Bool = true, src_mode : Int32? = nil) : {failure: PluginResult?, staged: String?}
      validate_cmd = @params["validate"]?
      unless validate_cmd
        return atomic_write(content, dest, content_sha1, keep_dest_attrs, src_mode)
      end

      # copy.py's own gate before anything runs: fail_json(msg="validate
      # must contain %s: <cmd>") when the command has no %s to
      # substitute the temp path into (same wording this engine's
      # assemble/blockinfile/lineinfile/replace plugins already carry;
      # template.cr's copy-module path carries the same check).
      # The checksum rides because this failure is a MODULE result the
      # copy ACTION plugin post-processes: its `if not
      # module_return.get('checksum')` fills local_checksum (the source
      # file's sha1) into any result lacking one, failed ones included,
      # and the template action delegates to the same copy action - the
      # displayed fatal is {"changed": false, "checksum": "<sha1>",
      # "msg": ...} (live-verified vs 2.19.11, kpg playbook
      # 000021-copy-chaos).
      unless validate_cmd.includes?("%s")
        return {failure: PluginResult.new(changed: false, failed: true, msg: "validate must contain %s: #{validate_cmd}", checksum: content_sha1, key_order: FAILED_CHECKSUM_KEY_ORDER), staged: nil}
      end

      temp_file = File.join(Dir.tempdir, ".krikri-playbook-copy-#{Random::Secure.hex(8)}.tmp")
      begin
        # SECURITY: the content lands at 0600 and the staging mode is
        # applied immediately after the write (before validate: runs, so a
        # read-only mode still gets a file that could be opened for the
        # bytes) - see BasePlugin#write_staging_temp. That mode is the
        # task's numeric mode:, else 0666 & ~umask; an existing dest's own
        # mode only goes on after validation succeeds (see below), because
        # that is the order real ansible's atomic_move uses.
        write_staging_temp(temp_file, content, staging_temp_mode(dest, 0o666, preserve_dest_mode: false, src_mode: src_mode))
      rescue ex
        File.delete(temp_file) if File.exists?(temp_file)
        return {failure: PluginResult.new(changed: false, failed: true, msg: "Failed to write temporary file: #{ex.message}"), staged: nil}
      end

      validation = PluginHelpers::ValidateCommand.run(validate_cmd, temp_file, task_environment)
      unless validation[:ok]
        # Real copy.py: fail_json(msg="failed to validate", exit_status=rc,
        # stdout=out, stderr=err) - the raw, unstripped streams and the
        # exit status ride in the result; the Ansible module does NOT keep
        # the staged content around (do_cleanup_files runs on failure).
        # A validator that never started fails inside run_command instead,
        # before that branch (see PluginHelpers::ValidateCommand).
        File.delete(temp_file) if File.exists?(temp_file)
        return {failure: PluginHelpers::ValidateCommand.copy_failure(validation, content_sha1), staged: nil}
      end

      # atomic_move's keep_dest_attrs half: copy.py hands its staged source
      # to atomic_move, which chowns it to an existing dest's owner/group and
      # shutil.copystat()s that dest's mode over it before the rename - so an
      # overwrite carrying no mode: keeps the replaced file's mode (issue
      # #1806). Applied AFTER validate:, so a validator still reads the
      # task's mode rather than the dest's.
      if keep_dest_attrs
        apply_dest_attrs(temp_file, dest)
      end

      # atomic_move's own context capture: this staged temp is mv'd in as
      # the dest's new inode, so the dest must be relabelled to what the
      # write was meant to land on (issue #911) - read BEFORE the move.
      creating = !File.exists?(dest)
      secontext = prewrite_selinux_context(dest, keep_dest_attrs)
      begin
        File.rename(temp_file, dest)
      rescue ex : File::Error
        if failure = atomic_move_workaround(temp_file, dest, content, content_sha1, keep_dest_attrs, secontext, ex)
          File.delete(temp_file) if File.exists?(temp_file)
          return {failure: failure, staged: nil}
        end
      end
      chmod_created_dest(dest, creating)
      apply_creating_dest_group(dest) if creating

      if failure = relabel_written_file(dest, secontext)
        return {failure: failure, staged: nil}
      end

      {failure: nil, staged: temp_file}
    end

    # Create backup of file
    private def backup_if_requested(dest : String) : String?
      return nil unless true?(@params["backup"]?) && File.exists?(dest)
      create_backup(dest)
    end

    private def create_backup(path : String) : String
      # Ansible's backup_local uses LOCAL time (time.localtime), not
      # UTC (live-verified vs 2.19.11: a backup taken at 19:12 EDT is
      # named ...@19:12:40~, not ...@23:12:40~).
      timestamp = Time.local.to_s("%Y-%m-%d@%H:%M:%S")
      # Ansible's backup_local inserts the
      # process PID between path and timestamp, not a random number:
      # `<path>.<pid>.<yyyy-mm-dd@hh:mm:ss>~`. The plugin daemon reuses one
      # pid for a whole play, so it comes from PluginInvocation (unique per
      # module run) instead of Process.pid - otherwise a loop's same-second
      # backups all land on one name and overwrite each other.
      backup_path = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"

      begin
        File.copy(path, backup_path)
      rescue File::Error
        # Backup failed, continue anyway
      end

      backup_path
    end

    # Apply file attributes (owner, group, mode). Returns true if anything
    # actually changed on disk (so the identical-content callers can report
    # `changed` like Ansible when they reconcile an attribute), false when
    # nothing was stale. A refused chown/chgrp/chmod syscall is NOT a
    # false: it raises (AttributeSyscallError/AttributeSyscallCrash), the
    # task failure basic.py's setters produce.
    private def apply_file_attributes(path : String, mode_override : String? = nil) : Bool
      before = File.info?(path, follow_symlinks: false)

      # Set mode (permissions). All-digit strings parse as octal,
      # leading zero or not (`mode: "640"` and `mode: "0640"` are
      # identical); symbolic modes (`u+x`, `a+x`, ...) go to the real
      # chmod binary like file.cr's apply_mode.
      if mode = (mode_override || @params["mode"]?)
        begin
          chmod_path(path, mode)
        rescue ex : File::Error
          raise AttributeSyscallCrash.new(PluginHelpers::FileAttrs.os_error_text(ex, path)) unless chmod_error_ignored?(ex)
        end
      end

      # Apply owner/group via File.chown (see #apply_owner_group).
      apply_owner_group(path)

      after = File.info?(path, follow_symlinks: false)
      return false unless before && after
      before.permissions != after.permissions ||
        before.owner_id != after.owner_id ||
        before.group_id != after.group_id
    end

    # set_owner_if_different/set_group_if_different for one path: resolve
    # the task's own owner:/group: (an explicit empty or unresolvable
    # value raises OwnerLookupFailure, exactly like basic.py's fail_json -
    # the callers rescue it into the module's failure shape) and chown
    # when either was given. Returns whether the ownership actually
    # changed, which is what copy.py's chown_path/chown_recursive OR into
    # the result's changed. *check_only* is basic.py's own --check
    # behaviour: compare, report, and skip the chown.
    private def apply_owner_group(path : String, check_only : Bool = false) : Bool
      before = File.info?(path, follow_symlinks: false)
      uid = -1_i64
      gid = -1_i64

      if owner = @params["owner"]?
        uid = resolve_owner_uid(owner)
      end

      if group = @params["group"]?
        gid = resolve_group_gid(group)
      end

      return false if uid == -1 && gid == -1
      if check_only
        return false unless before
        return (uid != -1 && before.owner_id.to_s != uid.to_s) ||
          (gid != -1 && before.group_id.to_s != gid.to_s)
      end

      if uid != -1 && (before.nil? || before.owner_id.to_s != uid.to_s)
        begin
          File.chown(path, uid: uid, gid: -1)
        rescue ex : File::Error
          raise AttributeSyscallError.new(PluginHelpers::FileAttrs::Attr::Owner, path, ex)
        end
      end

      if gid != -1 && (before.nil? || before.group_id.to_s != gid.to_s)
        begin
          File.chown(path, uid: -1, gid: gid)
        rescue ex : File::Error
          raise AttributeSyscallError.new(PluginHelpers::FileAttrs::Attr::Group, path, ex)
        end
      end

      after = File.info?(path, follow_symlinks: false)
      return false unless before && after
      before.owner_id != after.owner_id || before.group_id != after.group_id
    end

    # The chmod OSErrors basic.py's set_mode_if_different quietly ignores:
    # ENOENT/ELOOP on any path (a broken symlink). Every other errno is
    # re-raised there, killing the module (see #AttributeSyscallCrash).
    private def chmod_error_ignored?(ex : File::Error) : Bool
      errno = ex.os_error
      return false unless errno
      errno.in?(Errno::ENOENT, Errno::ELOOP)
    end

    # SHA1 of a file's bytes - the algorithm Ansible's `checksum:`
    # param (and its result field) uses. Unreadable files read as ""
    # (never matches a provided checksum, so the copy proceeds/fails
    # like Ansible's own missing-src handling would).
    private def sha1_of(path : String) : String
      Digest::SHA1.hexdigest(File.read(path))
    rescue File::Error
      ""
    end

    # The user's `checksum:` in the form copy.py compares it: Ansible's
    # argspec coerces the module's `checksum` through its type='str'
    # conversion before the module body sees it (str(True) -> "True"), so
    # a non-string literal like the sonos_stream role's `checksum: true`
    # (issue #404) compares against - and reports under expected_checksum
    # as - the capitalised Python text, not the demoted wire text "true".
    # Nil for absent and for Python-falsy "" (copy.py's `if checksum`).
    private def expected_checksum_param : String?
      given = if native = non_string_param("checksum")
                Krikri.python_str_scalar(native)
              else
                @params["checksum"]?.presence
              end
      given.presence
    end

    # copy.py's checksum failure - verbatim msg, the ACTUAL source hash
    # under `checksum` (not the action plugin's local_checksum, which
    # never gets injected into a module result that already carries one)
    # and the user's text under `expected_checksum`. `actual` is nil for a
    # directory source: copy.py only hashes `os.path.isfile(src)`, so its
    # fail_json carries the Python None under `checksum`.
    private def checksum_mismatch_failure(actual : String?, expected : String) : PluginResult
      PluginResult.new(
        changed: false,
        failed: true,
        msg: "Copied file does not match the expected checksum. Transfer failed.",
        checksum: actual ? JSON::Any.new(actual) : JSON::Any.new(nil),
        expected_checksum: expected
      )
    end

    # follow: true - write through a dest: symlink to the file it points at
    # rather than replacing the symlink (the default follow: false replaces
    # the link itself, since File.rename replaces the link, not its target;
    # live-verified vs ansible-core 2.19.4).
    private def resolve_follow(dest : String) : String
      return dest unless true?(@params["follow"]?)
      return dest unless File.symlink?(dest)
      File.realpath(dest)
    rescue File::Error
      # A dangling symlink has no realpath - write to the literal path
      # (the rename will replace the dangling link, like follow: false).
      dest
    end

    # Ansible's copy writes atomically: content goes to a temp file NEXT TO
    # dest (same filesystem), an existing dest's permissions (and owner/
    # group, best-effort) are copied onto it when *keep_dest_attrs*, then
    # it is renamed into place. `checksum:` is verified against the written
    # temp before the rename, leaving dest untouched on mismatch.
    # unsafe_writes: true is the escape hatch when the rename fails
    # (EPERM/EBUSY on docker-mounted files, ...): write dest directly in
    # place; on a normal filesystem the rename succeeds and nothing changes.
    # Returns {failure, staged}: failure set on error, staged the temp path
    # the bytes travelled through.
    # *keep_dest_attrs* mirrors copy.py's atomic_move invocation
    # (`keep_dest_attrs=not remote_src`): with remote_src: true an existing
    # dest takes the policy's default context instead of keeping its own
    # (issue #911) and the temp carries *src_mode* (the source file's mode)
    # rather than the dest's.
    private def atomic_write(content : String, dest : String, content_sha1 : String, keep_dest_attrs : Bool = true, src_mode : Int32? = nil) : {failure: PluginResult?, staged: String?}
      creating = !File.exists?(dest)
      temp_file = File.join(File.dirname(dest), ".krikri-playbook-copy-#{Random::Secure.hex(8)}.tmp")
      # atomic_move's context capture, BEFORE the rename (issue #911).
      secontext = prewrite_selinux_context(dest, keep_dest_attrs)
      begin
        # SECURITY: the content lands at 0600 (owner-only, narrower than
        # any final mode) and the final mode (the task's numeric mode:,
        # else the dest's preserved mode, else 0666 & ~umask) is applied
        # right after - see BasePlugin#write_staging_temp. Ansible writes
        # first and chmods afterwards too (copy.py's atomic_move): a temp
        # settled to a read-only mode before the write cannot be opened by
        # its own non-root owner.
        File.write(temp_file, content, perm: 0o600)

        # Ownership of an existing dest is still reconciled onto the temp
        # before the rename - but only in atomic_move's keep_dest_attrs
        # branch; a remote_src copy keeps the mode and owner its own
        # staging gave it. chown must precede chmod: Linux clears setuid/
        # setgid on chown, and Ansible's atomic_move chowns before copystat's
        # mode copy for that reason.
        if keep_dest_attrs
          begin
            if !File.symlink?(dest) && (info = File.info?(dest, follow_symlinks: false))
              begin
                File.chown(temp_file, uid: info.owner_id.to_i, gid: info.group_id.to_i)
              rescue File::Error
                # Best-effort: non-root can't chown; the rename still
                # yields a correct file with this process's ownership.
              end
            end
          rescue File::Error
            # Stat itself failed (broken dest?) - proceed without
            # ownership preservation.
          end
        end
        File.chmod(temp_file, staging_temp_mode(dest, 0o666, preserve_dest_mode: keep_dest_attrs, src_mode: src_mode))
      rescue ex
        return {failure: PluginResult.new(changed: false, failed: true, msg: "Failed to write temporary file: #{ex.message}"), staged: nil}
      end

      if given_checksum = expected_checksum_param
        actual = sha1_of(temp_file)
        unless actual == given_checksum
          File.delete(temp_file) if File.exists?(temp_file)
          return {failure: checksum_mismatch_failure(actual, given_checksum), staged: nil}
        end
      end

      begin
        File.rename(temp_file, dest)
      rescue ex : File::Error
        if failure = atomic_move_workaround(temp_file, dest, content, content_sha1, keep_dest_attrs, secontext, ex)
          File.delete(temp_file) if File.exists?(temp_file)
          return {failure: failure, staged: nil}
        end
      end
      chmod_created_dest(dest, creating)
      apply_creating_dest_group(dest) if creating

      if failure = relabel_written_file(dest, secontext)
        return {failure: failure, staged: nil}
      end

      {failure: nil, staged: temp_file}
    end

    # unsafe_writes: the non-atomic fallback - write dest directly, in
    # place. Returns nil on success, or a failed PluginResult.
    private def unsafe_write_fallback(content : String, dest : String, secontext : Array(String?)? = nil) : PluginResult?
      # Same umask-default contract as #atomic_write's temp file: 0666 &
      # ~umask for a new file, existing file's mode untouched (opening an
      # existing file for writing never changes its mode, so there is no
      # window to close in that case). A new dest gets the bytes at 0600
      # first and its final mode right after - see
      # BasePlugin#write_staging_temp (read-only modes can only be applied
      # after the write).
      if File.exists?(dest)
        File.write(dest, content, perm: 0o600)
      else
        write_staging_temp(dest, content, staging_temp_mode(dest, 0o666, preserve_dest_mode: false))
      end
      relabel_written_file(dest, secontext)
    rescue ex
      PluginResult.new(changed: false, failed: true, msg: "Failed to write #{dest} (unsafe_writes fallback): #{ex.message}")
    end

    # attributes:/attr: - chattr-style flags (e.g. "+i" for immutable),
    # Ansible's `attributes` param and its `attr` alias. Parsed
    # into the leading operator ('+'/'-', defaulting to '=' when bare)
    # plus the flag letters themselves - Ansible's
    # set_attributes_if_different in the Ansible module does exactly
    # this split before comparing. Mirrors file.cr's proven
    # implementation exactly (same helper names, same semantics).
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

    # Whether the attributes: param reports changed, mirroring
    # Ansible's set_attributes_if_different exactly: changed when the
    # current lsattr flag string differs from the requested flag letters
    # OR the request is '-'-prefixed - in which case chattr is re-run
    # and changed reported UNCONDITIONALLY, even when the flag being
    # removed isn't actually set (ansible/ansible#33745). See file.cr's
    # own attr_changed? for the full live-verified rationale.
    private def attr_changed?(path : String) : Bool
      parsed = attr_args
      return false unless parsed
      mod, flags = parsed
      return false if flags.empty?
      return false unless chattr_binary
      (current_attr_flags(path) || "") != flags || mod == '-'
    end

    # Applies the attributes: param via the real chattr binary and fails
    # the task (like Ansible's fail_json(msg='chattr failed')) when
    # chattr exits nonzero or writes to stderr. Returns {changed,
    # failure}: changed is true when chattr actually ran (it reported
    # changed via attr_changed? above), failure a failed PluginResult.
    # A host without chattr reports ok (see BasePlugin#chattr_binary).
    private def apply_attr(path : String) : {Bool, PluginResult?}
      return {false, nil} unless attr_changed?(path)
      chattr = chattr_binary || return {false, nil}

      parsed = attr_args
      return {false, nil} unless parsed
      mod, flags = parsed

      result = remote_exec("#{shell_single_quote(chattr)} #{mod}#{flags} #{shell_single_quote(path)}")
      if result[:exit_code] != 0 || !result[:stderr].strip.empty?
        return {false, PluginResult.new(changed: false, failed: true, msg: "chattr failed - Error while setting attributes: #{result[:stdout]}#{result[:stderr]}")}
      end

      {true, nil}
    end

    # seuser:/serole:/setype:/selevel: - the SELinux file context.
    # Parsing, the desired-context merge and the chcon itself live in
    # BasePlugin's shared helpers (the same ones file/template/stat use),
    # so a context change is DETECTED here rather than blindly re-applied:
    # real's set_context_if_different reports changed only when the merged
    # context differs, and a secontext-only copy rerun is `ok`
    # (live-verified vs 2.21.6 on a Rocky 9 guest). Failure shape:
    # basic.py's fail_json(msg='invalid selinux context: <err>',
    # new_context=, cur_context=, input_was=) plus the dest's stat block.
    private def apply_selinux_context(path : String, checksum : String? = nil) : {Bool, PluginResult?}
      pending = pending_secontext_change(path)
      return {false, nil} unless pending
      current, desired = pending

      # basic.py's set_context_if_different returns changed BEFORE calling
      # lsetfilecon in check mode, so a --check run reports the pending
      # context change and writes nothing.
      return {true, nil} if @check_mode

      if err = set_selinux_context(path, desired)
        failure = selinux_context_failure(path, err, current, desired, secontext_input_was)
        # The copy ACTION plugin injects local_checksum into any result
        # lacking one, failures included (see #atomic_write's own note).
        failure.extra["checksum"] = JSON::Any.new(checksum) if checksum
        return {false, failure}
      end

      {true, nil}
    end

    # remote_src's equal-content check-mode result. Unlike the local flows,
    # real runs the copy MODULE here (no action-plugin checksum shortcut),
    # and its exit-time set_fs_attributes_if_different compares owner:/
    # group:/mode: even under --check - reporting `changed` when they
    # differ and failing an unresolvable name with the module's own
    # fail_json(path=..., msg=...) shape: no dest echo, no checksum, and
    # none of file.py's "Create group up to this point" warning, which only
    # the file module emits. Live-verified against ansible-core 2.21.6.
    private def remote_src_check_mode_result(dest : String, src : String, src_md5 : String, src_sha1 : String) : PluginResult
      changed = false
      begin
        if File.exists?(dest) && (info = File.info?(dest, follow_symlinks: false))
          changed = check_mode_attrs_differ?(dest, info)
        end
      rescue ex : OwnerLookupFailure
        return owner_lookup_failure(ex, dest)
      end

      result = PluginResult.new(
        changed: changed,
        failed: false,
        dest: dest,
        src: src,
        md5sum: src_md5,
        checksum: src_sha1,
        key_order: CHANGED_KEY_ORDER
      )
      add_path_info(result, dest)
      result
    end

    # Combined attribute reconciliation for every path copy touches, in
    # Ansible's own set_fs_attributes_if_different order: SELinux context
    # first, then owner/group/mode (#apply_file_attributes), then the
    # chattr flags. Returns {changed,
    # failure}: changed true when anything actually changed on disk,
    # failure a failed PluginResult when an unresolvable owner:/group:
    # name or the chattr/chcon call itself errored (all fail the task
    # like Ansible - none is silently swallowed the way a chmod/chown
    # EPERM is).
    private def apply_extended_attributes(path : String, checksum : String? = nil, mode_override : String? = nil) : {Bool, PluginResult?}
      # set_context_if_different is basic.py's FIRST setter - it runs
      # before owner/group/mode/attributes, so its failure (and its diff
      # entry) precedes theirs.
      secontext_changed, failure = apply_selinux_context(path, checksum)
      return {false, failure} if failure

      changed = begin
        apply_file_attributes(path, mode_override: mode_override)
      rescue ex : OwnerLookupFailure
        # Ansible's set_owner_if_different fails with fail_json(path=path,
        # ...), and _return_formatted's add_path_info grafts the stat block
        # onto the FAILURE result (live-verified vs 2.21.6, issue #670).
        # path FIRST, then the stat block, then the action-injected checksum.
        return {false, owner_lookup_failure(ex, path, checksum)}
      rescue ex : AttributeSyscallError
        return {false, attribute_failure(ex, checksum)}
      rescue ex : AttributeSyscallCrash
        return {false, PluginResult.module_crash(ex.detail, include_detail: false)}
      end

      attr_changed, failure = apply_attr(path)
      return {false, failure} if failure
      changed = true if attr_changed
      changed = true if secontext_changed

      {changed, nil}
    end

    # basic.py's set_owner_if_different/set_group_if_different fail_json
    # for a refused chown/chgrp syscall: the bare "chown failed"/"chgrp
    # failed" msg, the OSError text under `exception` (chown only - see
    # FileAttrs.syscall_exception), the failing path and, through
    # fail_json's own _return_formatted -> add_path_info, that path's stat
    # block. The copy action then injects its local_checksum into any
    # result lacking one, failed results included - the same shape as the
    # owner:/group: LOOKUP failures above.
    private def attribute_failure(ex : AttributeSyscallError, checksum : String?) : PluginResult
      failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::FileAttrs.syscall_msg(ex.attr),
        path: ex.path
      )
      if exception = PluginHelpers::FileAttrs.syscall_exception(ex.attr, ex.path, ex.original)
        failure.extra["exception"] = JSON::Any.new(exception)
      end
      add_path_info(failure, ex.path)
      failure.extra["checksum"] = JSON::Any.new(checksum) if checksum
      failure
    end

    # The exit-time attribute reconciliation a remote_src directory copy
    # runs on the task's dest (see its call site in
    # #handle_directory_copy): copy.py substitutes directory_mode for the
    # task's mode: when the copied destination is a directory, applies
    # the whole file_args set in basic.py's order, and under --check only
    # compares (each setter returns "changed" and skips the write).
    private def apply_directory_exit_attributes(dest : String) : {Bool, PluginResult?}
      mode_override = @params["directory_mode"]?.presence
      unless @check_mode
        return apply_extended_attributes(dest, nil, mode_override)
      end

      info = File.info?(dest, follow_symlinks: false)
      return {false, nil} unless info

      begin
        {check_mode_attrs_differ?(dest, info, mode_override), nil}
      rescue ex : OwnerLookupFailure
        {false, owner_lookup_failure(ex, dest)}
      end
    end

    # directory_mode: - the mode given to directories copy CREATES
    # (never pre-existing ones, never the copied files themselves).
    private def apply_directory_mode(path : String, directory_mode : String) : Nil
      chmod_path(path, directory_mode)
    rescue File::Error
      # Mode setting failed, continue anyway - matches
      # #apply_file_attributes' own convention.
      nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::CopyPlugin.new(config)
plugin.run
