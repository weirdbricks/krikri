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
#     already handles the remote_src: false transfer case externally (see
#     __cleanup_after_assemble below), so this plugin itself always just
#     reads src wherever this process runs, matching remote_src: true's
#     semantics inherently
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

    def execute : PluginResult
      validate_bool_params!
      src = @params["src"]?
      dest = @params["dest"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: src") unless src
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: dest") unless dest

      # remote_src the action plugin treats as falsy (boolean(strict=False)
      # - see Krikri.lenient_boolean_true? and the bool_params comment)
      # runs assemble's controller-side action plugin first - its isdir()
      # check is a plain AnsibleActionFail ("Source (..) is not a
      # directory", no "Module failed." chain segment). With the default
      # remote_src (or a BOOLEANS_TRUE value) the module itself reports
      # missing vs not-a-dir separately (assemble.py:232/235).
      unless Dir.exists?(src)
        if remote_src_delegated?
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
        if remote_src_delegated?
          return PluginResult.new(changed: false, failed: true, msg: "Module failed: #{detail}",
            _ansible_error_detail: detail, _ansible_crash_context: true)
        end
        return PluginResult.new(changed: false, failed: true, msg: detail, _ansible_error_detail: detail)
      end

      # Real compiles the regexp before it ever lists fragments
      # (assemble.py:233-237 on the module path; the action's re.compile
      # on the controller-side branch) and fails an invalid pattern
      # outright - krikri used to drop the filter and assemble every
      # fragment (live-verified vs 2.21.6: `regexp: "["` fails with
      # `Invalid Regexp (unterminated character set at position 0) in "["`
      # on the module path and the bare sre text on the delegated one).
      regexp_str = explicit_null_param?("regexp") ? nil : @params["regexp"]?
      if regexp_str
        if err = python_regexp_error(regexp_str)
          if remote_src_delegated?
            return PluginResult.new(changed: false, failed: true, msg: "Task failed: #{err}",
              _ansible_error_detail: err, _ansible_action_level: true)
          end
          return PluginResult.new(changed: false, failed: true,
            msg: "Invalid Regexp (#{err}) in \"#{regexp_str}\"")
        end
      end
      begin
        regexp = regexp_str.try { |rval| Regex.new(Krikri::PythonPattern.scan(rval).translated) }
      rescue
        regexp = nil
      end

      # The module rejects a validate: without %s before reading any
      # fragment (assemble.py:239-240), even when dest already matches;
      # the delegated branch hands validate: to copy, whose identical
      # check runs only when the content actually changes.
      validate_cmd_raw = explicit_null_param?("validate") ? nil : @params["validate"]?
      if !remote_src_delegated? && validate_cmd_raw && !validate_cmd_raw.empty? && !validate_cmd_raw.includes?("%s")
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
      # diff even under --diff (live-verified vs 2.21.6, issue #1452).
      # Only the action plugin's controller-side branch (remote_src falsy)
      # builds one, via _get_diff_data.
      diff = diff_mode && remote_src_delegated? ? assemble_action_diff(existing, content, dest) : nil
      backup_file = ""
      validation = nil

      if changed && validate_cmd_raw && !validate_cmd_raw.empty?
        if remote_src_delegated?
          unless validate_cmd_raw.includes?("%s")
            return PluginResult.new(changed: false, failed: true, msg: "validate must contain %s: #{validate_cmd_raw}")
          end
        end
        outcome, failure = validate_assembled(content, validate_cmd_raw)
        if failure
          return failure
        end
        validation = outcome
      end

      if changed && !check_mode
        cleanup_staged_src(src)
        result = write_assembled(dest, content, existing)
        return result if result.is_a?(PluginResult)
        backup_file = result
      end

      cleanup_staged_src(src)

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
        unless remote_src_delegated?
          result.extra["validation"] = JSON::Any.new({
            "rc"     => JSON::Any.new(outcome[:rc].to_i64),
            "stdout" => JSON::Any.new(outcome[:stdout]),
            "stderr" => JSON::Any.new(outcome[:stderr]),
          })
        end
      end
      if remote_src_delegated? && File.exists?(dest)
        add_path_info(result, dest)
      else
        add_path_info(result, dest)
      end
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

    # An unhandled module exception (atomic_move's FileNotFoundError /
    # the rename failure it wraps): real renders it as "Task failed:
    # Module failed: <detail>" in both the [ERROR] block and the fatal
    # msg, with base_plugin's own "exception": "(traceback unavailable)"
    # bookkeeping - same shape mount.cr/apt.cr use for their module
    # crashes.
    private def cleanup_staged_src(src : String) : Nil
      if @params["__cleanup_after_assemble"]? == "true"
        FileUtils.rm_rf(src) rescue nil
      end
      nil
    end

    private def module_crash_result(detail : String) : PluginResult
      PluginResult.module_crash(detail)
    end

    private def attrs_failure_result(msg : String, dest : String) : PluginResult
      failure = PluginResult.new(changed: false, failed: true, msg: msg, path: dest)
      add_path_info(failure, dest)
      failure.extra["path"] = JSON::Any.new(dest)
      failure
    end

    private def mode_failure_result(dest : String, mode_str : String) : PluginResult
      failure = PluginResult.new(changed: false, failed: true,
        msg: "mode must be in octal or symbolic form", path: dest,
        _ansible_error_detail: "mode must be in octal or symbolic form")
      failure.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{mode_str}")
      add_path_info(failure, dest)
      failure.extra["path"] = JSON::Any.new(dest)
      failure
    end

    private def bad_mode_clause(mode_str : String) : String?
      return nil if mode_str =~ /\A0?[0-7]{1,4}\z/
      mode_str.split(',').each do |raw|
        clause = raw.strip
        next if clause.empty?
        parts = clause.split(/[+=-]/, remove_empty: true)
        users = parts.shift? || ""
        users = "ugo" if users.empty? || users == "a"
        unless users.matches?(/\A[ugo]+\z/) && parts.all? { |perm| perm.matches?(/\A[rwxXstugo]*\z/) }
          return clause
        end
      end
      nil
    end

    private def reconcile_attrs(dest : String, check_mode : Bool) : NamedTuple(changed: Bool, failure: PluginResult?)
      owner = file_attr_param("owner")
      group = file_attr_param("group")
      mode_str = file_attr_param("mode")
      exists = File.exists?(dest)
      if check_mode
        return {changed: false, failure: nil} unless exists
        info = File.info(dest, follow_symlinks: false)
        if mode_str
          if clause = bad_mode_clause(mode_str)
            return {changed: false, failure: mode_failure_result(dest, clause)}
          end
        end
        begin
          return {changed: check_mode_attrs_differ?(dest, info), failure: nil}
        rescue ex : OwnerLookupFailure
          return {changed: false, failure: attrs_failure_result(ex.message || "owner lookup failed", dest)}
        rescue InvalidModeError
          return {changed: false, failure: mode_failure_result(dest, mode_str || "")}
        end
      end
      return {changed: false, failure: nil} unless exists
      before = File.info?(dest, follow_symlinks: false)
      begin
        if owner
          uid = resolve_owner_uid(owner)
          if before && before.owner_id.to_i != uid
            begin
              File.chown(dest, uid: uid, gid: -1)
            rescue ex : File::Error
              return {changed: false, failure: chown_syscall_failure(dest, ex)}
            end
          end
        end
        if group
          gid = resolve_group_gid(group)
          if before && before.group_id.to_i != gid
            begin
              File.chown(dest, uid: -1, gid: gid)
            rescue ex : File::Error
              return {changed: false, failure: chgrp_syscall_failure(dest, ex)}
            end
          end
        end
        if mode_str
          if clause = bad_mode_clause(mode_str)
            return {changed: false, failure: mode_failure_result(dest, clause)}
          end
          if mode_str =~ /\A0?[0-7]{1,4}\z/
            target = mode_str.to_i(8)
            begin
              File.chmod(dest, target) if before && (before.permissions.value.to_i & 0o7777) != target
            rescue File::Error
              nil
            end
          else
            current = lstat_mode_bits(dest) || 0o644
            begin
              target = resolve_symbolic_mode(current, mode_str)
            rescue InvalidModeError
              return {changed: false, failure: mode_failure_result(dest, mode_str.split(',').first)}
            end
            begin
              File.chmod(dest, target) if target != current
            rescue File::Error
              nil
            end
          end
        end
      rescue ex : OwnerLookupFailure
        return {changed: false, failure: attrs_failure_result(ex.message || "owner lookup failed", dest)}
      end
      after = File.info?(dest, follow_symlinks: false)
      changed = !!(before && after && (before.permissions != after.permissions || before.owner_id != after.owner_id || before.group_id != after.group_id))
      {changed: changed, failure: nil}
    end

    private def chown_syscall_failure(dest : String, ex : File::Error) : PluginResult
      detail = "[Errno #{ex.os_error.try(&.value) || 1}] Operation not permitted: b'#{dest}'"
      failure = PluginResult.new(changed: false, failed: true, msg: "chown failed", path: dest, _ansible_error_detail: "chown failed: #{detail}")
      add_path_info(failure, dest)
      failure.extra["path"] = JSON::Any.new(dest)
      failure
    end

    private def chgrp_syscall_failure(dest : String, ex : File::Error) : PluginResult
      failure = PluginResult.new(changed: false, failed: true, msg: "chgrp failed", path: dest)
      add_path_info(failure, dest)
      failure.extra["path"] = JSON::Any.new(dest)
      failure
    end

    # Runs validate: (with %s substituted by a temp file holding the
    # assembled content, staged same-directory as dest so a later
    # rename/move never crosses a filesystem boundary - see replace.cr's
    # own write_with_optional_validate for the identical convention and
    # the cross-device-rename bug this specifically avoids) before dest
    # is ever touched. Returns the failure result, or nil on success.
    private def validate_assembled(content : String, validate_cmd : String) : {PluginHelpers::ValidateCommand::Outcome?, PluginResult?}
      dest = @params["dest"].not_nil!
      delegated = remote_src_delegated?
      if fmt_error = python_percent_format_error(validate_cmd)
        detail = fmt_error
        if delegated
          return {nil, module_crash_result(detail)}
        end
        return {nil, module_crash_result(detail)}
      end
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

    private def python_percent_format_error(cmd : String) : String?
      args = 0
      i = 0
      while i < cmd.bytesize
        if cmd.byte_at(i) == '%'.ord
          return "incomplete format" if i + 1 >= cmd.bytesize
          nxt = cmd.byte_at(i + 1).chr
          if nxt == '%'
            i += 2
            next
          end
          if nxt == '('
            return "format requires a mapping"
          end
          j = i + 1
          while j < cmd.bytesize && "#0- +".includes?(cmd.byte_at(j).chr)
            j += 1
          end
          if j < cmd.bytesize && cmd.byte_at(j) == '*'.ord
            return "not enough arguments for format string"
          end
          while j < cmd.bytesize && cmd.byte_at(j).chr.ascii_number?
            j += 1
          end
          if j < cmd.bytesize && cmd.byte_at(j) == '.'.ord
            j += 1
            return "not enough arguments for format string" if j < cmd.bytesize && cmd.byte_at(j) == '*'.ord
            while j < cmd.bytesize && cmd.byte_at(j).chr.ascii_number?
              j += 1
            end
          end
          while j < cmd.bytesize && "hlL".includes?(cmd.byte_at(j).chr)
            j += 1
          end
          return "incomplete format" if j >= cmd.bytesize
          conv = cmd.byte_at(j).chr
          return "not enough arguments for format string" if args >= 1
          return "unsupported format character '#{conv}' (0x#{conv.ord.to_s(16).rjust(2, '0')}) at index #{j}" unless "diotuxXeEfFgGcrsa".includes?(conv)
          if "diotuxX".includes?(conv)
            return "%d format: a real number is required, not str"
          end
          args += 1
          i = j + 1
          next
        end
        i += 1
      end
      nil
    end

    private def assemble_fragments(src : String, ignore_hidden : Bool, regexp : Regex?) : String | PluginResult
      names = Dir.children(src).sort.select do |name|
        next false if ignore_hidden && name.starts_with?('.')
        full = File.join(src, name)
        next false unless File.file?(full)
        regexp.nil? || regexp.try(&.matches?(name)) || false
      end
      fragments = names.map { |name| File.read(File.join(src, name)) }
      delimiter_bytes = effective_delimiter_bytes
      return delimiter_bytes if delimiter_bytes.is_a?(PluginResult)
      io = IO::Memory.new
      delimit_me = false
      add_newline = false
      delim = delimiter_bytes.as(Bytes)
      fragments.each do |frag|
        if add_newline
          io.write_byte('\n'.ord.to_u8)
        end
        if delimit_me && !delim.empty?
          decoded = python_escape_decode(delim)
          if decoded[:error]
            err = decoded[:error_result]
            return err if err
            return module_crash_result("escape decode error")
          end
          delim = decoded[:bytes]
          io.write(delim)
          unless !delim.empty? && delim[-1] == '\n'.ord.to_u8
            io.write_byte('\n'.ord.to_u8)
          end
        end
        io.write(frag.to_slice)
        delimit_me = true
        add_newline = !(frag.bytesize > 0 && frag.byte_at(frag.bytesize - 1) == '\n'.ord)
      end
      io.to_s
    end

    private def effective_delimiter_bytes : Bytes | PluginResult
      delegated = remote_src_delegated?
      if native = non_string_param("delimiter")
        if delegated && python_param_truthy?("delimiter")
          # The action plugin crashes only once a second fragment is
          # written; the executor pre-check already handled that case,
          # so arriving here means <2 fragments - still mirror the
          # crash shape if a direct plugin invocation bypassed it.
          return Bytes.empty
        end
        raw = native.raw
        text = case raw
               when Bool
                 raw ? "True" : "False"
               when Int64
                 raw.to_s
               when Float64
                 raw == raw.trunc ? "#{raw.to_i}.0" : raw.to_s
               when Nil
                 return Bytes.empty
               else
                 @params["delimiter"]? || ""
               end
        return Bytes.empty if text.empty?
        return text.to_slice
      end
      return Bytes.empty if explicit_null_param?("delimiter")
      text = @params["delimiter"]?
      return Bytes.empty unless text
      return Bytes.empty if text.empty?
      text.to_slice
    end

    private def python_escape_decode(input : Bytes) : NamedTuple(bytes: Bytes, error: Bool, error_result: PluginResult?)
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
          return {bytes: Bytes.empty, error: true, error_result: escape_decode_failure("Trailing \\ in string")}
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
          hex = String.new(input[i + 2, 2]) rescue ""
          if hex.bytesize < 2 || !hex.matches?(/\A[0-9a-fA-F]{2}\z/)
            return {bytes: Bytes.empty, error: true, error_result: escape_decode_failure("invalid \\x escape at position #{i}")}
          end
          out.write_byte(hex.to_i(16).to_u8); i += 4
        when '0', '1', '2', '3', '4', '5', '6', '7'
          j = i + 1
          digits = ""
          while j < input.size && digits.bytesize < 3 && input[j].chr.in?('0', '1', '2', '3', '4', '5', '6', '7')
            digits += input[j].chr; j += 1
          end
          out.write_byte((digits.to_i(8) & 0xFF).to_u8); i = j
        else
          out.write_byte(byte); out.write_byte(input[i + 1]); i += 2
        end
      end
      {bytes: out.to_slice, error: false, error_result: nil}
    end

    private def escape_decode_failure(detail : String) : PluginResult
      if remote_src_delegated?
        PluginResult.new(changed: false, failed: true, msg: "Task failed: #{detail}", _ansible_error_detail: detail, _ansible_action_level: true)
      else
        module_crash_result(detail)
      end
    end

    private def python_regexp_error(pattern : String) : String?
      if err = check_lookbehind(pattern)
        return err
      end
      scan = Krikri::PythonPattern.scan(pattern)
      return scan.error if scan.error
      if err = python_regexp_semantic_error(pattern)
        return err
      end
      begin
        Regex.new(scan.translated)
      rescue ex : Regex::Error | ArgumentError
        mapped = Krikri::PythonPattern.python_pcre_error(ex.message || "", scan)
        mine = map_crystal_regexp_error(pattern, ex.message || "")
        return mine != (ex.message || "") ? mine : mapped
      end
      nil
    end

    private def python_regexp_semantic_error(pattern : String) : String?
      groups = count_capturing_groups(pattern)
      pattern.bytes.each_with_index do |b, idx|
        next unless b == '\\'.ord.to_u8
        nxt = pattern.byte_at(idx + 1).chr rescue next
        if nxt.ascii_number?
          num = nxt.to_i
          if num > groups
            pos = idx + 1
            return "invalid group reference #{num} at position #{pos}"
          end
        end
      end
      pattern.scan(/\(\?P<([A-Za-z_]\w*)>/) do |match|
        name = match[1]
        first = pattern.index("(?P<#{name}>") || 0
        second = pattern.index("(?P<#{name}>", first + 1)
        if second
          return "redefinition of group name '#{name}' as group #{group_number_at(pattern, second)}; was group #{group_number_at(pattern, first)} at position #{second + 4}"
        end
      end
      pattern.scan(/\(\?<([A-Za-z_]\w*)>/) do |match|
        name = match[1]
        first = pattern.index("(?<#{name}>") || 0
        second = pattern.index("(?<#{name}>", first + 1)
        if second
          return "redefinition of group name '#{name}' as group #{group_number_at(pattern, second)}; was group #{group_number_at(pattern, first)} at position #{second + 4}"
        end
      end
      nil
    end

    private def count_capturing_groups(pattern : String) : Int32
      count = 0
      i = 0
      in_class = false
      while i < pattern.bytesize
        c = pattern.byte_at(i).chr
        if c == '[' && !in_class
          in_class = true; i += 1; next
        end
        if c == ']' && in_class
          in_class = false; i += 1; next
        end
        if c == '(' && !in_class
          rest = pattern[i..]
          if rest.starts_with?("(?P<") || rest.starts_with?("(?<") && !rest.starts_with?("(?<=") && !rest.starts_with?("(?<!")
            count += 1
          elsif rest.starts_with?("(?")
            nil
          else
            count += 1
          end
        end
        i += 1
      end
      count
    end

    private def group_number_at(pattern : String, pos : Int32) : Int32
      count_capturing_groups(pattern[0, pos + 1])
    end

    private def python_regexp_structure_error(pattern : String) : String?
      chars = pattern.chars
      size = chars.size
      if err = check_lookbehind(pattern)
        return err
      end
      # Trailing backslash / bad escapes outside and inside classes.
      i = 0
      in_class = false
      class_start = -1
      while i < size
        c = chars[i]
        if c == '\\'
          return "bad escape (end of pattern) at position #{i}" if i + 1 >= size
          n = chars[i + 1]
          if n == 'x'
            frag = chars[i, 4].join
            if chars[i + 2, 2].join !~ /\A[0-9a-fA-F]{2}\z/
              return "incomplete escape #{frag} at position #{i}"
            end
          end
          if n == 'u' && !in_class == false
            nil
          end
          if n == 'u'
            frag = chars[i, 6].join
            if chars[i + 2, 4].join !~ /\A[0-9a-fA-F]{4}\z/
              return "incomplete escape #{frag} at position #{i}"
            end
          end
          if n == 'U'
            frag = chars[i, 10].join
            if chars[i + 2, 8].join !~ /\A[0-9a-fA-F]{8}\z/
              return "incomplete escape #{frag} at position #{i}"
            end
          end
          bad = "kpgzGAKN"
          if bad.includes?(n) && n != 'A'
            if n == 'N' && chars[i + 2]? == '{'
              nil
            elsif n == 'N'
              return "missing { at position #{i + 2}"
            else
              return "bad escape \\#{n} at position #{i}"
            end
          end
          i += 2
          next
        end
        if c == '[' && !in_class
          in_class = true; class_start = i; i += 1; next
        end
        if c == ']' && in_class
          in_class = false; i += 1; next
        end
        i += 1
      end
      return "unterminated character set at position #{class_start}" if in_class
      # Named-group syntax errors Python reports specifically.
      pattern.scan(/(\(\?P<[^>]*>)/) do |match|
        token = match[0]; idx = pattern.index(token) || 0
        inner = token[4...-1]? || ""
        return "missing group name at position #{idx + 4}" if inner.empty?
        unless inner.matches?(/\A[A-Za-z_]\w*\z/)
          return "bad character in group name '#{inner}' at position #{idx + 4}"
        end
      end
      if m = pattern.match(/\(\?P(?![<:=!#])/)
        idx = pattern.index(m[0]) || 0
        after = pattern[idx + 3, 3]? || ""
        return "unknown extension ?P#{after} at position #{idx + 1}"
      end
      if m = pattern.match(/\(\?(\w)(?![:=!<P#])/)
        idx = pattern.index(m[0]) || 0
        return "unknown extension ?#{m[1]} at position #{idx + 1}"
      end
      # {m,n} with m>n.
      pattern.scan(/\{(\d+)(?:,(\d*))?\}/) do |match|
        full = match[0]
        next unless match[1]? && match[2]?
        idx = pattern.index(full) || 0
        if match[1].to_i > match[2].to_i
          return "min repeat greater than max repeat at position #{idx + 1}"
        end
      end
      nil
    end

    private def check_lookbehind(pattern : String) : String?
      pattern.scan(/\(\?<[=!]/) do |match|
        token = match[0]
        idx = pattern.index(token) || 0
        j = idx + 4
        start = j
        while j < pattern.bytesize && pattern.byte_at(j).chr != ')'
          if pattern.byte_at(j) == '\\'.ord.to_u8
            j += 2
            next
          end
          j += 1
        end
        inner = pattern[start...j]? || ""
        # A quantifier inside makes the width variable; alternation
        # branches of different lengths are variable too.
        k = 0
        in_class = false
        while k < inner.bytesize
          c = inner.byte_at(k).chr
          if c == '['
            in_class = true
          elsif c == ']'
            in_class = false
          elsif !in_class && c == '\\'
            k += 1
          elsif !in_class && "*+?{".includes?(c)
            return "look-behind requires fixed-width pattern"
          end
          k += 1
        end
        if inner.includes?('|')
          parts = inner.split('|')
          base = parts[0].bytesize
          parts.each do |part|
            return "look-behind requires fixed-width pattern" if part.bytesize != base
          end
        end
      end
      nil
    end

    private def map_crystal_regexp_error(pattern : String, msg : String) : String
      lower = msg.downcase
      if lower.includes?("quantifier does not follow a repeatable item")
        pos = regexp_multiple_repeat_pos(pattern)
        return "multiple repeat at position #{pos}" if pos
      end
      if lower.includes?("reference to non-existent subpattern") || lower.includes?("invalid group reference") || lower.includes?("unknown group")
        pos = regexp_bad_ref_pos(pattern)
        return "invalid group reference #{pos[:num]} at position #{pos[:at]}" if pos
      end
      if lower.includes?("range out of order")
        if m = pattern.match(/\[(\^?)(.)-(.)\]/)
          idx = pattern.index(m[0]) || 0
          return "bad character range #{m[2]}-#{m[3]} at position #{idx + (m[1].empty? ? 1 : 2)}"
        end
      end
      if lower.includes?("subpattern name expected")
        m2 = pattern.match(/\(\?P<([^>]*)>/)
        if m2
          idx = pattern.index(m2[0]) || 0
          return "missing group name at position #{idx + 4}"
        end
      end
      if lower.includes?("subpattern name must start with a non-digit") || lower.includes?("bad character in group name") || lower.includes?("subpattern name")
        m2 = pattern.match(/\(\?P<([^>]*)>/)
        if m2 && !m2[1].matches?(/\A[A-Za-z_]\w*\z/)
          idx = pattern.index(m2[0]) || 0
          return "bad character in group name '#{m2[1]}' at position #{idx + 4}"
        end
      end
      if lower.includes?("length of lookbehind assertion is not limited")
        return "look-behind requires fixed-width pattern"
      end
      if lower.includes?("unmatched closing parenthesis")
        pos = regexp_unbalanced_pos(pattern)
        return "unbalanced parenthesis at position #{pos}" if pos
      end
      if lower.includes?("missing closing bracket") || lower.includes?("unterminated character")
        return "unterminated character set at position #{pattern.index('[') || 0}"
      end
      if lower.includes?("nothing to repeat") || lower.includes?("quantifier")
        pos = regexp_nothing_to_repeat_pos(pattern)
        return "nothing to repeat at position #{pos}" if pos
      end
      if lower.includes?("unbalanced") || lower.includes?("mismatched") || lower.includes?("unexpected )")
        pos = regexp_unbalanced_pos(pattern)
        return "unbalanced parenthesis at position #{pos}" if pos
      end
      if lower.includes?("unterminated") && lower.includes?("subpattern") || (lower.includes?("missing closing parenthesis") || lower.includes?("missing )"))
        pos = regexp_unclosed_paren_pos(pattern)
        return "missing ), unterminated subpattern at position #{pos}" if pos
      end
      if lower.includes?("multiple repeat")
        pos = regexp_multiple_repeat_pos(pattern)
        return "multiple repeat at position #{pos}" if pos
      end
      if lower.includes?("bad escape") || lower.includes?("invalid escape")
        pos = regexp_bad_escape_pos(pattern)
        return "bad escape \\#{pattern.byte_at(pos + 1).chr} at position #{pos}" if pos && pos + 1 < pattern.bytesize
      end
      if lower.includes?("bad character range")
        m = pattern.match(/\[(\^?)(.)-(.)\]/)
        if m
          idx = pattern.index(m[0]) || 0
          return "bad character range #{m[2]}-#{m[3]} at position #{idx + (m[1].empty? ? 1 : 2)}"
        end
      end
      if lower.includes?("unknown extension") || lower.includes?("invalid group")
        m = pattern.match(/\(\?([^):=!#<]{1,4})/)
        if m
          idx = pattern.index(m[0]) || 0
          ext = m[1]
          ext = pattern[idx + 2, 3] if ext.starts_with?('P') && !pattern[idx..].starts_with?("(?P<") && !pattern[idx..].starts_with?("(?P=")
          return "unknown extension ?#{ext} at position #{idx + 1}"
        end
      end
      if lower.includes?("invalid reference") || lower.includes?("unknown group")
        return "invalid group reference at position 0"
      end
      if m = pattern.match(/\{(\d+),(\d+)\}/)
        if m[1].to_i > m[2].to_i
          idx = pattern.index(m[0]) || 0
          return "min repeat greater than max repeat at position #{idx + 1}"
        end
      end
      msg
    end

    private def regexp_bad_ref_pos(pattern : String) : NamedTuple(num: Int32, at: Int32)?
      i = 0
      while i + 1 < pattern.bytesize
        if pattern.byte_at(i) == '\\'.ord.to_u8
          n = pattern.byte_at(i + 1).chr
          if n.ascii_number? && n != '0'
            return {num: n.to_i, at: i + 1}
          end
          i += 1
        end
        i += 1
      end
      nil
    end

    private def regexp_nothing_to_repeat_pos(pattern : String) : Int32?
      chars = pattern.chars
      i = 0
      in_class = false
      prev_atom = false
      while i < chars.size
        c = chars[i]
        if c == '\\'
          i += 2; prev_atom = true; next
        end
        if c == '['
          in_class = true; prev_atom = true; i += 1; next
        end
        if c == ']'
          in_class = false; prev_atom = true; i += 1; next
        end
        next if in_class
        if "*+?".includes?(c) && !prev_atom
          return i
        end
        if c == '{'
          if pattern[i..].match(/\A\{\d+(?:,\d*)?\}/) && !prev_atom
            return i
          end
        end
        case c
        when '('
          prev_atom = false
          if pattern[i..].starts_with?("(?#")
            j = pattern.index(')', i) || i
            i = j + 1; prev_atom = false; next
          end
          if pattern[i..].starts_with?("(?i)") || pattern[i..].starts_with?("(?im)") || pattern[i..].starts_with?("(?m)") || pattern[i..].starts_with?("(?s)") || pattern[i..].starts_with?("(?x)") || pattern[i..].starts_with?("(?a)") || pattern[i..].starts_with?("(?u)") || pattern[i..].starts_with?("(?L)")
            j = pattern.index(')', i) || i
            i = j + 1; prev_atom = false; next
          end
        when '|'
          prev_atom = false
        when '^', '$'
          prev_atom = false
        when '?'
          # handled above
        else
          prev_atom = true unless c == '('
        end
        i += 1
      end
      nil
    end

    private def regexp_unbalanced_pos(pattern : String) : Int32?
      stack = [] of Int32
      i = 0
      in_class = false
      while i < pattern.bytesize
        c = pattern.byte_at(i).chr
        if c == '\\'
          i += 2; next
        end
        if c == '['
          in_class = true
        elsif c == ']'
          in_class = false
        elsif c == '(' && !in_class
          stack << i
        elsif c == ')' && !in_class
          return i if stack.empty?
          stack.pop
        end
        i += 1
      end
      nil
    end

    private def regexp_unclosed_paren_pos(pattern : String) : Int32?
      stack = [] of Int32
      i = 0
      in_class = false
      while i < pattern.bytesize
        c = pattern.byte_at(i).chr
        if c == '\\'
          i += 2; next
        end
        if c == '['
          in_class = true
        elsif c == ']'
          in_class = false
        elsif c == '(' && !in_class
          stack << i
        elsif c == ')' && !in_class
          stack.pop
        end
        i += 1
      end
      stack.last?
    end

    private def regexp_multiple_repeat_pos(pattern : String) : Int32?
      chars = pattern.chars
      i = 0
      prev_quant = false
      in_class = false
      while i < chars.size
        c = chars[i]
        if c == '\\'
          i += 2; prev_quant = false; next
        end
        if c == '['
          in_class = true; i += 1; next
        end
        if c == ']'
          in_class = false; prev_quant = false; i += 1; next
        end
        next if in_class
        if prev_quant && "*+?".includes?(c)
          return i
        end
        if c == '{' && prev_quant
          if pattern[i..].match(/\A\{\d+(?:,\d*)?\}[?+]?/)
            return i
          end
        end
        prev_quant = "*+?".includes?(c) || (c == '{' && !pattern[i..].match(/\A\{\d+(?:,\d*)?\}/).nil?)
        i += 1
      end
      nil
    end

    private def regexp_bad_escape_pos(pattern : String) : Int32?
      i = 0
      while i + 1 < pattern.bytesize
        if pattern.byte_at(i) == '\\'.ord.to_u8
          n = pattern.byte_at(i + 1).chr
          if "kpzG".includes?(n)
            return i
          end
          if n == 'u' && pattern[i + 2, 4]? !~ /\A[0-9a-fA-F]{4}\z/
            return i
          end
        end
        i += 1
      end
      nil
    end

    # Write the assembled content to dest, backing up the previous file
    # when requested; returns the backup file path ("" when none), or a
    # failed PluginResult when Ansible's atomic_move would crash the module
    # (module_crash_result). Ansible's atomic_move:
    # os.rename(temp, dest) first, then - only when dest did not exist
    # ("creating") - os.stat(os.path.dirname(dest)). A dest whose parent
    # directory is missing fails the rename with ENOENT ("Could not
    # replace ..."), and a BARE relative filename's dirname is b'' -
    # "[Errno 2] No such file or directory: b''" AFTER the rename already
    # created the file (live-verified vs 2.19.11 for relative/int/bool/
    # float/list dests; the dest file is left behind in both engines).
    # An EXISTING dest is the module's normal case (assembling over the
    # stock /etc/ssh/sshd_config): real's rename replaces it wholesale.
    # 0.9.1465's rewrite of this method added an early return that made
    # any existing dest a no-op - the task then reported changed=true on
    # every run (content never converged, only the mode:/owner: pass
    # landed) and never actually assembled anything
    # (thulium_drake.sshd, round 2100109 warm).
    private def write_assembled(dest : String, content : String, existing : String?) : PluginResult | String
      # backup_local stamps LOCAL time (same as copy/template's backups)
      backup_file = ""
      if existing && true?(@params["backup"]?)
        backup_file = "#{dest}.#{PluginInvocation.serial}.#{Time.local.to_s("%Y-%m-%d@%H:%M:%S")}~"
        # Ansible's backup_local copies with shutil.copy2, so the backup
        # keeps the destination's own mode - a 0444 dest leaves a 0444
        # backup, not one created at the umask default (live-verified vs
        # 2.21.6; the kpg harness compares the workdir's modes).
        File.copy(dest, backup_file)
      end

      dest_dir = File.dirname(dest)
      # Python's os.path.dirname('out.txt') is '' (stat(b'') fails after
      # the write), while dirname('./out.txt') is '.' (stats fine) -
      # Crystal's File.dirname returns '.' for both, so the bare-name
      # case is told apart by the basename check (issue #3444).
      bare_dest = dest_dir == "." && dest == File.basename(dest)
      unless Dir.exists?(dest_dir)
        # The rename fails ENOENT (not one of atomic_move's workaround
        # errnos) and the module dies with the chained errno text. The
        # temp source path is module-tmpdir-specific and differs between
        # two Ansible runs by construction, so byte parity is impossible
        # here - krikri mirrors the message shape with its own temp name.
        tmp_src = File.join(Dir.tempdir, "tmp#{Random::Secure.hex(5)}")
        return module_crash_result(
          "Could not replace '#{dest}' with '#{tmp_src}': " \
          "[Errno 2] No such file or directory: b'#{tmp_src}' -> b'#{dest}'")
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
        return module_crash_result("[Errno 2] No such file or directory: b''")
      end

      # SECURITY: a not-yet-existing dest gets the assembled content at
      # 0600 and its final mode (0666 & ~umask - see the bare-relative
      # case above for the real-Ansible reading) right after - see
      # BasePlugin#write_staging_temp. An existing dest's mode is untouched
      # by opening it for writing (and the task's mode:/owner: are applied
      # to dest after this returns, as before).
      if File.exists?(dest)
        File.write(dest, content, perm: 0o600)
      else
        write_staging_temp(dest, content, staging_temp_mode(dest, 0o666, preserve_dest_mode: false))
      end
      backup_file
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::AssemblePlugin.new(config)
plugin.run
