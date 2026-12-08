#!/usr/bin/env crystal

require "json"
require "digest/md5"
require "digest/sha1"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/surrogate_escape"

module Krikri
  # Template plugin - writes pre-rendered template content to files
  #
  # This plugin ONLY works with action plugins.
  # The template_action_plugin reads and renders the template on the controller,
  # then sends the rendered content to this plugin to write to the remote.
  #
  # Parameters:
  #   content (required): Pre-rendered template content from action plugin
  #   dest (required): Destination path on remote host
  #   owner (optional): File owner
  #   group (optional): File group
  #   mode (optional): File permissions (octal or symbolic)
  #   backup (optional): Create backup before overwriting
  #   validate (optional): Command to validate file before moving to dest
  #   check_mode (optional): Dry-run mode
  #   follow (optional, default False): write through a symlink at dest
  #     instead of replacing the symlink with a regular file
  #   force (optional, default True): overwrite dest when it exists with
  #     different content
  #   newline_sequence (consumed by the controller-side action plugin,
  #     passed through harmlessly): "\n"/"\r"/"\r\n"
  #   output_encoding (optional, default utf-8): encoding used to WRITE
  #     dest (the source template is always read as utf-8)
  #   attributes/attr (optional): chattr-style file flags
  #   seuser/serole/setype/selevel (optional): SELinux context parts -
  #     graceful no-op on non-SELinux hosts, real chcon when enabled
  #   unsafe_writes (optional, default False): allow a non-atomic,
  #     in-place write when the destination directory is not writable
  #
  # This is a simplified version that delegates all rendering to the action plugin.
  class TemplatePlugin < BasePlugin
    # ansible.builtin.template's `type: bool` options that real forwards
    # to the copy module for validation, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.template).
    # trim_blocks/lstrip_blocks are deliberately absent: the template
    # ACTION plugin consumes them before the module sees any args, so
    # Ansible never argspec-validates them (live-verified against
    # ansible-core 2.19.11: `trim_blocks: blah` renders fine).
    # `follow` is absent for the same reason: the action plugin reads it
    # through boolean(value, strict=False) and passes the COERCED boolean
    # to the copy module it delegates to (template.py), so a spelling real
    # would reject never reaches that module's spec - `follow: hcsjhk`
    # deploys the template (live-verified vs 2.19.11), and paired with a
    # typo'd option it is that typo which fails the task. Validated
    # by BasePlugin#validate_bool_params! - see its block comment.
    protected def bool_params : Array(String)
      %w[backup force unsafe_writes]
    end

    # Ansible.builtin.template's registered-result key orders (the
    # template ACTION plugin delegates to the copy module, so the module
    # result is copy-shaped; live-verified vs 2.19.11 via `{{ r | to_json }}`
    # on registered template: tasks - the -v dump sorts alphabetically):
    #
    # - changed path (fresh and backup: alike): diff, dest, src, md5sum,
    #   checksum, changed (, backup_file), then the add_path_info stat
    #   block and failed: false - identical to copy's changed order.
    #   `src` is Ansible's staged .source.txt tempfile path; krikri echoes
    #   the rendered-source path the action plugin sent along
    #   (_rendered_from_template).
    # - equal-content rerun: diff, path, changed, the stat block, then
    #   the checksum and dest echo - copy's unchanged order.
    # - force: false against an existing dest: ONLY {dest, src, changed}
    #   (live-verified; no msg, no stat fields) - copy's noop order.
    # - check-mode would-change: the action-level bare {diff, changed}
    #   (live-verified) - copy's check order.
    private CHANGED_KEY_ORDER   = %w[diff dest src md5sum checksum changed backup_file uid gid owner group mode state secontext size failed]
    private UNCHANGED_KEY_ORDER = %w[diff path changed uid gid owner group mode state secontext size checksum dest failed]
    private NOOP_KEY_ORDER      = %w[dest src changed failed]
    private CHECK_KEY_ORDER     = %w[diff changed failed]
    # - atomic_move's failed final rename: the copy-module crash result
    #   carries the rendered content's sha1 the way its own write result
    #   already did, then the msg the raise composed (live-verified fatal
    #   dump on the EBUSY: {"changed": false, "checksum": "...", "msg":
    #   "Task failed: Module failed: Unable to make ..."}).
    private RENAME_CRASH_KEY_ORDER = %w[changed checksum msg]
    # - owner:/group: lookup failure in the copy module's attribute
    #   application (template: delegates to copy, and the chown/chgrp
    #   fail_json carries the rendered content's checksum plus
    #   add_path_info's stat block for dest - no dest/src on this failure
    #   path; live-verified fatal dump vs ansible 2.19, issue #514, whose
    #   display sorts alphabetically: changed, checksum, gid, group, mode,
    #   msg, owner, path, size, state, uid).
    private ATTR_FAIL_KEY_ORDER = %w[changed checksum gid group mode msg owner path size state uid]

    # A refused owner:/group: syscall (EPERM for an unprivileged user,
    # EACCES, ...). basic.py's set_owner_if_different/set_group_if_different
    # fail_json(path=..., msg='chown failed'/'chgrp failed',
    # exception=...) for it, so the task fails instead of the unchanged
    # ok this plugin used to report.
    class AttributeSyscallError < Exception
      getter attr : PluginHelpers::FileAttrs::Attr
      getter original : File::Error
      getter path : String

      def initialize(@attr : PluginHelpers::FileAttrs::Attr, @path : String, @original : File::Error)
        super(original.message || "file syscall failed")
      end
    end

    # A chmod OSError basic.py's set_mode_if_different re-raises (only a
    # broken link's ENOENT/ELOOP is caught): the module dies with an
    # uncaught exception, so the controller reports the generic
    # "Task failed: Module failed: <errno text>" brief with no module
    # result at all.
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
      result = execute_template
      # Real template's wire result ALWAYS carries a `diff` key - an empty
      # LIST when no diff data was computed (live-verified vs 2.19.11 at
      # -vvv, run and --check alike; the display layer strips it below
      # -vvv). A real diff payload (diff mode) keeps the computed content.
      if result.diff.nil? && !result.failed?
        result.diff = JSON::Any.new([] of JSON::Any)
      end
      result
    end

    private def execute_template : PluginResult
      # Get destination (required)
      dest = @params["dest"]?
      unless dest
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: dest"
        )
      end
      # A non-string YAML literal dest (`dest: true`) is coerced through
      # Python str() by Ansible's action plugin - bools render as
      # "True"/"False" (live-verified: Ansible writes a file literally named
      # "True"; int/float spellings already match the demoted text). See
      # NON_STRING_PARAM_PREFIX.
      if native = non_string_param("dest")
        dest = Krikri.python_str_scalar(native)
      end

      # AnsibleModule validates bool-typed params at module setup,
      # after the required-args gate (see BasePlugin#validate_bool_params!).
      # Under --check Ansible's copy action plugin returns as soon as it sees
      # the checksums differ (copy.py:288-293) and otherwise dispatches the
      # file module with copy's copy-only options stripped, so the copy
      # spec never runs and cannot reject anything (live-verified vs
      # 2.19.11: `template: backup: notabool` under --check reports
      # changed, not a bool error). Same rule as the controller-side gate
      # in TaskExecutor#argspec_validation_result.
      validate_bool_params! unless @check_mode
      dest = expand_tilde(dest)

      # Ansible.builtin.template, like copy: a dest that signals a
      # directory (an existing directory, or an explicit trailing "/")
      # gets the template's own basename appended - the rendered file
      # lands at <dest>/<basename of src>, not on the directory path
      # itself. _rendered_from_template is the controller-side src path
      # the action plugin sends along (src itself is stripped before
      # upload), so its basename is the real template filename. Found
      # benchmarking l3d.unbound, whose config-fragment tasks pass
      # `dest: /etc/unbound/unbound.conf.d/` - previously the raw
      # slash-terminated dest reached the final move and failed with
      # "Not a directory" where Ansible succeeded.
      dest_signaled_dir = dest.ends_with?('/')
      if (template_src = @params["_rendered_from_template"]?.presence) && (Dir.exists?(dest) || dest_signaled_dir)
        dest = File.join(dest, File.basename(template_src))
      end

      # follow: (Ansible's copy-writer semantics, default False):
      # when True, a symlink at dest: is written THROUGH - the symlink's
      # target gets the rendered content and the symlink itself stays -
      # while the default replaces the symlink with a regular file.
      # Live-verified against ansible-core 2.19.4: follow=true writes the
      # target (link still a link afterwards), follow=false replaces the
      # link. Resolution happens BEFORE the identical-content check so
      # idempotency compares against the target's content, matching
      # Ansible's own comparison of the followed path's checksum. A
      # dangling symlink is deliberately NOT resolved (File.exists?
      # returns false for one) - Ansible's default path unlinks and
      # replaces it, which the move below does anyway.
      if true?(@params["follow"]?) && File.symlink?(dest) && File.exists?(dest)
        dest = File.realpath(dest)
      end

      # Get content (required - should come from action plugin)
      content = @params["content"]?
      unless content
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: content. This plugin requires the template_action_plugin to render the template on the controller first."
        )
      end

      # output_encoding: Ansible's template module writes the
      # rendered content to dest in this encoding (default utf-8; the
      # source template is always READ as utf-8, so this only shapes the
      # write). Verified byte-level against ansible-core 2.19.4:
      # output_encoding=latin-1 with a template containing "é" writes
      # the single byte 0xe9 (not UTF-8's 0xc3 0xa9), and an unknown
      # codec name fails the task ("unknown encoding: ..."). Crystal
      # strings are UTF-8 internally, so the write-time conversion is
      # String#encode into a byte slice; idempotency and checksums are
      # computed over the encoded bytes, not the UTF-8 string, so a
      # latin-1-written file re-runs as ok/changed: false.
      output_encoding = @params["output_encoding"]?.presence || "utf-8"
      content_bytes, encoding_error = encode_output(content, output_encoding)
      if encoding_error
        return PluginResult.new(changed: false, failed: true, msg: encoding_error)
      end
      if @params["_template_surrogate_escape"]?.presence && output_encoding.downcase.delete("-") == "utf8"
        # The source template was not valid UTF-8, so the content carries
        # one private-use twin per undecodable byte (see the action
        # plugin's read). Python writes it with
        # to_bytes(errors='surrogate_or_replace'), which resolves to
        # surrogateescape on py3 - the bytes land exactly as they were
        # read, so idempotency and the reported checksums must see them
        # too (live-verified vs 2.21.6, issue #1531).
        content_bytes = Krikri::SurrogateEscape.encode(content)
      end

      # Calculate MD5 of the encoded content (see output_encoding above);
      # the RESULT's checksum is Ansible's SHA1 of the dest content.
      content_md5 = Digest::MD5.hexdigest(content_bytes)
      content_sha1 = Digest::SHA1.hexdigest(content_bytes)

      # Get existing content for diff and idempotency - read as raw
      # BYTES, not File.read: a file previously written in a non-UTF-8
      # output_encoding is not valid UTF-8, and decoding it would either
      # raise or corrupt the comparison. The diff still needs text (best
      # effort - invalid bytes are skipped, which only affects the
      # cosmetic diff for non-UTF-8 output, never the write).
      existing_content = ""
      existing_bytes = Slice(UInt8).empty
      if File.exists?(dest)
        begin
          existing_bytes = File.open(dest, "rb", &.getb_to_end)
          # Only a dest that is not already valid UTF-8 may go through the
          # encoding-conversion decode: String.new with an encoding routes
          # through iconv, and with invalid: :skip Crystal opens the
          # converter as "UTF-8//IGNORE" - glibc's iconv then silently
          # DROPS a byte at each internal buffer boundary even for input
          # that is already valid UTF-8 (observed: 4 single characters
          # vanished from a 4.3 KB dest, corrupting the --diff "before"
          # side with typos that exist in no file). Valid UTF-8 (the
          # overwhelming common case) is copied byte-for-byte instead; the
          # iconv skip path stays only for the non-UTF-8 output_encoding
          # files it was written for.
          decoded = String.new(existing_bytes)
          existing_content = decoded.valid_encoding? ? decoded : String.new(existing_bytes, "UTF-8", invalid: :skip)
        rescue
          # File exists but can't read - continue anyway
        end
      end

      # force: (Ansible's copy-writer default True): when dest
      # already exists and force: is explicitly false, Ansible leaves
      # the file untouched and reports plain
      # ok/changed: false - NOT a failure (live-verified against
      # ansible-core 2.19.4). force: false only guards an OVERWRITE of an
      # EXISTING file - it never blocks the initial CREATE of a dest that
      # doesn't exist yet (Ansible's copy.py only takes this branch
      # inside its own `if os.path.exists(dest)` check). Missing the
      # `File.exists?(dest)` guard here (copy.cr's own #handle_file_copy
      # already has it, at the `unless force` check nested inside `if
      # File.exists?(dest)`) meant a template: task with force: false
      # skipped creating a BRAND NEW dest on its very first cold run,
      # reporting "File already exists" for a file that never existed
      # (round 811059/812xxx, cchurch.uwsgi's own `uwsgi_conf_force:
      # false` default) - Ansible creates it fine.
      if File.exists?(dest) && !true?(@params["force"]?, default: true)
        # Ansible's result here is ONLY {dest, src, changed} - no msg key at
        # all (live-verified vs 2.19.11 via a registered result: src is
        # the rendered-source path, here the action plugin's
        # _rendered_from_template). The old "File already exists" msg was
        # an extra success key Ansible does not emit.
        return PluginResult.new(
          changed: false,
          failed: false,
          dest: dest,
          src: @params["_rendered_from_template"]?.presence || "template",
          key_order: NOOP_KEY_ORDER
        )
      end

      # Check if content is identical (idempotency)
      changed = true
      if File.exists?(dest)
        existing_md5 = Digest::MD5.hexdigest(existing_bytes)
        if existing_md5 == content_md5
          # Content is identical - no change needed!
          changed = false
        end
      end

      # Ansible's copy module (template: shares it) unconditionally
      # replaces a SYMLINK at dest with a regular file when follow: is
      # not set - even when the link's target already has identical
      # content (copy.py's `checksum_src != checksum_dest or
      # os.path.islink(b_dest)` write condition, which forces the write
      # branch for ANY symlink). Live-verified against ansible-core
      # 2.19.4: a symlink dest with byte-identical target content still
      # reports changed: true and ends up a regular file.
      if !true?(@params["follow"]?) && File.symlink?(dest)
        changed = true
      end

      # Generate diff if in diff mode and content changed
      diff_data = nil
      if @diff_mode && changed
        # Real template's diff headers (live-verified vs 2.19.11): the
        # before side is `before: <dest>` when the dest file already
        # exists and bare `before` when it does not; the after side is
        # `after:` plus the staged copy of the source the module rendered
        # (here: krikri's resolved source path).
        # The payload is a one-entry LIST (copy's action builds it), the
        # headers stay bare, and a dest that did not exist contributes no
        # before_header at all - only the empty `before`. Real's
        # after_header is the controller's staged temp copy of the source
        # (a per-run /tmp path), so the resolved source name is used here.
        # Template delegates to copy's action plugin, so its diff comes
        # from _get_diff_data too: a binary or oversized side must collapse
        # to that side's skip marker (the callback prints "diff skipped:
        # source/destination file appears to be binary") instead of
        # embedding the bytes - hence the shared helper rather than an
        # inline entry (issue #1618).
        src_name = @params["_rendered_from_template"]? || "template"
        diff_data = JSON::Any.new([action_plugin_diff_entry(existing_content, content, dest, src_name)])
      end

      # CHECK MODE: Report what would change
      if @check_mode
        if changed
          return PluginResult.new(
            changed: true,
            failed: false,
            diff: diff_data,
            key_order: CHECK_KEY_ORDER
          )
        end
        # Ansible's equal-content check run still executes a module (the
        # early check-mode return in copy's action plugin only fires on a
        # checksum MISMATCH) - the FILE module, whose owner:/group: lookups
        # and attribute comparison run in check mode too. So this branch
        # keeps the module's dest/checksum echo like the real run does
        # (live-verified vs 2.19.11 via a registered result), and can also
        # fail an unknown group:/owner: or report a stale attribute as
        # changed (issue #1678). The changed branch above is the
        # action-level early return: no dest there.
        return check_mode_attrs_result(dest, content_sha1, UNCHANGED_KEY_ORDER)
      end

      # If content is identical, just update attributes if requested - and
      # report changed if that reconciliation actually fixed anything. This
      # used to hardcode changed: false even when apply_file_attributes had
      # just fixed a stale mode/owner/group - the same identical-content
      # bug as copy.cr's (found on bitintheskud.ansible-role-ecs-agent:
      # anything re-breaking the mode between runs made the task silently
      # report ok forever while fixing it on disk; Ansible reports
      # `changed` once, then ok - live-verified against ansible-core 2.19).
      unless changed
        # Read the attribute diff BEFORE applying: real's file-module call
        # records the state it found at entry (and its registered result's
        # `diff` is that DICT, not the content-diff list).
        attribute_diff = file_attribute_diff(dest)
        begin
          attributes_fixed = apply_file_attributes(dest)
        rescue ex : AttributeSyscallError
          return attribute_failure(ex, content_sha1)
        rescue ex : AttributeSyscallCrash
          return PluginResult.module_crash(ex.detail, include_detail: false)
        rescue ex : OwnerLookupFailure
          # Real's copy module (template: delegates to it) fails the
          # chown/chgrp lookup with the module's own fail_json result -
          # rendered-content checksum plus the stat block for dest - not
          # the generic attribute-failure wrapper (live-verified vs
          # ansible 2.19, issue #514).
          if owner_group_lookup_failure?(ex)
            result = PluginResult.new(
              changed: false,
              failed: true,
              msg: ex.message || "owner lookup failed",
              checksum: content_sha1,
              path: dest,
              key_order: ATTR_FAIL_KEY_ORDER
            )
            add_path_info(result, dest)
            return result
          end
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Failed to apply file attributes: #{ex.message}"
          )
        end
        result = PluginResult.new(
          changed: attributes_fixed,
          failed: false,
          diff: attribute_diff,
          dest: dest,
          checksum: content_sha1,
          key_order: UNCHANGED_KEY_ORDER
        )
        add_path_info(result, dest)
        result.extra["path"] = JSON::Any.new(dest)
        return result
      end

      # Content will change - create backup if requested
      backup_file = ""
      if true?(@params["backup"]?) && File.exists?(dest)
        backup_file = create_backup(dest)
      end

      # Ansible's template/copy modules do NOT create a missing
      # destination directory - they fail with this exact message
      # ("Destination directory X does not exist"). This plugin used to
      # silently `Dir.mkdir_p` it instead, diverging from Ansible
      # only when the parent genuinely didn't exist yet (the common case
      # - dest already inside an existing dir like /etc/nginx - never hit
      # this path). Found benchmarking bertvv.mariadb's own "Add official
      # MariaDB repository (yum)" task templating into /etc/yum.repos.d
      # on Ubuntu, where that directory never exists: Ansible
      # refused the task; krikri quietly created the directory and wrote
      # the file, reporting `changed` where Ansible reported
      # `failed`.
      # dest is already resolved past the directory-signal step above, so
      # a trailing-"/" dest has its basename appended before this check.
      dest_dir = File.dirname(dest)
      unless Dir.exists?(dest_dir)
        if dest_signaled_dir
          begin
            # Real creates the missing directory through copy.py's
            # `dest.endswith(os.sep)` makedirs branch (template's action
            # plugin runs the copy module with _original_basename) and
            # applies owner:/group:/directory_mode: to what it created -
            # not a bare mkdir (round 5210220
            # Azulinho.azulinho-yum-repo-epel).
            create_missing_dest_dir(dest_dir, @params["owner"]?, @params["group"]?, @params["directory_mode"]?)
          rescue ex : OwnerLookupFailure
            raise ex
          rescue ex
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "Failed to create destination directory #{dest_dir}: #{ex.message}"
            )
          end
        else
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Destination directory #{dest_dir} does not exist",
            checksum: content_sha1,
            key_order: ["diff", "failed", "msg", "checksum"]
          )
        end
      end

      # Ansible's copy module (template: shares it) pre-checks the
      # destination directory's writability and fails with exactly
      # "Destination <dir> not writable" when it isn't - live-verified
      # against ansible-core 2.19.4, including the observable effect:
      # a read-only directory containing a WRITABLE file fails the task
      # by default (the atomic temp-file+rename cannot work without
      # directory write permission), and unsafe_writes: true bypasses
      # the check, falling back to a direct, non-atomic in-place write
      # (Ansible's _unsafe_writes). Note the check is on the
      # DIRECTORY, not the file: a writable dir with an
      # existing-file-dest proceeds normally.
      unless true?(@params["unsafe_writes"]?)
        unless File::Info.writable?(dest_dir)
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Destination #{dest_dir} not writable"
          )
        end
      end

      # Stage the rendered candidate where Ansible stages its own: a
      # per-run directory under the remote user's ~/.ansible/tmp
      # (Ansible's remote_tmp default), named
      # ansible-tmp-<epoch>-<pid>-<random> like Ansible's, holding the
      # candidate as `.source` plus dest's extension so a validator that
      # keys off the file extension sees the same name it does under
      # Ansible (cupsd.conf -> .source.conf). The location is
      # independently observable through validate: - issue #615
      # (robertdebock.cups): real ansible-playbook's
      # `validate: cupsd -t -c %s` fails with exit_status 1 and empty
      # output because cupsd's AppArmor profile (via
      # abstractions/user-tmp) denies cupsd opening the staged candidate
      # under ~/.ansible/tmp, while krikri's /tmp staging - which that
      # same profile does allow - validated and reported changed.
      # Staging where Ansible stages means krikri hits the same denial
      # instead of passing where Ansible fails. The earlier
      # dest-adjacent staging (bertvv.dhcp round 312's dhcpd diverged
      # the same way) had itself been a fix for a real cross-device
      # `File.rename` failure (konstruktoid-hardening's "Configure sshd
      # using sshd_config.d" task writing /usr/lib/tmpfiles.d/ssh.conf
      # from a /tmp stage), and that hazard is still live with a home
      # stage - home is just as free to sit on its own mount - so the
      # move ladder below still falls back through `FileUtils.mv`
      # (stdlib), which copies across devices instead of failing.
      run_dir = ansible_tmp_run_dir
      temp_file = File.join(run_dir, ".source#{File.extname(dest)}")

      begin
        begin
          # Ansible creates its own per-run tmp dir 0700 (the remote_tmp
          # convention its cleanup and validators both assume).
          FileUtils.mkdir_p(run_dir, mode: 0o700)
          # SECURITY: the rendered bytes land at 0600 and the final mode is
          # applied right after, still before validate: and the move - see
          # BasePlugin#write_staging_temp. The final mode is an existing
          # dest's own mode when there is one (the way Ansible's
          # atomic_move preserves it), 0666 & ~umask narrowed by the
          # task's numeric mode: for a fresh dest - the rename carries the
          # temp's mode onto dest. Preserving the dest's mode matters for
          # package-shipped 0600 configs: nickjj.monit templates
          # /etc/monit/monitrc with no mode:, and monit refuses to start
          # on 0644 ("control file ... permission 0644 is wrong"), which
          # fails the role's service: state=started task. Applying the
          # mode before the write (the old shape) breaks every read-only
          # mode: the non-root owner cannot open its own temp (issue
          # #1385).
          # Write the OUTPUT-ENCODED bytes (see output_encoding above) -
          # not the UTF-8 string.
          write_staging_temp(temp_file, content_bytes, staging_temp_mode(dest, 0o666))
        rescue ex
          return PluginResult.new(
            changed: false,
            failed: true,
            msg: "Failed to write temporary file: #{ex.message}"
          )
        end

        # Validate if requested
        if validate_cmd = @params["validate"]?
          # copy.py's own gate before anything runs:
          # fail_json(msg="validate must contain %s: <cmd>") when the
          # command has no %s to substitute the temp path into (same
          # wording this engine's assemble/blockinfile/lineinfile/replace
          # plugins already carry). The checksum rides because the
          # template action delegates to the copy action, whose
          # `if not module_return.get('checksum')` fills local_checksum
          # (the rendered content's sha1) into any result lacking one,
          # failed ones included - same shape as the "failed to
          # validate" result below (live-verified vs 2.19.11).
          unless validate_cmd.includes?("%s")
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "validate must contain %s: #{validate_cmd}",
              checksum: content_sha1,
              key_order: ["diff", "failed", "msg", "checksum"]
            )
          end
          validation = validate_file(temp_file, validate_cmd)
          unless validation[:ok]
            # Real copy.py's validate site (the template module runs
            # through it): fail_json(msg="failed to validate",
            # exit_status=rc, stdout=out, stderr=err) - the raw streams
            # and the exit status ride in the result, checksum is the
            # rendered content's sha1 the action plugin already computed,
            # and stdout_lines/stderr_lines come from _return_formatted's
            # own splitter (live-verified vs ansible-playbook 2.19.11 on
            # `template: ... validate: /bin/false %s`: {"changed": false,
            # "checksum": "<sha1>", "exit_status": 1, "msg": "failed to
            # validate", "stderr": "", "stderr_lines": [], "stdout": "",
            # "stdout_lines": []}). The previous "Validation failed:
            # <merged output> (rendered content left at ...)" wording is
            # this plugin's own borrow - found via robertdebock.cups's
            # own "Configure cups" task (round 1500129). Nothing staged
            # outlives the run either way: real's do_cleanup_files
            # removes its own tmpdir even after a failed validate:, and
            # the ensure below mirrors that.
            stdout = validation[:stdout]
            stderr = validation[:stderr]
            return PluginResult.new(
              changed: false,
              failed: true,
              msg: "failed to validate",
              checksum: content_sha1,
              exit_status: validation[:rc],
              stdout: stdout,
              stdout_lines: stdout.empty? ? [] of String : stdout.chomp.split("\n"),
              stderr: stderr,
              stderr_lines: stderr.empty? ? [] of String : stderr.chomp.split("\n")
            )
          end
        end

        # Move temp file to destination, mirroring Ansible's
        # atomic_move fallback ladder. The optimistic step is a rename of
        # the home-staged file onto dest (atomic, replaces dest INODE -
        # including replacing a symlink at dest, Ansible's default
        # follow=false semantics). When rename can't work - the
        # ~/.ansible/tmp stage sitting on a different mount from dest is
        # exactly the cross-device case a /tmp stage always was (and the
        # whole reason staging ever moved off dest_dir was a cross-device
        # "Invalid cross-device link", see temp_file's comment above) -
        # Ansible falls back to staging NEXT TO dest (mkstemp in the dest
        # directory, same filesystem) and renaming from there. Doing that
        # explicitly matters: a naive copy-onto-dest fallback (e.g.
        # FileUtils.mv's own cross-device path) OPENS dest for writing,
        # which follows a symlink - a dest symlink would get its target
        # overwritten instead of replaced, silently diverging from
        # Ansible's follow=false (and silently "succeeding" where
        # Ansible's follow default writes a real file).
        # Ansible's atomic_move chowns the staged file to an existing
        # dest's uid/gid before the rename, so e.g. Debian's redis:redis
        # /etc/redis/redis.conf stays readable by its service.
        # When even the dest-directory stage's rename cannot land (EBUSY
        # replacing /etc/hosts - a container bind mount - being the
        # observed real case), real crashes the whole MODULE rather than
        # reporting the failure locally; final_rename_crash_result below
        # mirrors that.
        begin
          if !File.symlink?(dest) && (info = File.info?(dest, follow_symlinks: false))
            File.chown(temp_file, uid: info.owner_id.to_i, gid: info.group_id.to_i)
          end
        rescue File::Error
          # Best-effort: non-root can't chown.
        end

        # atomic_move's context capture, read BEFORE the move: the staged
        # inode replaces dest's, so the dest has to be relabelled to the
        # context the write was meant to land on (issue #911).
        secontext = prewrite_selinux_context(dest)

        begin
          File.rename(temp_file, dest)
        rescue
          # Real's stage file is mkstemp'd next to dest: .ansible_tmp + an 8-char
          # random run (Python's tempfile alphabet: lowercase/digits/underscore,
          # live sample "rhd5b4_i" in the EBUSY crash below) + dest's own
          # basename. The name matters for output parity - the crash detail
          # names the stage path it renamed from - while the staged candidate
          # above keeps Ansible's own `.source` name inside a per-run dir the
          # ensure removes on every path, and no fatal message ever echoes it.
          stage_path = File.join(dest_dir, ".ansible_tmp#{ansible_tmp_random(8)}#{File.basename(dest)}")
          stage_failed = false
          begin
            File.write(stage_path, "")
            FileUtils.mv(temp_file, stage_path)
          rescue ex
            stage_failed = true
            File.delete(stage_path) if File.exists?(stage_path)
            File.delete(temp_file) if File.exists?(temp_file)
            if true?(@params["unsafe_writes"]?)
              if failure = unsafe_write_dest(dest, content_bytes)
                return failure
              end
            else
              return PluginResult.new(
                changed: false,
                failed: true,
                msg: "Failed to replace #{dest} with the rendered template: #{ex.message}"
              )
            end
          end
          unless stage_failed
            begin
              File.rename(stage_path, dest)
            rescue ex
              File.delete(stage_path) if File.exists?(stage_path)
              File.delete(temp_file) if File.exists?(temp_file)
              if true?(@params["unsafe_writes"]?)
                if failure = unsafe_write_dest(dest, content_bytes)
                  return failure
                end
              else
                # Real's atomic_move crashes the whole module here rather
                # than reporting a softer failure (issue #304: EBUSY onto
                # /etc/hosts, a container bind mount).
                return final_rename_crash_result(ex, stage_path, dest, content_sha1)
              end
            end
          end
        end
      ensure
        # Real removes its per-run tmp dir on every path - do_cleanup_files
        # `rm -f -r`s it even after a failed validate: - so the staged
        # candidate never outlives the run.
        FileUtils.rm_rf(run_dir)
      end

      # atomic_move's trailing relabel (issue #911), after every landing
      # path above: the plain rename, the dest-adjacent stage rename and
      # the unsafe_writes in-place write all end up here.
      if failure = relabel_written_file(dest, secontext)
        return failure
      end

      # Set ownership and permissions (may raise a real, specific
      # failure - chattr/chcon - that must reach the user, mirroring
      # file.cr's own handling)
      begin
        apply_file_attributes(dest)
      rescue ex : AttributeSyscallError
        return attribute_failure(ex, content_sha1)
      rescue ex : AttributeSyscallCrash
        return PluginResult.module_crash(ex.detail, include_detail: false)
      rescue ex : OwnerLookupFailure
        # Same copy-module fail_json shape as the identical-content branch
        # above (live-verified vs ansible 2.19, issue #514).
        if owner_group_lookup_failure?(ex)
          result = PluginResult.new(
            changed: false,
            failed: true,
            msg: ex.message || "owner lookup failed",
            checksum: content_sha1,
            path: dest,
            key_order: ATTR_FAIL_KEY_ORDER
          )
          add_path_info(result, dest)
          return result
        end
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: ex.message || "Failed to apply file attributes"
        )
      rescue ex
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: ex.message || "Failed to apply file attributes"
        )
      end

      result = PluginResult.new(
        changed: true,
        failed: false,
        diff: diff_data,
        dest: dest,
        # Ansible's src is the staged rendered-source tempfile (.source.txt,
        # live-verified); krikri echoes the rendered-source path the
        # action plugin passed along for exactly this purpose.
        src: @params["_rendered_from_template"]?.presence || "template",
        checksum: content_sha1,
        md5sum: content_md5,
        key_order: CHANGED_KEY_ORDER
      )
      result.extra["backup_file"] = JSON::Any.new(backup_file) unless backup_file.empty?
      add_path_info(result, dest)
      result
    end

    # The fatal shape for the final rename real's atomic_move cannot land
    # (raise AnsibleModuleError inside module_utils/basic.py's ladder):
    # 2.19 renders the crash as "Task failed: Module failed: <detail>" in
    # the [ERROR] headline, the fatal msg AND the block, where the block
    # then splits at the errno text it pre-joined with
    # _text_utils.concat_message's own ": " join - the same shape
    # assemble.cr/mount.cr emit for their own uncaught module crashes.
    # checksum rides right after `changed` too (live-verified fatal dump
    # on the EBUSY: {"changed": false, "checksum": "<sha1>", "msg": "Task
    # failed: Module failed: Unable to make ..."}), because this is the
    # copy module writing dest and its own result dict already carried
    # both when the ladder died.
    private def final_rename_crash_result(ex : Exception, stage : String, dest : String, content_sha1 : String) : PluginResult
      detail = "Unable to make b'#{module_tmp_source_path}' into to '#{dest}', " \
               "failed final rename from '#{stage}': #{rename_errno_text(ex, stage, dest)}"
      result = PluginResult.module_crash(detail, key_order: RENAME_CRASH_KEY_ORDER)
      result.extra["checksum"] = JSON::Any.new(content_sha1)
      result
    end

    # The [Errno N] text the way Python str(OSError) renders it, from the
    # rename's own errno - never spelled out: the wording the kernel hands
    # back (EBUSY's "Device or resource busy" onto a bind mount, EISDIR's
    # "Is a directory" onto a directory dest, ...) is what real echoed.
    private def rename_errno_text(ex : Exception, stage : String, dest : String) : String
      errno = ex.is_a?(File::Error) ? ex.os_error : nil
      reason = if errno.is_a?(Errno)
                 "[Errno #{errno.value}] #{errno.message}"
               else
                 ex.message.to_s
               end
      "#{reason}: b'#{stage}' -> b'#{dest}'"
    end

    # The b_src the crash detail echoes: real's module staged the rendered
    # content as <remote_tmp>/ansible-tmp-<epoch>-<pid>-<random>/source.
    # Only the head must match real - the run-unique tail is masked in
    # comparisons (see copy.cr's own staged_src_echo for the same
    # convention on its success-path echo).
    private def module_tmp_source_path : String
      File.join(ansible_tmp_run_dir, "source")
    end

    # The per-run tmp directory real's action plugin creates on the
    # target before the module runs:
    # ~/.ansible/tmp/ansible-tmp-<epoch float>-<pid>-<random>, under the
    # remote user's home (Ansible's remote_tmp default). Both the crash
    # detail's echoed source path and template:'s own validate staging
    # sit inside one, so both must name it the same way.
    private def ansible_tmp_run_dir : String
      random = Random.rand(100_000_000_000_000..999_999_999_999_999)
      expand_tilde("~/.ansible/tmp/ansible-tmp-#{sprintf("%.7f", Time.local.to_unix_f)}-#{Process.pid}-#{random}")
    end

    # A random run of `count` characters out of Python's tempfile candidate
    # alphabet (lowercase/digits/underscore - the live crashes' "rhd5b4_i", "x_7y_jt2").
    private ANSI_TMP_RANDOM_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789_"

    private def ansible_tmp_random(count : Int) : String
      String.build(count) do |io|
        count.times { io << ANSI_TMP_RANDOM_CHARS[Random::Secure.rand(ANSI_TMP_RANDOM_CHARS.size)] }
      end
    end

    # Real's _unsafe_writes fallback at the ladder's exit (both renames'
    # rescues reach it): a direct, non-atomic in-place write of dest - the
    # only path that works when the DEST DIRECTORY isn't writable (the
    # writability pre-check normally fails this first without
    # unsafe_writes:). Preserves dest's inode, so hardlinks to it see the
    # new content. nil on success.
    private def unsafe_write_dest(dest : String, content_bytes : Bytes) : PluginResult?
      begin
        # An existing dest's mode is untouched by opening it for writing; a
        # fresh one gets the bytes at 0600 and its final mode right after -
        # see BasePlugin#write_staging_temp.
        if File.exists?(dest)
          File.write(dest, content_bytes, perm: 0o600)
        else
          write_staging_temp(dest, content_bytes, staging_temp_mode(dest, 0o666, preserve_dest_mode: false))
        end
        nil
      rescue ex
        PluginResult.new(
          changed: false,
          failed: true,
          msg: "Failed to write destination file (unsafe_writes): #{ex.message}"
        )
      end
    end

    # Create backup of existing file
    private def create_backup(path : String) : String
      # Ansible's backup_local (used by the template action's copy
      # module too) inserts the process PID between path and timestamp
      # and stamps LOCAL time - not a random number, not UTC
      # (live-verified vs 2.19.11).
      timestamp = Time.local.to_s("%Y-%m-%d@%H:%M:%S")
      # PluginInvocation, not Process.pid: the plugin daemon reuses one pid
      # for a whole play (see its own comment).
      backup_path = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"

      begin
        File.copy(path, backup_path)
        backup_path
      rescue
        # Backup failed, continue anyway
        ""
      end
    end

    # Validate file with command. Keeps stdout and stderr SEPARATE and
    # unstripped - real copy.py's run_command result feeds them straight
    # into fail_json(stdout=out, stderr=err), so a validator that writes
    # its explanation to stderr (sshd -T, nginx -t, cupsd -t, ...) must
    # land in the result's stderr key with an empty stdout, not merged
    # into one blob.
    private def validate_file(path : String, validate_cmd : String) : NamedTuple(ok: Bool, rc: Int32, stdout: String, stderr: String)
      cmd = ansible_validate_command(validate_cmd, path)
      out_io = IO::Memory.new
      err_io = IO::Memory.new

      result = Process.run(
        "/bin/sh",
        ["-c", cmd],
        output: out_io,
        error: err_io
      )

      {ok: result.exit_code == 0, rc: result.exit_code, stdout: out_io.to_s, stderr: err_io.to_s}
    end

    # OwnerLookupFailure reaches this plugin with Ansible's basic.py text
    # ("chown failed: failed to look up user <name>" / "chgrp failed:
    # failed to look up group <name>"); the copy-module fail_json shape
    # above applies only to that pair, not to other attribute errors.
    private def owner_group_lookup_failure?(ex : OwnerLookupFailure) : Bool
      PluginHelpers::FileAttrs.lookup_failure?(ex.message || "")
    end

    # Apply file attributes (owner, group, mode). Returns true if anything
    # actually changed on disk (so the identical-content caller can report
    # `changed` like Ansible when it reconciles an attribute), false when
    # nothing was stale. A refused chown/chgrp/chmod syscall raises the
    # task failure basic.py's setters produce instead of answering false.
    private def apply_file_attributes(path : String) : Bool
      before = File.info?(path, follow_symlinks: false)

      # SELinux context runs FIRST, matching the order of Ansible's
      # set_fs_attributes_if_different (set_context_if_different ->
      # owner -> group -> mode -> attributes) and file.cr's own
      # apply_single_file_attributes, which this mirrors.
      secontext_will_change = !pending_secontext_change(path).nil?
      apply_secontext(path)

      # owner/group/mode. The names resolve first (so an unknown
      # user/group raises the same "chown/chgrp failed: failed to look
      # up ..." text Ansible's basic.py fails with, live-verified vs
      # 2.19.11); a REFUSED chown/chgrp syscall then raises
      # AttributeSyscallError instead of being swallowed, because
      # basic.py's setters fail_json(path=..., msg='chown failed',
      # exception=...) on it - the old code shelled out to chown/chgrp
      # with stdout, stderr AND the exit status all discarded, so a
      # template task whose group: named a nonexistent group silently
      # reported changed where real fails the task
      # (gokev.motd-splash round 5210000: `group: wheel` on Ubuntu -
      # ansible "chgrp failed: failed to look up group wheel", krikri
      # changed=1).
      apply_owner_group(path)
      apply_mode(path, @params["mode"]?)

      # attributes: (chattr flags) runs LAST, matching file.cr's own
      # attribute-application order.
      attr_will_change = attr_changed?(path)
      apply_attr(path)

      after = File.info?(path, follow_symlinks: false)
      if before && after
        return true if before.permissions != after.permissions ||
                       before.owner_id != after.owner_id ||
                       before.group_id != after.group_id
      end
      secontext_will_change || attr_will_change
    end

    # basic.py's set_owner_if_different/set_group_if_different: resolve
    # the requested name (an unresolvable one raises OwnerLookupFailure
    # from the resolvers), compare, and only then chown - an
    # already-correct owner never reaches the syscall, which is exactly
    # why real doesn't fail on a read-only filesystem or a non-root run
    # against its own file. A refused syscall raises
    # AttributeSyscallError - lchown's EPERM for a target owner the
    # running user may not hand the file to.
    private def apply_owner_group(path : String) : Nil
      current = File.info?(path, follow_symlinks: false)

      if owner = @params["owner"]?
        uid = resolve_owner_uid(owner)
        if current.nil? || current.owner_id.to_s != uid.to_s
          begin
            File.chown(path, uid: uid, gid: -1)
          rescue ex : File::Error
            raise AttributeSyscallError.new(PluginHelpers::FileAttrs::Attr::Owner, path, ex)
          end
        end
      end

      return unless group = @params["group"]?
      gid = resolve_group_gid(group)
      if current.nil? || current.group_id.to_s != gid.to_s
        begin
          File.chown(path, uid: -1, gid: gid)
        rescue ex : File::Error
          raise AttributeSyscallError.new(PluginHelpers::FileAttrs::Attr::Group, path, ex)
        end
      end
    end

    # basic.py's set_mode_if_different mode step: all-digit strings parse
    # as octal (leading zero or not), anything symbolic goes to the real
    # chmod binary. An OSError other than a broken link's ENOENT/ELOOP is
    # reraised by basic.py, which kills the module (AttributeSyscallCrash).
    private def apply_mode(path : String, mode : String?) : Nil
      return unless mode
      if mode =~ /\A0?[0-7]{3,4}\z/
        begin
          File.chmod(path, mode.to_i(8))
        rescue ex : File::Error
          errno = ex.os_error
          unless errno && errno.in?(Errno::ENOENT, Errno::ELOOP)
            raise AttributeSyscallCrash.new(PluginHelpers::FileAttrs.os_error_text(ex, path))
          end
        end
      else
        Process.run("chmod", [mode, path], output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
    end

    # fail_json(path=..., msg='chown failed'/'chgrp failed',
    # exception=...): the bare msg, the OSError text (chown only), the
    # failing path and its stat block, plus the rendered content's sha1
    # the template action injects into any result lacking one.
    private def attribute_failure(ex : AttributeSyscallError, content_sha1 : String) : PluginResult
      result = PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::FileAttrs.syscall_msg(ex.attr),
        checksum: content_sha1,
        path: ex.path,
        key_order: ATTR_FAIL_KEY_ORDER
      )
      if exception = PluginHelpers::FileAttrs.syscall_exception(ex.attr, ex.path, ex.original)
        result.extra["exception"] = JSON::Any.new(exception)
      end
      add_path_info(result, ex.path)
      result
    end

    # output_encoding: encodes the rendered content into the requested
    # target encoding, returning the bytes plus an error message (nil on
    # success). Ansible writes with Python's codec stack
    # (errors='surrogate_or_strict' - an unencodable character or an
    # unknown codec name fails the task); Crystal strings are UTF-8
    # internally, so this goes through String#encode. The name search
    # tries a few normalizations because codec-naming conventions differ
    # (Ansible's documented example "latin-1" is
    # "latin1"/"ISO-8859-1" to iconv).
    private def encode_output(content : String, output_encoding : String) : {Slice(UInt8), String?}
      return {content.to_slice, nil} if output_encoding.downcase == "utf-8" || output_encoding.downcase == "utf8"

      candidates = {
        output_encoding,
        output_encoding.delete("-_"),
        output_encoding.upcase,
        output_encoding.delete("-").upcase,
      }
      encoding_error = nil
      candidates.each do |candidate|
        begin
          return {content.encode(candidate), nil}
        rescue ex : ArgumentError
          encoding_error = ex.message
        end
      end
      {Slice(UInt8).empty, "unknown encoding: #{output_encoding}"}
    end

    # The methods below mirror plugins/file.cr's already-verified
    # implementations of Ansible's file-common args (attr:/
    # attributes: chattr flags, seuser:/serole:/setype:/selevel: SELinux
    # context parts) for a plugin that writes new file content rather
    # than only mutating metadata - deliberately duplicated rather than
    # abstracted, so the proven-correct file.cr behavior can't drift
    # under a shared abstraction.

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
    # dash-padding stripped. An lsattr failure (missing binary,
    # unsupported filesystem) is empty flags, not an error - matching
    # file.cr's reading of Ansible's get_file_attributes.
    private def current_attr_flags(path : String) : String
      result = remote_exec("lsattr -d #{shell_single_quote(path)}")
      return "" unless result[:exit_code] == 0
      fields = result[:stdout].strip.split
      return "" if fields.empty?
      fields[0].delete('-').strip
    end

    # Changed-check mirroring Ansible's set_attributes_if_different
    # (including its non-converging '-i' quirk, ansible/ansible#33745 -
    # see file.cr's attr_changed? for the full rationale).
    private def attr_changed?(path : String) : Bool
      parsed = attr_args
      return false unless parsed
      mod, flags = parsed
      return false if flags.empty?
      return false unless chattr_binary
      current_attr_flags(path) != flags || mod == '-'
    end

    # Applies the attr:/attributes: param via the real chattr binary,
    # failing the task (like Ansible's fail_json) when chattr exits
    # nonzero or writes to stderr. A host without chattr reports ok
    # (see BasePlugin#chattr_binary).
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
    # merging and chcon live in BasePlugin's shared helpers so file/
    # copy/stat handle the very same context shape. Here only the apply
    # wrapper remains, failing the task the way Ansible's
    # set_context_if_different does on a nonzero lsetfilecon return.
    private def apply_secontext(path : String) : Nil
      pending = pending_secontext_change(path) || return
      _current, desired = pending
      return if @check_mode
      return if set_selinux_context(path, desired).nil?
      raise "set selinux context failed"
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::TemplatePlugin.new(config)
plugin.run
