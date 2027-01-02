#!/usr/bin/env crystal

# assemble module (ansible.builtin.assemble) - concatenates fragment files
# from a `src` directory into one `dest` file, alphabetically by filename.
# `remote_src` defaults to true (unlike copy:/template:/unarchive:) - most
# real-world uses assemble fragments that were already templated/copied
# onto the target in an earlier task (e.g. a sudoers.d/ or sshd_config.d/
# style drop-in directory), reading `src` directly on whatever filesystem
# this process is actually running on (the remote target for a real SSH
# host, same as every other plugin - see native_stat's own comment on why
# plain File/Dir calls are always correct here). `remote_src: false`
# instead has TaskExecutor#stage_assemble_dir SCP the whole src directory
# tree up first, same pattern as copy:'s stage_directory_copy_source.
#
# Parameters:
#   src (required): directory containing fragment files
#   dest (required): file to assemble them into
#   delimiter (optional): inserted between fragments
#   regexp (optional): only fragments whose filename matches this regex
#   ignore_hidden (optional bool, default false): skip dotfiles
#   backup (optional bool, default false)
#   owner/group/mode (optional): applied to dest
#   validate (optional): shell command template containing %s, run against
#     the ASSEMBLED temp content before it's moved to dest; non-zero exit
#     fails the task without touching dest (real assemble.py's own
#     `validate % path` + module.run_command, matching copy.cr/replace.cr's
#     established %s-template convention in this codebase)
#   remote_src (optional bool, default true, accept-and-ignore):
#     Ansible's action plugin decides whether src needs transferring from
#     the controller first - krikri's own TaskExecutor#stage_assemble_dir
#     already handles the remote_src: false transfer case externally and
#     sets __cleanup_after_assemble so #execute's ensure removes the
#     staged tree, so this plugin itself always just reads src wherever
#     this process runs, matching remote_src: true's semantics inherently
#   decrypt (optional bool, default true, accept-and-ignore): vault
#     decryption is an action-plugin/controller-side concern with no
#     analogous step inside this plugin

require "json"
require "digest/md5"
require "digest/sha1"
require "file_utils"
require "../src/krikri/base_plugin"
require "../src/krikri/local_tmp"
require "../src/krikri/plugin_helpers/validate_command"
require "../src/krikri/plugin_helpers/python_pattern"
require "../src/krikri/plugin_helpers/file_attrs"
require "../src/krikri/plugin_helpers/ansible_splitlines"

module Krikri
  class AssemblePlugin < BasePlugin
    include PluginHelpers::FileAttrs

    # ansible.builtin.assemble's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.assemble). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    #
    # remote_src is deliberately ABSENT: Ansible's action plugin reads it
    # through boolean(remote_src, strict=False) FIRST and only dispatches
    # the assemble module when that answers True - i.e. only for
    # BOOLEANS_TRUE spellings/natives, where the module's own strict
    # type: bool conversion can then only ever succeed. Every other value
    # (falsy spellings, invalid strings like 'timjjr', explicit None,
    # native 2) takes the action's controller-side branch instead, so the
    # assemble module - and its strict remote_src conversion with it -
    # never runs at all (live-verified vs 2.19.11).
    #
    # ignore_hidden and decrypt consequently only reach the MODULE on that
    # BOOLEANS_TRUE remote_src path. On the controller-side branch the
    # action plugin consumes both itself - ignore_hidden as a plain Python
    # truthiness test (any non-empty string skips dotfiles), decrypt via
    # args.pop - and its clean-up loop strips both from the args it hands
    # the copy module, while backup/unsafe_writes DO survive into copy's
    # spec. So real Ansible accepts a non-boolean `ignore_hidden: judtft`
    # (or `decrypt:`) whenever remote_src is falsy: the task assembles and
    # reports changed, with no conversion error at all (live-verified vs
    # 2.19.11, issue #931).
    protected def bool_params : Array(String)
      return %w[backup unsafe_writes] if remote_src_delegated?
      %w[backup decrypt ignore_hidden unsafe_writes]
    end

    # The staged src tree TaskExecutor#stage_assemble_dir uploaded for a
    # remote_src:false target is removed whether assembly succeeded or failed
    # (stage_assemble_dir only sets __cleanup_after_assemble for that copy).
    def execute : PluginResult
      run_execute
    ensure
      cleanup_staged_src(@params["src"]?)
    end

    private def run_execute : PluginResult
      validate_bool_params!
      src = @params["src"]?
      dest = @params["dest"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: src") unless src
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: dest") unless dest

      delegated = remote_src_delegated?
      # The module's path-typed src/dest go through AnsibleModule's
      # check_type_path (expandvars then expanduser); the delegated branch's
      # copy module does the same for dest, while its src arrives already
      # resolved by the controller lookup.
      src = expand_tilde(expand_dollar_vars(src)) unless delegated
      dest = expand_tilde(expand_dollar_vars(dest))

      # remote_src the action plugin treats as falsy (boolean(strict=False)
      # - see Krikri.lenient_boolean_true? and the bool_params comment)
      # runs assemble's controller-side action plugin first - its isdir()
      # check is a plain AnsibleActionFail ("Source (..) is not a
      # directory", no "Module failed." chain segment). With the default
      # remote_src (or a BOOLEANS_TRUE value) the module itself reports
      # missing vs not-a-dir separately (assemble.py:232/235).
      unless Dir.exists?(src)
        if delegated
          return PluginResult.new(changed: false, failed: true, msg: "Source (#{src}) is not a directory",
            _ansible_action_level: true)
        end
        msg = File.exists?(src) ? "Source (#{src}) is not a directory" : "Source (#{src}) does not exist"
        return PluginResult.new(changed: false, failed: true, msg: msg)
      end

      ignore_hidden = ignore_hidden_effective?
      # A dest that is a directory fails at the module's sha1(dest) step
      # (assemble.py hashes dest before comparing) - before validate:
      # and before any write, on either branch.
      if Dir.exists?(dest)
        detail = "attempted to take checksum of directory: #{dest}"
        if delegated
          return PluginResult.new(changed: false, failed: true, msg: "Module failed: #{detail}",
            _ansible_error_detail: detail, _ansible_crash_context: true)
        end
        return PluginResult.new(changed: false, failed: true, msg: detail, _ansible_error_detail: detail)
      end

      # Real compiles the regexp before it ever lists fragments
      # (assemble.py:233-237 on the module path; the action's re.compile
      # on the controller-side branch) and fails an invalid pattern
      # outright (issue #2533).
      regexp_str = explicit_null_param?("regexp") ? nil : @params["regexp"]?
      regexp : Regex? = nil
      if regexp_str
        regexp, err = compile_regexp(regexp_str)
        if err
          if delegated
            return PluginResult.new(changed: false, failed: true, msg: "Task failed: #{err}",
              _ansible_error_detail: err, _ansible_action_level: true)
          end
          return PluginResult.new(changed: false, failed: true,
            msg: "Invalid Regexp (#{err}) in \"#{regexp_str}\"")
        end
      end

      # The module rejects a validate: without %s before reading any
      # fragment (assemble.py:239-240), even when dest already matches;
      # the delegated branch hands validate: to copy, whose identical
      # check runs only when the content actually changes.
      validate_cmd_raw = explicit_null_param?("validate") ? nil : @params["validate"]?
      if !delegated && validate_cmd_raw && !validate_cmd_raw.empty? && !validate_cmd_raw.includes?("%s")
        return PluginResult.new(changed: false, failed: true, msg: "validate must contain %s: #{validate_cmd_raw}")
      end

      assembled = assemble_fragments(src, ignore_hidden, regexp)
      return assembled if assembled.is_a?(PluginResult)
      content = assembled

      existing = File.exists?(dest) ? File.read(dest) : nil
      changed = existing != content
      check_mode = true?(@params["_ansible_check_mode"]?)
      diff_mode = true?(@params["_ansible_diff"]?)

      # assemble.py has no _diff support at all - it never sets a diff key,
      # so the module-side path (remote_src absent or truthy) prints no
      # diff even under --diff (issue #1452). Only the action plugin's
      # controller-side branch (remote_src falsy) builds one, via
      # _get_diff_data.
      diff = diff_mode && delegated ? assemble_action_diff(existing, content, dest) : nil
      backup_file = ""
      validation = nil

      if changed && validate_cmd_raw && !validate_cmd_raw.empty?
        if delegated && !validate_cmd_raw.includes?("%s")
          return PluginResult.new(changed: false, failed: true, msg: "validate must contain %s: #{validate_cmd_raw}")
        end
        outcome, failure = validate_assembled(dest, content, validate_cmd_raw)
        return failure if failure
        validation = outcome
      end

      if changed && !check_mode
        result = write_assembled(dest, content, existing, delegated)
        return result if result.is_a?(PluginResult)
        backup_file = result
      end

      attrs_result = reconcile_attrs(dest, check_mode)
      if failure = attrs_result[:failure]
        return failure
      end
      attrs_changed = attrs_result[:changed]

      result = PluginResult.new(
        changed: changed || attrs_changed,
        failed: false,
        msg: "OK",
        diff: diff,
        dest: dest,
        checksum: Digest::SHA1.hexdigest(content),
        md5sum: Digest::MD5.hexdigest(content),
        key_order: SUCCESS_KEY_ORDER
      )
      result.extra["src"] = JSON::Any.new(src)
      result.extra["backup_file"] = JSON::Any.new(backup_file) unless backup_file.empty?
      if outcome = validation
        unless delegated
          result.extra["validation"] = JSON::Any.new({
            "rc"     => JSON::Any.new(outcome[:rc].to_i64),
            "stdout" => JSON::Any.new(outcome[:stdout]),
            "stderr" => JSON::Any.new(outcome[:stderr]),
          })
        end
      end
      add_path_info(result, dest)
      result
    end

    # The diff real Ansible prints for the controller-side branch: the
    # assemble action assembles the fragments into a tempfile.mkstemp file
    # under DEFAULT_LOCAL_TMP and only then hands it to the copy module, so
    # _get_diff_data headers the after side with THAT staging path, not with
    # dest (`+++ after: /root/.ansible/tmp/ansible-local-<pid><rnd>/tmp<rnd>`,
    # live-verified vs 2.21.6 - issue #1536). A not-yet-existing dest gets
    # only an empty `before`, with no before_header at all, which the
    # callback renders as a bare `--- before` (live-verified alongside).
    #
    # __assemble_staged_path carries the controller's own path for a remote
    # target (set by TaskExecutor#stage_assemble_dir - the plugin process
    # runs on the target, whose home is not where real Ansible stages);
    # without it (a local connection, or the plugin invoked directly) the
    # synthesized shape is the correct one.
    #
    # Built through the shared _get_diff_data entry helper, so assemble gets
    # the same per-side skip markers as copy's diff: a fragment holding a NUL
    # byte reports `src_binary` instead of the raw bytes, which the plugin
    # wire could not even carry as JSON (live-verified vs 2.21.6 - an
    # assemble of such a fragment prints "diff skipped: source file appears
    # to be binary").
    private def assemble_action_diff(existing : String?, content : String, dest : String) : JSON::Any
      after_header = @params["__assemble_staged_path"]?.presence || Krikri::LocalTmp.staged_file
      action_plugin_diff_entry(existing || "", content, dest, after_header)
    end

    # Ansible.builtin.assemble's registered-result key order
    # (live-verified vs 2.19.11 via `{{ r | to_json }}` on registered
    # assemble: tasks): src, dest, checksum, md5sum, then backup_file
    # only when a backup was taken, then changed, msg, the stat block
    # and failed - IDENTICAL on changed and unchanged runs (the
    # checksums ride the no-op result too). No diff key outside --diff
    # mode. In check mode against a not-yet-existing dest the stat block
    # is absent and the same constant reduces to src, dest, checksum,
    # md5sum, changed, msg, failed.
    private SUCCESS_KEY_ORDER = %w[src dest checksum md5sum backup_file validation changed msg uid gid owner group mode state secontext size failed]

    # Whether Ansible's action plugin takes its controller-side branch for
    # this task's remote_src: PRESENT and boolean(remote_src, strict=False)
    # not True. The plugin-side view of Krikri.lenient_boolean_true? - the
    # demoted @params text has already lost the parser's non-string marker,
    # so native literals (1.0 is TRUE, 2 is not) come from
    # #non_string_param instead of the plain spelling check.
    private def remote_src_delegated? : Bool
      return false unless @params.has_key?("remote_src")
      truthy = if native = non_string_param("remote_src")
                 case native.raw
                 when Bool    then native.as_bool
                 when Int64   then native.as_i64 == 1
                 when Float64 then native.as_f == 1.0
                 else              false
                 end
               else
                 %w[y yes on 1 true t].includes?(@params["remote_src"].downcase.strip)
               end
      !truthy
    end

    # ignore_hidden as the code path that actually runs reads it. On the
    # controller-side branch it is the action plugin's own raw Python
    # truthiness test (`ignore_hidden and basename.startswith('.')`), so
    # ANY non-empty string skips dotfiles - `ignore_hidden: "false"`
    # included, since the string is truthy. On the module path assemble.py
    # reads the value its argspec already converted to a real bool
    # (check_type_bool), so the boolean spellings decide instead
    # (live-verified vs 2.19.11 for both branches).
    private def ignore_hidden_effective? : Bool
      return python_param_truthy?("ignore_hidden") if remote_src_delegated?
      true?(@params["ignore_hidden"]?)
    end

    private def cleanup_staged_src(src : String?) : Nil
      return unless src
      return unless @params["__cleanup_after_assemble"]? == "true"
      FileUtils.rm_rf(src)
    end

    # The shared FileAttrs owner:/group:/mode: pass (basic.py's
    # set_fs_attributes_if_different) in its setter order, plus the
    # check-mode attribute/SELinux drift this plugin has always reported.
    private def reconcile_attrs(dest : String, check_mode : Bool) : NamedTuple(changed: Bool, failure: PluginResult?)
      return {changed: false, failure: nil} unless File.exists?(dest)
      changed, failure = apply_file_attrs(dest, check_mode, report_in_check_mode: true)
      return {changed: false, failure: failure} if failure
      if check_mode
        changed = true if attr_changed?(dest)
        changed = true if pending_secontext_change(dest)
      end
      {changed: changed, failure: nil}
    end

    # Compiles through the shared PythonPattern scanner/translator, returning
    # Python's re.error wording for an invalid pattern.
    private def compile_regexp(pattern : String) : {Regex?, String?}
      scan = Krikri::PythonPattern.scan(pattern)
      return {nil, scan.error} if scan.error
      begin
        {Regex.new(scan.translated), nil}
      rescue ex : Regex::Error | ArgumentError
        {nil, Krikri::PythonPattern.python_pcre_error(ex.message || "", scan)}
      end
    end

    # Runs validate: (with %s substituted by a temp file holding the
    # assembled content, staged same-directory as dest so a later
    # rename/move never crosses a filesystem boundary - see replace.cr's
    # own write_with_optional_validate for the identical convention and
    # the cross-device-rename bug this specifically avoids) before dest
    # is ever touched. Returns {outcome, nil} on success, {nil, failure} on a
    # format/exec/validate failure.
    private def validate_assembled(dest : String, content : String, validate_cmd : String) : {PluginHelpers::ValidateCommand::Outcome?, PluginResult?}
      delegated = remote_src_delegated?
      temp_file = File.join(File.dirname(dest), ".krikri-playbook-assemble-#{Random::Secure.hex(8)}.tmp")
      begin
        write_staging_temp(temp_file, content, staging_temp_mode(dest, 0o644, preserve_dest_mode: false))
        validation = PluginHelpers::ValidateCommand.run(validate_cmd, temp_file, task_environment)
        unless validation[:ok]
          if delegated
            if failure = validation[:exec_failure]
              return {nil, failure}
            end
            return {nil, PluginResult.new(
              changed: false, failed: true, msg: "failed to validate",
              exit_status: validation[:rc],
              stdout: validation[:stdout],
              stdout_lines: PluginHelpers::AnsibleSplitlines.split(validation[:stdout]),
              stderr: validation[:stderr],
              stderr_lines: PluginHelpers::AnsibleSplitlines.split(validation[:stderr]),
            )}
          end
          return {nil, PluginHelpers::ValidateCommand.edit_failure(validation)}
        end
        return {validation, nil}
      ensure
        File.delete(temp_file) if File.exists?(temp_file)
      end
    end

    private def assemble_fragments(src : String, ignore_hidden : Bool, regexp : Regex?) : String | PluginResult
      names = Dir.children(src).sort.select do |name|
        next false if ignore_hidden && name.starts_with?('.')
        full = File.join(src, name)
        next false unless File.file?(full)
        regexp.nil? || regexp.try(&.matches?(name)) || false
      end
      delimiter, delimiter_crash = effective_delimiter
      io = IO::Memory.new
      delimit_me = false
      add_newline = false
      names.each do |name|
        frag = File.read(File.join(src, name))
        if add_newline
          io.write_byte('\n'.ord.to_u8)
        end
        if delimit_me
          if detail = delimiter_crash
            return escape_decode_failure(detail)
          end
          unless delimiter.empty?
            decoded = python_escape_decode(delimiter)
            return decoded if decoded.is_a?(PluginResult)
            delimiter = decoded
            io.write(delimiter)
            unless delimiter[-1] == '\n'.ord.to_u8
              io.write_byte('\n'.ord.to_u8)
            end
          end
        end
        io.write(frag.to_slice)
        delimit_me = true
        add_newline = !(frag.bytesize > 0 && frag.byte_at(frag.bytesize - 1) == '\n'.ord)
      end
      io.to_s
    end

    # The raw delimiter plus an optional deferred crash: on the delegated
    # branch Python's truthiness decides whether a non-string literal is a
    # delimiter at all, and a truthy one only crashes codecs.escape_decode
    # once a second fragment is reached.
    private def effective_delimiter : {Bytes, String?}
      if native = non_string_param("delimiter")
        if remote_src_delegated?
          return {Bytes.empty, nil} unless python_param_truthy?("delimiter")
          return {Bytes.empty, "a bytes-like object is required, not '#{Krikri.python_value_type_name(native)}'"}
        end
        text = Krikri.non_string_param_text(native)
        return {text.to_slice, nil} unless text.empty?
        return {Bytes.empty, nil}
      end
      return {Bytes.empty, nil} if explicit_null_param?("delimiter")
      text = @params["delimiter"]?
      return {Bytes.empty, nil} unless text
      {text.to_slice, nil}
    end

    private def python_escape_decode(input : Bytes) : Bytes | PluginResult
      out = IO::Memory.new
      i = 0
      while i < input.size
        byte = input[i]
        if byte != '\\'.ord.to_u8
          out.write_byte(byte)
          i += 1
          next
        end
        if i + 1 >= input.size
          return escape_decode_failure("Trailing \\ in string")
        end
        nxt = input[i + 1].chr
        case nxt
        when 'a' then out.write_byte('\a'.ord.to_u8); i += 2
        when 'b' then out.write_byte('\b'.ord.to_u8); i += 2
        when 'f' then out.write_byte('\f'.ord.to_u8); i += 2
        when 'n' then out.write_byte('\n'.ord.to_u8); i += 2
        when 'r' then out.write_byte('\r'.ord.to_u8); i += 2
        when 't' then out.write_byte('\t'.ord.to_u8); i += 2
        when 'v' then out.write_byte('\v'.ord.to_u8); i += 2
        when '\\', '\'', '"'
          out.write_byte(nxt.ord.to_u8); i += 2
        when 'x'
          high = hex_value_at(input, i + 2)
          low = hex_value_at(input, i + 3)
          return escape_decode_failure("invalid \\x escape at position #{i}") unless high && low
          out.write_byte((high * 16 + low).to_u8); i += 4
        when '0', '1', '2', '3', '4', '5', '6', '7'
          value = nxt.ord - '0'.ord
          j = i + 2
          count = 1
          while j < input.size && count < 3 && (digit = input[j]) >= '0'.ord.to_u8 && digit <= '7'.ord.to_u8
            value = (value << 3) | (digit - '0'.ord.to_u8).to_i32
            j += 1; count += 1
          end
          out.write_byte((value & 0xFF).to_u8); i = j
        else
          out.write_byte(byte); out.write_byte(input[i + 1]); i += 2
        end
      end
      out.to_slice
    end

    private def hex_value_at(bytes : Bytes, index : Int32) : Int32?
      return nil if index >= bytes.size
      case char = bytes[index].chr
      when '0'..'9' then char.ord - '0'.ord
      when 'a'..'f' then char.ord - 'a'.ord + 10
      when 'A'..'F' then char.ord - 'A'.ord + 10
      end
    end

    private def escape_decode_failure(detail : String) : PluginResult
      if remote_src_delegated?
        PluginResult.new(changed: false, failed: true, msg: "Task failed: #{detail}", _ansible_error_detail: detail, _ansible_action_level: true)
      else
        PluginResult.module_crash(detail)
      end
    end

    # Write the assembled content to dest, backing up the previous file when
    # requested; returns the backup file path ("" when none), or a failed
    # PluginResult when Ansible's atomic_move would crash the module.
    # A dest whose parent directory is missing fails the rename ENOENT
    # ("Could not replace ..."); a relative filename under Python's dirname
    # b''/'.' takes the creating branch after the rename, where
    # os.stat(os.path.dirname(b_dest)) fails (issue #3444 tracks the '.'
    # versus bare-name distinction) on the module path only - the
    # remote_src:false branch delegates to the copy module, whose write
    # accepts a bare name. An existing dest is replaced atomically:
    # staged next to it with the dest's mode/owner and renamed over it, so a
    # symlink dest becomes a regular file like AnsibleModule.atomic_move.
    private def write_assembled(dest : String, content : String, existing : String?, delegated : Bool) : PluginResult | String
      # backup_local stamps LOCAL time (same as copy/template's backups)
      backup_file = ""
      if existing && true?(@params["backup"]?)
        backup_file = "#{dest}.#{PluginInvocation.serial}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
        # Ansible's backup_local copies with shutil.copy2, so the backup keeps
        # the destination's own mode.
        File.copy(dest, backup_file)
      end

      dest_dir = File.dirname(dest)
      # Python's os.path.dirname('out.txt') is '' (stat(b'') fails after
      # the write), while dirname('./out.txt') is '.' (stats fine) -
      # Crystal's File.dirname returns '.' for both, so the bare-name
      # case is told apart by the basename check (issue #3444).
      bare_dest = !delegated && dest_dir == "." && dest == File.basename(dest)
      unless Dir.exists?(dest_dir)
        # The rename fails ENOENT (not one of atomic_move's workaround
        # errnos) and the module dies with the chained errno text. The temp
        # source path is module-tmpdir-specific and differs between runs, so
        # krikri mirrors the message shape with its own temp name.
        tmp_src = File.join(Dir.tempdir, "tmp#{Random::Secure.hex(5)}")
        return PluginResult.module_crash(
          "Could not replace #{PythonRepr.string(dest)} with #{PythonRepr.string(tmp_src)}: " \
          "[Errno 2] No such file or directory: #{PluginHelpers::FileAttrs.python_bytes_repr(tmp_src)} -> #{PluginHelpers::FileAttrs.python_bytes_repr(dest)}")
      end

      if bare_dest
        # A bare relative filename: the rename onto the bare name
        # succeeds (creating the file in the cwd), then the creating-
        # branch os.stat(os.path.dirname(b_dest)) stats b'' and fails.
        # SECURITY: the assembled content lands at 0600 and the final mode
        # (0666 & ~umask - Ansible's atomic_move opens the source at
        # Python's default 0666 and the umask trims it; live-verified
        # vs 2.19.11: umask 002 -> mode "0664" on the assembled dest -
        # narrowed by the task's numeric mode:) is applied right after -
        # see BasePlugin#write_staging_temp.
        write_staging_temp(dest, content, staging_temp_mode(dest, 0o666, preserve_dest_mode: false))
        return PluginResult.module_crash("[Errno 2] No such file or directory: b''")
      end

      if File.exists?(dest) || File.symlink?(dest)
        return replace_existing(dest, content) || backup_file
      end

      # SECURITY: a not-yet-existing dest gets the assembled content at 0600
      # and its final mode (0666 & ~umask) right after - see
      # BasePlugin#write_staging_temp.
      write_staging_temp(dest, content, staging_temp_mode(dest, 0o666, preserve_dest_mode: false))
      backup_file
    end

    # AnsibleModule.atomic_move's replace path: stage the bytes next to dest
    # with the existing path's mode/owner (stat follows a symlink target, as
    # os.stat does there), then rename over dest. A refused rename is an
    # uncaught module crash.
    private def replace_existing(dest : String, content : String) : PluginResult?
      temp_file = File.join(File.dirname(dest), ".krikri-playbook-assemble-#{Random::Secure.hex(8)}.tmp")
      mode = raw_stat(dest).try { |raw| (raw.st_mode & 0o7777).to_i32 } ||
             staging_temp_mode(dest, 0o666, preserve_dest_mode: false)
      write_staging_temp(temp_file, content, mode)
      if info = File.info?(dest)
        begin
          File.chown(temp_file, uid: info.owner_id.to_i, gid: info.group_id.to_i)
        rescue File::Error
          # Best-effort: non-root cannot chown; Ansible's atomic_move also
          # tolerates the EPERM here.
          nil
        end
        # chown clears setuid/setgid; restore the full mode as Ansible's
        # chown-then-copystat order does.
        File.chmod(temp_file, mode)
      end
      begin
        File.rename(temp_file, dest)
      rescue ex : File::Error
        File.delete(temp_file) if File.exists?(temp_file)
        return PluginResult.module_crash(PluginHelpers::FileAttrs.os_error_text(ex, dest))
      end
      nil
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::AssemblePlugin.new(config)
plugin.run
