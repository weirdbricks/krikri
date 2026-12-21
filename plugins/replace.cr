#!/usr/bin/env crystal

require "json"
require "system/user"
require "system/group"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/python_codecs"
require "../src/krikri/plugin_helpers/python_pattern"
require "../src/krikri/plugin_helpers/text_file_io"
require "../src/krikri/plugin_helpers/validate_command"

module Krikri
  # Replace Plugin - Replace each regex match in a file with a replacement
  # string, matching ansible.builtin.replace semantics.
  #
  # Parameters:
  #   path (required): File to operate on
  #   regexp (required): Regex pattern to match (re.MULTILINE semantics)
  #   replace (optional): Replacement string (default: empty, i.e. delete
  #     matches). `\1`, `\2` etc. are backreferences to capture groups.
  #   after (optional): Only the portion AFTER the first match of this
  #     regex is subject to the regexp substitution (re.DOTALL semantics)
  #   before (optional): Mirror of `after` - substitution confined to the
  #     portion BEFORE the first match (re.DOTALL). With both, the
  #     substitution runs on the region between them.
  #   backup (optional, default no): timestamped backup of the original
  #     before any write, reported as `backup_file` in the result
  #   validate (optional): shell command template containing %s run
  #     against a staged temp copy; non-zero exit fails the task without
  #     touching the real file
  #   encoding (optional, default utf-8): encoding used to read/write
  #   owner/group/mode (optional): attribute changes to apply after the
  #     write (real replace.py's add_file_common_args=True)
  #   check_mode (optional): Dry-run mode
  #
  # Only rewrites the file when the substitution actually changes its
  # contents (idempotent), matching Ansible: a "changed" result means
  # the file was modified, and re-running with no remaining matches reports
  # changed: false. Ansible fails if the file doesn't exist.
  class ReplacePlugin < BasePlugin
    # ansible.builtin.replace's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.replace). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[backup unsafe_writes]
    end

    property? check_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    def execute : PluginResult
      validate_bool_params!
      # Ansible's replace module rejects ANY parameter outside its
      # own argument_spec at module-arg validation, before any action
      # runs - notably `ignorecase:`, which belongs to lineinfile, not
      # replace, so a role that copies lineinfile's params onto a
      # replace task fails loudly under Ansible while this engine
      # silently ignored the unknown key and ran anyway. Found via the
      # podman-diff replace_edge_cases R9 harness case; message live-
      # verified against the Ansible module's own output for this exact
      # task. check_mode/diff_mode/_verbosity/_environment are engine-
      # internal keys injected by the executor (see build_plugin_config),
      # not part of Ansible's argument_spec, so none are rejected. The
      # parenthesized alias list mirrors Ansible's msg (attr, dest,
      # destfile, name). Every engine-internal key carries a leading
      # underscore - __krikri_remote_tty rides with EVERY remote dispatch
      # (see executor_run_loop.cr) - so the whole prefix is exempt, the way
      # dnf/yum/systemd already do it (issue #1771).
      replace_supported = {"after", "attributes", "backup", "before", "encoding", "group", "mode", "owner", "path", "regexp", "replace", "selevel", "serole", "setype", "seuser", "unsafe_writes", "validate", "attr", "dest", "destfile", "name"}
      replace_internal = {"_ansible_check_mode", "_ansible_diff", "_module_name", "_verbosity", "_environment"}
      unsupported = @params.keys.reject { |k| replace_supported.includes?(k) || replace_internal.includes?(k) || k.starts_with?("_") }
      unless unsupported.empty?
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unsupported parameters for (ansible.builtin.replace) module: #{unsupported.sort.join(", ")}. " \
               "Supported parameters include: after, attributes, backup, before, encoding, group, mode, owner, " \
               "path, regexp, replace, selevel, serole, setype, seuser, unsafe_writes, validate " \
               "(attr, dest, destfile, name)."
        )
      end

      # path (aliases: dest, name) - matches Ansible's own
      # argument_spec, where `dest:` is the long-standing legacy alias
      # most existing playbooks/roles still write (lineinfile.cr already
      # supports the same three spellings). Found via konstruktoid-
      # hardening's own "Set default bash.bashrc umask" task, which uses
      # `dest:` - "Missing required parameter: path" even though the
      # task supplied a perfectly valid (if not the newest-spelling)
      # target file parameter.
      path = @params["path"]? || @params["dest"]? || @params["name"]?
      unless path
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: path"
        )
      end
      path = expand_tilde(path)

      pattern = @params["regexp"]?
      unless pattern
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: regexp"
        )
      end

      # Ansible's replace fails on a directory (rc=256) before the
      # existence check (rc=257) - replace.py's own main() ordering.
      if Dir.exists?(path)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Path #{path} is a directory !",
          rc: 256
        )
      end

      # Ansible's replace fails if the file doesn't exist (no `creates`
      # tolerance), and that failure isn't recoverable without the file
      # appearing - so it raises rather than silently no-op'ing.
      unless File.exists?(path)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Path #{path} does not exist !",
          rc: 257,
          # Ansible's fail_json(rc=257, msg=...) puts the kwarg first: rc,
          # failed, msg, changed, exception (live-verified against
          # 2.19.11, same module_utils pattern as lineinfile's failure)
          key_order: %w[rc failed msg changed exception]
        )
      end

      encoding = @params["encoding"]?.presence || "utf-8"

      # real replace.py hands this name to open(), so a name CPython has
      # no codec for dies with a LookupError there - which its own `except
      # OSError` does NOT catch, i.e. the module crash path, reaching the
      # user as Ansible's "Task failed: Module failed: unknown encoding:
      # 20" (msg and [ERROR] line live-verified against 2.19.11). Deciding
      # that verdict from Crystal's own encoding set instead (the old
      # behavior: any name iconv rejects was reported as "Failed to
      # read <path>: Invalid encoding: <name>") gets it wrong both
      # ways - it never matched Ansible's wording, and it failed the task
      # for every name Python resolves but this host's iconv does not
      # take verbatim ("latin-1", "cp1252", "us-ascii", ...).
      unless PythonCodecs.known?(encoding)
        detail = "unknown encoding: #{encoding}"
        return PluginResult.module_crash(detail)
      end
      # The spelling iconv converts with, or nil for a codec Python
      # resolves but no iconv here can - the file's bytes are then read
      # and written verbatim, which is the same round trip Ansible's
      # decode/encode pair produces for a single-byte codec.
      iconv_encoding = PythonCodecs.iconv_name(encoding)

      # real replace.py's read is a plain TEXT-mode open -
      # `open(path, 'r', encoding=encoding)` - so it decodes with the
      # codec's STRICT error handler, and neither the `except OSError`
      # around it nor any other handler can save the module when the bytes
      # do not decode: a UnicodeDecodeError is a ValueError, so it escapes
      # to the module-crash wrapper as CPython's own message ("Task
      # failed: Module failed: 'utf-8' codec can't decode byte 0xff in
      # position 3: invalid start byte", live-verified against 2.21.6).
      # The `errors='surrogate_or_strict'` spellings at the top of
      # replace.py main() apply to the PARAMETERS, never to the file. This
      # engine used to decode the file with surrogateescape twins and
      # happily rewrite what Ansible refuses to touch (issue #2647's
      # replace parity review: a latin-1 byte inside a utf-8 file made
      # this report "1 replacements made" where real crashed).
      #
      # TextFileIO is the same strict codec layer lineinfile/blockinfile
      # read through, so CPython's "'<codec>' codec can't decode byte
      # 0xNN in position N: <reason>" wording is spelled in one place. A
      # codec CPython resolves but this host's iconv cannot convert
      # (mac_roman, utf_8_sig, ...) cannot be checked against CPython's
      # decoder at all: its bytes stay raw (surrogate twins, see
      # SurrogateText) and round-trip unchanged, which is what real
      # produces for an untouched high byte under that codec.
      raw_content = begin
        File.read(path).to_slice
      rescue ex : File::Error
        # replace.py wraps the open/read OSError in a NEW exception, so the
        # brief AnsibleModule renders is that exception's own str() plus
        # its DIRECT CAUSE, joined by basic.py's fail_json message chain
        # (_text_utils.concat_message: `left.rstrip(". ") + ": " + right`)
        # - the outer text's full stop disappears:
        # "Unable to read the contents of '<path>': [Errno 13] Permission
        # denied: '<path>'" (live-verified against 2.21.6: a non-root task
        # on a 0000 file; issue #2647).
        return PluginResult.module_crash(read_failure_detail(path, ex))
      rescue
        return PluginResult.module_crash("Unable to read the contents of #{python_repr(path)}")
      end

      surrogate = false
      content = if iconv_encoding.nil?
                  surrogate = true
                  SurrogateText.decode(String.new(raw_content))
                else
                  text, failure = PluginHelpers::TextFileIO.decode(raw_content, encoding)
                  return PluginResult.module_crash(failure) if failure
                  text
                end

      # before/after sectioning - replace.py builds a DOTALL wrapper regex
      # around a (?P<subsection>...) capture and runs the substitution on
      # the captured region only. Python's greedy `.*` under re.search
      # matches everything up to the LAST occurrence of `before`, and the
      # non-greedy `.*?` between both anchors stops at the FIRST `before`
      # after the first `after` - PCRE's quantifier semantics are
      # identical, so the same patterns are used verbatim here (DOTALL,
      # not MULTILINE_ONLY: `.` must cross newlines in these wrappers,
      # exactly as replace.py's re.DOTALL does).
      after_pattern = @params["after"]?.presence
      before_pattern = @params["before"]?.presence

      section = content
      section_start = 0
      section_end = content.bytesize

      if after_pattern || before_pattern
        section_pattern = if after_pattern && before_pattern
                            "#{after_pattern}(?P<subsection>.*?)#{before_pattern}"
                          elsif after_pattern
                            "#{after_pattern}(?P<subsection>.*)"
                          else
                            "(?P<subsection>.*)#{before_pattern}"
                          end

        # real replace.py compiles the section pattern OUTSIDE its
        # `except re.error` (and before the regexp itself), so a bad
        # after:/before: kills the module through the crash wrapper -
        # live-verified vs 2.19.11: after: 'unmatched (' gives "Task
        # failed: Module failed: missing ), unterminated subpattern at
        # position 10" (the position of the '(' inside the composed
        # pattern). PythonPattern.scan rejects first what PCRE2 would
        # happily compile (Ansible's Python rejects it, same crash).
        section_scan = PythonPattern.scan(section_pattern)
        if err = section_scan.error
          return crash_result(err)
        end
        section_regex = begin
          Regex.new(section_scan.translated, Regex::CompileOptions::DOTALL)
        rescue ex
          return crash_result(PythonPattern.python_pcre_error(ex.message.not_nil!, section_scan))
        end

        match = section_regex.match(content)
        unless match
          # Ansible's no-match exit also carries an `rc: 0` alongside the
          # msg (the module's run_command convention; live-verified vs
          # 2.19.11 at -v).
          return PluginResult.new(
            changed: false,
            failed: false,
            msg: "Pattern for before/after params did not match the given file: #{section_pattern}",
            rc: 0,
            key_order: SUCCESS_KEY_ORDER
          )
        end

        section_start = match.begin(1).not_nil!
        section_end = match.end(1).not_nil!
        section = content.byte_slice(section_start, section_end - section_start)
      end

      # Ansible compiles the regexp with re.MULTILINE (replace.py), so
      # ^ and $ anchor at every line boundary, not just the start/end of the
      # whole file - e.g. inmotionhosting.apache's "Listen 443$" against
      # /etc/apache2/ports.conf, whose Listen lines sit indented inside
      # <IfModule> blocks and are not the last line of the file.
      # MULTILINE_ONLY, not MULTILINE: Crystal's MULTILINE constant implies
      # DOTALL (regex.cr maps it to PCRE MULTILINE | DOTALL), which would
      # let "." cross newlines and eat trailing content on replacement.
      # multiline_anchors: CPython's `^` also matches after a TRAILING
      # newline (the empty last line) and PCRE2's does not, so the scan
      # emits it as `(?:(?<=\n)|\A)` - see
      # PythonPattern.emit_multiline_line_start. The before/after wrapper
      # above is compiled with re.DOTALL, not MULTILINE, so its `^` must
      # keep the plain meaning and is scanned without that rewrite.
      #
      # re.compile of the regexp sits OUTSIDE replace.py's `except
      # re.error` too, so a bad pattern is an uncaught re.error - the
      # module-crash wrapper ("Task failed: Module failed: missing ),
      # unterminated subpattern at position 10" for regexp: 'unmatched (',
      # live-verified vs 2.19.11), not this engine's old "Invalid regular
      # expression: ..." fail_json. PythonPattern.scan rejects first what
      # PCRE2 would happily compile (Ansible's Python rejects it first, same
      # crash), and a PCRE2 compile error is translated into Python's own
      # wording/position where the mapping is exact.
      pattern_scan = PythonPattern.scan(pattern, multiline_anchors: true)
      if err = pattern_scan.error
        return crash_result(err)
      end
      regex = begin
        Regex.new(pattern_scan.translated, Regex::CompileOptions::MULTILINE_ONLY)
      rescue ex
        return crash_result(PythonPattern.python_pcre_error(ex.message.not_nil!, pattern_scan))
      end

      # Real replace.py feeds the `replace:` string through Python re.sub's
      # own replacement-template parser, which runs BEFORE the pattern is
      # ever applied to the content - so a template the pattern cannot
      # satisfy fails the task even when the pattern matches nothing
      # ("invalid group reference 1 at position 1" for `regexp: kpg` +
      # `replace: '\1 changed'`, msg live-verified against 2.19.11,
      # where the same task succeeded here and rewrote the file). The
      # parser also interprets the control escapes - so in YAML single
      # quotes '\t' (two literal chars: backslash, t) lands in the file
      # as a REAL tab byte; Round900159 juju4.harden_apache's
      # apache-security.yml failed real `apache2ctl -t` on this engine
      # with `Invalid command '\tOptions'` for exactly that reason.
      replace = begin
        ReplacementTemplate.parse(@params["replace"]? || "", regex.capture_count, ReplacementTemplate.named_groups(pattern))
      rescue ex : ReplacementTemplate::RegexError
        # re.error, which replace.py DOES catch and re-raise as a
        # fail_json of its own.
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unable to process replace due to error: #{ex.message}"
        )
      rescue ex : ReplacementTemplate::CrashError
        # Anything else the parser raises (IndexError for a group name
        # the pattern does not define) escapes replace.py's
        # `except re.error`, so it is a module CRASH, not a fail_json:
        # "unknown group name 'x'", wrapped as real wraps it.
        return PluginResult.module_crash(ex.message.to_s)
      end

      # Real counts replacements with re.subn and requires BOTH a
      # non-zero count and an actually-changed section before calling
      # it changed (replace.py: `if result[1] > 0 and section !=
      # result[0]`).
      match_count = section.scan(regex).size
      new_section = section.gsub(regex, replace)
      changed = match_count > 0 && new_section != section

      # Ansible's diff shows the WHOLE file (replace.py stitches the
      # substituted subsection back into the original contents), with the
      # path as both headers - and it is built in the module result
      # regardless of check mode, which is what makes --check --diff print
      # the hunk. Real's callback then prefixes each header with
      # "before: "/"after: " at display time, so the prefix rides along here
      # like lineinfile's content diff already does.
      new_content = content.byte_slice(0, section_start) + new_section + content.byte_slice(section_end)
      diff = header_first_diff(content, new_content, path, path) if changed && @diff_mode

      backup_file = ""
      if changed && !@check_mode
        # Ansible's backup_local runs before write_changes, so the
        # backup always holds the PRE-substitution content. It also runs
        # on the path the task named - replace.py only realpaths it for
        # the write - so a symlinked target is backed up under the link's
        # name and rewritten through the link, the link itself left in
        # place.
        if true?(@params["backup"]?)
          backup_file = write_backup(path)
        end

        if failure = write_with_optional_validate(path, new_section, section_start, section_end, content, encoding, surrogate)
          return failure
        end
      end

      # Apply any requested attribute changes (owner/group/mode), matching
      # Ansible which also sets them even on a no-matches run. Check mode
      # never writes, but check_file_attrs still runs there, and basic.py's
      # set_*_if_different helpers report the WOULD-BE drift (each returns
      # True at its `if self.check_mode` gate, before mutating), so the
      # drift is detected, not skipped: a --check replace task whose regexp
      # matches nothing but whose mode: drifts is "changed" in real Ansible
      # (issue #1161).
      attr_changed, attr_failure = begin
        apply_file_attrs(path, @check_mode)
      rescue InvalidModeError
        # basic.py's set_mode_if_different rejects a mode: that is neither
        # octal nor valid chmod(1) symbolic syntax with this exact msg,
        # after the owner/group setters have already run - the old
        # Process.run("chmod") swallow reported ok on it instead.
        {false, mode_failure(path)}
      rescue ex : OwnerLookupFailure
        # The check-mode would-be walk resolves names too (basic.py looks
        # the name up before its check-mode gate), so an unresolvable
        # owner:/group: fails there exactly as in a real run; returning
        # the exception to run_and_capture instead would drop the stat
        # block fail_json's add_path_info grafts onto the failure.
        {false, lookup_failure(path, ex.message || "owner lookup failed")}
      end
      return attr_failure if attr_failure

      # Ansible's result carries ONLY rc/msg/changed (+diff in diff mode,
      # +backup_file when a backup was actually taken) - no path echo,
      # no file-common stat fields. msg is "N replacements made" (the
      # subn count), "" when nothing changed, with check_file_attrs
      # appending the ownership/perms suffix when the attributes were
      # what drifted (live-verified vs 2.19.11 at -v).
      msg = if changed
              "#{match_count} replacements made"
            else
              ""
            end
      if attr_changed
        msg += " and " unless msg.empty?
        msg += "ownership, perms or SE linux context changed"
      end
      result = PluginResult.new(
        changed: changed || attr_changed,
        failed: false,
        msg: msg,
        include_empty_msg: true,
        rc: 0,
        diff: diff,
        key_order: diff ? DIFF_SUCCESS_KEY_ORDER : SUCCESS_KEY_ORDER
      )
      result.extra["backup_file"] = JSON::Any.new(backup_file) unless backup_file.empty?
      result
    end

    # Ansible.builtin.replace's registered-result key order
    # (live-verified vs 2.19.11 via `{{ r | to_json }}` on registered
    # replace: tasks): rc leads, then backup_file only when a backup was
    # taken, then msg (empty string included on a no-matches run), then
    # changed, failed. Identical on changed, unchanged, no-match and
    # check-mode runs; no diff key outside --diff mode, no path echo, no
    # stat fields.
    private SUCCESS_KEY_ORDER = %w[rc backup_file msg changed failed]

    # With a diff in play, replace.py's res_args dict gains the diff entry
    # BEFORE the backup one (the diff is set in the changed-detection block,
    # backup_file only inside the non-check-mode write block), so the
    # registered order becomes rc, diff, backup_file, msg, changed.
    private DIFF_SUCCESS_KEY_ORDER = %w[rc diff backup_file msg changed failed]

    # The module-crash wrapper: Ansible's executor renders an exception that
    # escapes the module (a bad re.compile of regexp:/after:/before:, an
    # unknown codec, an IndexError from the replacement template) as
    # "Task failed: Module failed: <text>" with no rc key - distinct from
    # replace.py's own fail_json paths (live-verified vs 2.19.11).
    private def crash_result(detail : String) : PluginResult
      PluginResult.module_crash(detail)
    end

    # CPython's repr() of a str, which replace.py's read-failure message
    # embeds verbatim: `raise Exception(f"Unable to read the contents of
    # {path!r}.")`. Python picks single quotes unless the string holds a
    # single quote and no double quote, and escapes backslashes plus the
    # control characters repr renders as escapes.
    private def python_repr(text : String) : String
      quote = text.includes?('\'') && !text.includes?('"') ? '"' : '\''
      String.build do |io|
        io << quote
        text.each_char do |char|
          case char
          when '\\' then io << "\\\\"
          when '\n' then io << "\\n"
          when '\r' then io << "\\r"
          when '\t' then io << "\\t"
          else
            io << '\\' if char == quote
            io << char
          end
        end
        io << quote
      end
    end

    # The read-failure brief: replace.py's own text with its full stop
    # normalized away (see the call site), then the OSError's Python str()
    # - "[Errno N] <strerror>: '<filename>'" - as the direct cause.
    private def read_failure_detail(path : String, ex : File::Error) : String
      detail = "Unable to read the contents of #{python_repr(path)}"
      return detail unless errno = ex.os_error
      "#{detail}: [Errno #{errno.value}] #{errno.message}: #{python_repr(ex.file || path)}"
    end

    # CPython's `re` replacement-template parser (re._parser.Tokenizer plus
    # parse_template), ported so a `replace:` value behaves like the
    # re.subn call real replace.py makes: the control escapes are
    # interpreted here, and every group reference is checked against the
    # pattern's own captures BEFORE the substitution runs - which is why
    # an unsatisfiable reference fails the task even when the pattern
    # matched nothing (real-verified against 2.19.11: `regexp: kpg` +
    # `replace: '\1 changed'` fails with "invalid group reference 1 at
    # position 1" and the file is left untouched).
    #
    # The parser has two failure classes because Ansible's replace.py
    # handles them differently: everything raised as an re.error is
    # caught by its own `except re.error` and re-raised through
    # fail_json ("Unable to process replace due to error: <text>"), while
    # the IndexError for an undefined group name escapes that handler and
    # crashes the module with the bare text.
    private class ReplacementTemplate
      DIGITS        = "0123456789"
      OCT_DIGITS    = "01234567"
      ASCII_LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
      # sre_parse.MAXGROUPS
      MAX_GROUPS = 2_147_483_647_i64

      # re.error - the one replace.py catches.
      class RegexError < Exception
      end

      # The IndexError a group name the pattern does not define raises:
      # NOT caught by replace.py, so it kills the module instead.
      class CrashError < Exception
      end

      # re._parser.ESCAPES. \0 / \digits (octal and group references) and
      # \g<...> have their own branches; a non-letter escape with no
      # entry here ("\\ ", "\\-") stays literal in real too.
      ESCAPES = {
        'a' => '\a', 'b' => '\b', 'f' => '\f', 'n' => '\n',
        'r' => '\r', 't' => '\t', 'v' => '\v', '\\' => '\\',
      }

      @chars : Array(Char)
      @index : Int32

      # The token the tokenizer looks at: a single character, or a
      # backslash plus the character it escapes. nil at end of input.
      getter token : String?

      def self.parse(source : String, groups : Int32, named_groups : Set(String)) : String
        new(source).parse(groups, named_groups)
      end

      # The named capture groups a pattern defines, in the three
      # spellings Python accepts ((?P<name>), (?<name>), (?'name')).
      # Scanned off the pattern text because Crystal's Regex exposes the
      # capture COUNT (Regex#capture_count) but not the names, and the
      # template parser has to know whether a `\g<name>` reference
      # exists (Ansible raises IndexError - not fail_json - when it does
      # not).
      def self.named_groups(pattern : String) : Set(String)
        names = Set(String).new
        chars = pattern.chars
        index = 0
        in_class = false
        while index < chars.size
          char = chars[index]
          case char
          when '\\'
            index += 2
            next
          when '['
            in_class = true
          when ']'
            in_class = false
          when '('
            if !in_class && chars[index + 1]? == '?'
              marker = chars[index + 2]?
              named = marker == '<' || marker == '\'' || (marker == 'P' && chars[index + 3]? == '<')
              if named
                closer = marker == '\'' ? '\'' : '>'
                name_start = marker == 'P' ? index + 4 : index + 3
                name_end = name_start
                while name_end < chars.size && chars[name_end] != closer
                  name_end += 1
                end
                names << chars[name_start...name_end].join if name_end < chars.size
                index = name_end
              end
            end
          end
          index += 1
        end
        names
      end

      private def initialize(source : String)
        @chars = source.chars
        @index = 0
        advance
      end

      def parse(groups : Int32, named_groups : Set(String)) : String
        String.build do |text|
          loop do
            current = take
            break unless current
            if current[0] != '\\'
              text << current
              next
            end

            case char = current[1]
            when 'g' then parse_named_reference(text, groups, named_groups)
            when '0' then parse_zero_escape(text)
            else
              if DIGITS.includes?(char)
                parse_numbered_reference(text, groups, char)
              elsif (escaped = ESCAPES[char]?)
                text << escaped
              elsif ASCII_LETTERS.includes?(char)
                raise re_error("bad escape \\#{char}", current.size)
              else
                text << current
              end
            end
          end
        end
      end

      private def advance : Nil
        if @index >= @chars.size
          @token = nil
          return
        end
        start = @index
        if @chars[start] == '\\'
          @index += 1
          if @index >= @chars.size
            # A lone trailing backslash, reported by the tokenizer
            # itself (real-verified: `replace: 'a\'` fails with "bad
            # escape (end of pattern) at position 1").
            raise RegexError.new("bad escape (end of pattern) at position #{@chars.size - 1}")
          end
        end
        @index += 1
        @token = @chars[start...@index].join
      end

      private def take : String?
        current = @token
        advance
        current
      end

      # Tokenizer#tell: where the pending token starts, minus the
      # caller's offset - real counts every reported position from there.
      private def position(offset : Int32 = 0) : Int32
        (@index - (token.try(&.size) || 0)) - offset
      end

      private def re_error(message : String, offset : Int32 = 0) : RegexError
        RegexError.new("#{message} at position #{position(offset)}")
      end

      # Tokenizer#match: true when the pending token is this one
      # character (consuming it).
      private def match(char : Char) : Bool
        return false unless token == char.to_s
        advance
        true
      end

      # Tokenizer#getuntil.
      private def getuntil(terminator : Char, label : String) : String
        result = [] of Char
        loop do
          current = take
          if current.nil?
            raise re_error("missing #{label}") if result.empty?
            raise re_error("missing #{terminator}, unterminated name", result.size)
          end
          if current[0] == terminator
            raise re_error("missing #{label}", 1) if result.empty?
            break
          end
          result << current[0]
        end
        result.join
      end

      # \0, \01, \012 - up to three octal digits in total, masked to a
      # byte exactly as Ansible's `chr(int(this[1:], 8) & 0xff)` is.
      private def parse_zero_escape(text : String::Builder) : Nil
        digits = ['0']
        digits << take.not_nil![0] if digit?(OCT_DIGITS)
        digits << take.not_nil![0] if digit?(OCT_DIGITS)
        text << (digits.join.to_i(8) & 0xff).chr
      end

      # \1 .. \99 - a group reference, unless the digits spell an octal
      # escape (three octal digits).
      private def parse_numbered_reference(text : String::Builder, groups : Int32, first : Char) : Nil
        digits = String.build { |buffer| buffer << first }
        if digit?(DIGITS)
          digits = "#{digits}#{take}"
          if OCT_DIGITS.includes?(first) && OCT_DIGITS.includes?(digits[1]) && digit?(DIGITS)
            digits = "#{digits}#{take}"
            value = digits.to_i(8)
            if value > 0o377
              raise re_error("octal escape value \\#{digits} outside of range 0-0o377", digits.size + 1)
            end
            text << value.chr
            return
          end
        end
        # Emitted unchanged: Crystal's own gsub replacement parser
        # expands \0-\9, and reads a digit right after one as literal
        # text - exactly as Python does once the template is parsed.
        text << '\\' << digits
        index = digits.to_i
        raise re_error("invalid group reference #{index}", digits.size) if index > groups
      end

      # \g<1> / \g<name> - Python's unambiguous spelling of the same
      # reference, validated the same way and then rewritten into the
      # form Crystal's gsub expands (\N, \k<name>).
      private def parse_named_reference(text : String::Builder, groups : Int32, named_groups : Set(String)) : Nil
        raise re_error("missing <") unless match('<')
        name = getuntil('>', "group name")

        if name.chars.all?(&.ascii_number?)
          # \g<007> is group 7 too (and \g<0> the whole match) - real
          # parses the digits as an int, leading zeros and all.
          significant = name.lstrip('0')
          value = if significant.empty?
                    0_i64
                  elsif significant.size > 10
                    MAX_GROUPS
                  else
                    significant.to_i64
                  end
          raise re_error("invalid group reference #{significant}", name.size + 1) if value >= MAX_GROUPS
          raise re_error("invalid group reference #{value}", name.size + 1) if value > groups
          text << '\\' << value
          return
        end

        unless identifier?(name)
          raise re_error("bad character in group name '#{name}'", name.size + 1)
        end
        unless named_groups.includes?(name)
          raise CrashError.new("unknown group name '#{name}'")
        end
        text << "\\k<" << name << '>'
      end

      # Whether the pending token is this one-character class's member.
      private def digit?(set : String) : Bool
        !!token.try { |current| current.size == 1 && set.includes?(current[0]) }
      end

      # str.isidentifier(), as far as a group name can exercise it: no
      # leading digit, letters/digits/underscores only. Every non-ASCII
      # character counts as a letter here - Crystal has no Unicode
      # category predicates, and the only cases this decides are exotic
      # group names like `\g<é>`, which real takes to the group-name
      # lookup (and this too) rather than to the "bad character" error.
      private def identifier?(name : String) : Bool
        return false if name.empty?
        name.each_char.with_index do |char, index|
          letter = char.ascii_letter? || !char.ascii?
          digit = char.ascii_number?
          return false unless letter || digit || char == '_'
          return false if index.zero? && digit
        end
        true
      end
    end

    # Python's errors="surrogateescape" text<->bytes round trip, for the
    # codecs this engine reads as raw bytes (the UTF-8/ASCII family, and
    # any codec iconv cannot convert). Each byte that is not part of a
    # valid UTF-8 sequence becomes one character - Python maps it to
    # U+DC80..U+DCFF, but PCRE2 aborts a match whose subject contains
    # raw surrogate codepoints, so the twin used here is the
    # private-use codepoint U+F780+(byte-0x80): one undecodable byte is
    # one character to the regex either way (`.` matches it, counts line
    # up identically), and encode() restores the exact original bytes on
    # write. The twin collision is the one Python itself carries: a
    # file legitimately containing the mapped codepoint round-trips
    # wrong under Ansible too (its U+DC80..U+DCFF), just in a
    # different range.
    private module SurrogateText
      extend self

      def decode(raw : String) : String
        bytes = raw.to_slice
        String.build do |buffer|
          i = 0
          size = bytes.size
          while i < size
            if len = utf8_sequence_length(bytes[i])
              if i + len <= size && valid_continuation?(bytes, i, len)
                buffer.write(bytes[i, len])
                i += len
                next
              end
            end
            buffer << (0xF780 + bytes[i] - 0x80).chr
            i += 1
          end
        end
      end

      def encode(content : String) : Bytes
        output = Bytes.new(content.bytesize)
        w = 0
        content.each_char do |char|
          codepoint = char.ord
          if codepoint >= 0xF780 && codepoint <= 0xF7FF
            output[w] = (0x80 + codepoint - 0xF780).to_u8
            w += 1
          else
            char.bytes.each do |byte|
              output[w] = byte
              w += 1
            end
          end
        end
        output[0, w]
      end

      # Bytes in the UTF-8 sequence this lead byte starts, or nil when
      # it cannot start one. Strict UTF-8, exactly as CPython's decoder
      # validates: no overlong forms, no surrogates, max U+10FFFF - a
      # rejected byte is resurrogated individually (CPython resyncs one
      # byte at a time, so an overlong sequence becomes three twins).
      private def utf8_sequence_length(lead : UInt8) : Int32?
        if lead <= 0x7F
          1
        elsif lead >= 0xC2 && lead <= 0xDF
          2
        elsif lead >= 0xE0 && lead <= 0xEF
          3
        elsif lead >= 0xF0 && lead <= 0xF4
          4
        end
      end

      private def valid_continuation?(bytes : Bytes, start : Int32, len : Int32) : Bool
        return true if len == 1
        b1 = bytes[start + 1]
        b2 = bytes[start + 2]?
        case len
        when 2
          b1.in?(0x80..0xBF)
        when 3
          second_ok = case bytes[start]
                      when 0xE0 then b1.in?(0xA0..0xBF)
                      when 0xED then b1.in?(0x80..0x9F)
                      else           b1.in?(0x80..0xBF)
                      end
          second_ok && !!b2.try(&.in?(0x80..0xBF))
        else
          second_ok = case bytes[start]
                      when 0xF0 then b1.in?(0x90..0xBF)
                      when 0xF4 then b1.in?(0x80..0x8F)
                      else           b1.in?(0x80..0xBF)
                      end
          second_ok && !!b2.try(&.in?(0x80..0xBF)) &&
            !!bytes[start + 3]?.try(&.in?(0x80..0xBF))
        end
      end
    end

    # basic.py's set_fs_attributes_if_different order, which replace.py's
    # check_file_attrs walks at module exit even on an unchanged result:
    # SELinux context, then owner, then group, then mode, then the
    # chattr-style attributes:/attr: flags. The order is observable - a
    # task whose owner: is refused leaves the mode untouched in real
    # Ansible because set_owner_if_different fails the module before
    # set_mode_if_different runs, and a task whose group: name cannot be
    # resolved has already had its owner: applied (issue #2672; same
    # shape lineinfile.cr's apply_file_attrs takes for #2652).
    #
    # replace.py passes NO diff dict, so no attribute diff entry is
    # recorded here. The walk runs under check mode too (issue #1161),
    # each setter reporting its would-be drift and skipping its write.
    # Returns {changed, failure}.
    private def apply_file_attrs(path : String, check_mode : Bool) : {Bool, PluginResult?}
      info = File.info?(path, follow_symlinks: false)
      return {false, nil} unless info

      secontext_changed, failure = apply_secontext(path, check_mode)
      return {false, failure} if failure
      changed = secontext_changed

      owner_changed, failure = apply_owner_attr(path, info, check_mode)
      return {false, failure} if failure
      changed = owner_changed || changed

      group_changed, failure = apply_group_attr(path, info, check_mode)
      return {false, failure} if failure
      changed = group_changed || changed

      changed = apply_mode_attr(path, info, check_mode) || changed

      attr_changed, failure = apply_attr(path, check_mode)
      return {false, failure} if failure
      changed = changed || attr_changed

      {changed, nil}
    end

    # seuser:/serole:/setype:/selevel: - the SELinux file context, applied
    # through BasePlugin's shared helpers (the same ones file, copy,
    # template and lineinfile use), so a context change is DETECTED and
    # counted as changed instead of blindly re-applied, "_default"
    # resolves through matchpathcon, and the parts merge into the file's
    # current context the way basic.py's set_context_if_different does.
    # Returns {changed, failure}; the failure is that fail_json's shape
    # (msg='invalid selinux context: <err>', path, cur_context,
    # new_context, input_was). On a non-SELinux host
    # pending_secontext_change is nil and the params are a true no-op.
    private def apply_secontext(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless pending = pending_secontext_change(path)
      current, desired = pending

      # set_context_if_different returns changed BEFORE calling
      # lsetfilecon in check mode, so a --check run reports the pending
      # context change and writes nothing.
      return {true, nil} if check_mode

      if err = set_selinux_context(path, desired)
        return {false, selinux_context_failure(path, err, current, desired, secontext_input_was)}
      end

      {true, nil}
    end

    # basic.py's set_owner_if_different: look the name up even in check
    # mode (an unresolvable one fails the task there too), report changed
    # without touching the file under check mode, and FAIL the module
    # when the chown syscall itself is refused. The old swallow reported
    # changed: true on a refused chown where real fails outright
    # ("chown failed", issue #2672 - the lineinfile #2652 shape). A
    # present value, explicit empty string included, is always resolved
    # (round900811 kilip.chezmoi).
    private def apply_owner_attr(path : String, info : File::Info, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless owner = file_attr_param("owner")
      uid = resolve_owner_uid(owner)
      return {false, nil} if info.owner_id.to_s == uid.to_s
      return {true, nil} if check_mode

      begin
        File.chown(path, uid: uid, gid: -1)
      rescue ex : File::Error
        return {false, attr_syscall_failure(path, PluginHelpers::FileAttrs::Attr::Owner, ex)}
      end
      {true, nil}
    end

    # basic.py's set_group_if_different, mirroring apply_owner_attr
    # above: a refused chgrp fails with the bare "chgrp failed" (basic.py
    # throws the OSError away for the group setter, unlike chown).
    private def apply_group_attr(path : String, info : File::Info, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless group = file_attr_param("group")
      gid = resolve_group_gid(group)
      return {false, nil} if info.group_id.to_s == gid.to_s
      return {true, nil} if check_mode

      begin
        File.chown(path, uid: -1, gid: gid)
      rescue ex : File::Error
        return {false, attr_syscall_failure(path, PluginHelpers::FileAttrs::Attr::Group, ex)}
      end
      {true, nil}
    end

    # basic.py's set_mode_if_different: a symbolic mode: resolves against
    # the file's CURRENT bits and reports changed only when the octal
    # target actually differs. A refused chmod is only a warning there
    # (it logs and carries on), unlike the chown/chgrp setters above.
    private def apply_mode_attr(path : String, info : File::Info, check_mode : Bool) : Bool
      return false unless mode = file_attr_param("mode")

      current = lstat_mode_bits(path) || (info.permissions.value.to_i & 0o7777)
      target = mode =~ /\A0?[0-7]{1,4}\z/ ? mode.to_i(8) : resolve_symbolic_mode(current, mode)
      return false if current == target

      (File.chmod(path, target) rescue nil) unless check_mode
      true
    end

    # Applies the attributes:/attr: param via the real chattr binary and
    # fails the task (like Ansible's fail_json(msg='chattr failed')) when
    # chattr exits nonzero. A host without chattr reports ok (see
    # BasePlugin#chattr_binary); attr_changed?/current_attr_flags/attr_args
    # are BasePlugin's shared helpers, the same ones lineinfile/copy/file
    # ride, including the non-converging '-'-prefixed quirk (the last
    # setter, so an immutable file cannot break the setters before it).
    private def apply_attr(path : String, check_mode : Bool) : {Bool, PluginResult?}
      return {false, nil} unless attr_changed?(path)
      chattr = chattr_binary || return {false, nil}

      parsed = attr_args
      return {false, nil} unless parsed
      mod, flags = parsed

      unless check_mode
        result = remote_exec("#{shell_single_quote(chattr)} #{mod}#{flags} #{shell_single_quote(path)}")
        if result[:exit_code] != 0 || !result[:stderr].strip.empty?
          return {false, PluginResult.new(changed: false, failed: true, msg: "chattr failed - Error while setting attributes: #{result[:stdout]}#{result[:stderr]}")}
        end
      end

      {true, nil}
    end

    # fail_json's shape for a refused chown/chgrp: the bare "chown
    # failed"/"chgrp failed" msg, the path, that path's stat block
    # grafted on by fail_json's add_path_info (uid/gid/owner/group/mode/
    # state/size), and - chown only, basic.py throws the OSError away
    # for chgrp - the str(OSError) text under `exception`, which the
    # engine's projection turns into the registered placeholder (see
    # PluginManager.normalize_module_result, issue #2671).
    private def attr_syscall_failure(path : String, attr : PluginHelpers::FileAttrs::Attr, ex : File::Error) : PluginResult
      failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: PluginHelpers::FileAttrs.syscall_msg(attr),
        path: path
      )
      if exception = PluginHelpers::FileAttrs.syscall_exception(attr, path, ex)
        failure.extra["exception"] = JSON::Any.new(exception)
      end
      add_path_info(failure, path)
      failure
    end

    # fail_json's shape for an unresolvable owner:/group: NAME, raised by
    # the shared resolvers as OwnerLookupFailure: basic.py fails with
    # fail_json(path=..., msg='chown failed: failed to look up user X'),
    # so the stat block rides along exactly as on a refused syscall.
    private def lookup_failure(path : String, msg : String) : PluginResult
      failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: msg,
        path: path
      )
      add_path_info(failure, path)
      failure
    end

    # fail_json's shape for a mode: that is neither octal nor valid
    # symbolic form: basic.py's set_mode_if_different fails with
    # msg="mode must be in octal or symbolic form", details=<the
    # ValueError's text> and the path's stat block. The offending clause
    # is spelled in details the way _symbolic_mode_to_octal names it
    # ("bad symbolic permission for mode: <clause>").
    private def mode_failure(path : String) : PluginResult
      mode = file_attr_param("mode") || ""
      failure = PluginResult.new(
        changed: false,
        failed: true,
        msg: "mode must be in octal or symbolic form",
        path: path
      )
      failure.extra["details"] = JSON::Any.new("bad symbolic permission for mode: #{bad_mode_clause(mode)}")
      add_path_info(failure, path)
      failure
    end

    # The comma clause _symbolic_mode_to_octal would name in its
    # ValueError - the mode verbatim when no single clause is at fault
    # (an out-of-range octal spelling such as "888").
    private def bad_mode_clause(mode_str : String) : String
      return mode_str if mode_str =~ /\A0?[0-7]{1,4}\z/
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
      mode_str
    end

    # Backup of the original file before any write - lineinfile.cr's own
    # write_backup convention (same timestamped name shape), so every
    # file-editing module in this codebase reports backup_file the same
    # way.
    private def write_backup(path : String) : String
      # backup_local stamps LOCAL time (same as copy/template/assemble).
      timestamp = Time.local.to_s("%Y-%m-%d@%H:%M:%S")
      backup_file = "#{path}.#{PluginInvocation.serial}.#{timestamp}~"
      File.copy(path, backup_file)
      backup_file
    end

    # validate: support - mirrors lineinfile.cr/copy.cr's merged approach:
    # stage the new content in a temp file, run the validate: command
    # (with %s substituted by the staged temp path) against it, and only
    # on a zero exit move it into place. On validation failure the temp
    # file is discarded and the real file is left untouched.
    #
    # The destination is os.path.realpath(path), which is what replace.py
    # writes to after taking the backup: a task pointed at a SYMLINK must
    # rewrite the file the link names, leaving the link itself in place.
    # Writing to the given path instead made the rename replace the link
    # with a regular file - identical stdout, but the link gone and its
    # target untouched (issue #2647's replace parity review).
    #
    # Returns nil on success, or a failed PluginResult.
    private def write_with_optional_validate(path : String, new_section : String, section_start : Int32, section_end : Int32, original_content : String, encoding : String, surrogate : Bool) : PluginResult?
      validate_cmd = @params["validate"]?
      if validate_cmd && !validate_cmd.includes?("%s")
        return PluginResult.new(changed: false, failed: true, msg: "validate must contain %s: #{validate_cmd}")
      end

      new_content = original_content.byte_slice(0, section_start) + new_section +
                    original_content.byte_slice(section_end, original_content.bytesize - section_end)

      dest = File.symlink?(path) ? File.realpath(path) : path
      temp_file = File.join(File.dirname(dest), ".krikri-playbook-replace-#{Random::Secure.hex(8)}.tmp")
      staging_mode = staging_temp_mode(dest, 0o644, apply_task_mode: false)
      begin
        # SECURITY: the new content lands at 0600 and the final mode (the
        # existing path's own mode - replace only ever rewrites an
        # existing file) is applied right after - see
        # BasePlugin#write_staging_temp. The mode cannot be pre-settled: a
        # read-only path (0440) could not be opened for writing by its own
        # non-root owner.
        # apply_task_mode: false - the task's numeric mode: must NOT be
        # settled onto the temp, or apply_file_attrs below
        # sees no drift after the rename and the result msg loses real
        # replace.py's "and ownership, perms or SE linux context changed"
        # suffix (Ansible's atomic_move preserves the DEST's mode, and
        # check_file_attrs runs after the write and detects the drift
        # itself - same reasoning as lineinfile's own apply_task_mode:
        # false, see staging_temp_mode's block comment).
        # surrogate: only a codec iconv cannot convert takes this path,
        # where the content holds private-use twins for the file's
        # undecodable bytes and SurrogateText.encode restores the exact
        # original bytes. Every other codec writes through TextFileIO's
        # iconv round trip, the same layer lineinfile uses.
        bytes = if surrogate
                  SurrogateText.encode(new_content)
                else
                  encoded, encode_failure = PluginHelpers::TextFileIO.encode(new_content, encoding)
                  # The temp file is written through the codec in text
                  # mode in real too: a character the codec cannot
                  # represent raises UnicodeEncodeError out of f.write()
                  # and crashes the module.
                  return PluginResult.module_crash(encode_failure) if encode_failure
                  encoded
                end
        File.write(temp_file, bytes, perm: 0o600)
        File.chmod(temp_file, staging_mode)
      rescue ex
        return PluginResult.new(changed: false, failed: true, msg: "Failed to write temporary file: #{ex.message}")
      end

      if validate_cmd
        validation = PluginHelpers::ValidateCommand.run(validate_cmd, temp_file, task_environment)
        unless validation[:ok]
          File.delete(temp_file) if File.exists?(temp_file)
          return PluginHelpers::ValidateCommand.edit_failure(validation)
        end
      end

      # Preserve the existing dest's ownership (the mode is already
      # settled on the empty temp above; a rename would otherwise reset
      # ownership to the temp file's). Best-effort chown, same as
      # lineinfile.cr.
      if (info = File.info?(dest, follow_symlinks: false))
        begin
          File.chown(temp_file, uid: info.owner_id.to_i, gid: info.group_id.to_i)
        rescue File::Error
          nil
        end
      end

      # atomic_move's context capture, read BEFORE the rename (issue
      # #3170): the staged inode replaces dest's, so dest has to be
      # relabelled to the context the write was meant to land on (an
      # existing dest's own, a new one's policy default).
      secontext = prewrite_selinux_context(dest)

      begin
        File.rename(temp_file, dest)
      rescue ex
        File.delete(temp_file) if File.exists?(temp_file)
        return PluginResult.new(changed: false, failed: true, msg: "Failed to move file to destination: #{ex.message}")
      end

      if failure = relabel_written_file(dest, secontext)
        return failure
      end

      nil
    end
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ReplacePlugin.new(config)
plugin.run
