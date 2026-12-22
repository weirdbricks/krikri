#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/strict_utf8_response"
require "../src/krikri/python_literal"
require "../src/krikri/python_repr"
require "../src/krikri/py_dump"

module Krikri
  # Make plugin - runs targets in a Makefile. Compatible with
  # community.general.make (behavior matched to its own real Python source,
  # including its idempotency check).
  #
  # Entirely unimplemented before - robertdebock.earlyoom's own "Make
  # earlyoom" handler (`community.general.make: chdir: ...`, notified
  # alongside "Install earlyoom" by the same "Clone repository" task)
  # silently dropped at parse time ("Plugin not available"), so the
  # earlyoom binary was never actually built - the very next handler,
  # "Install earlyoom" (a `copy: src: .../earlyoom remote_src: true`),
  # then failed with "Source file not found".
  #
  # Supported parameters: chdir (required), target, targets, params,
  # file, jobs, make. Idempotency ported exactly from the Ansible module:
  # run the built command with an extra trailing `-q` first (make's own
  # "question mode" - exit 0 if the target is already up to date, exit
  # non-zero if a rebuild is needed); only actually re-run (without
  # `-q`) when that check says a rebuild is needed.
  #
  # Real-module surface (confirmed against ansible-playbook via the
  # make_edge_cases podman-diff case):
  # - parameters.py wording for the missing required chdir and the
  #   target/targets mutual exclusion
  # - the default binary is resolved through PATH as gmake FIRST (real
  #   get_bin_path's non-Linux-first preference), absolute path; an
  #   explicit `make:` param is used verbatim
  # - success/check-mode results carry NO msg - they carry `command`
  #   (the shlex-quoted base command, -q excluded) plus stdout/stderr
  #   rstripped of trailing newlines
  # - a failing rebuild fails with run_command(check_rc)'s shape: the
  #   sanitized stderr as msg, plus rc/stdout
  class MakePlugin < BasePlugin
    # Real community.general.make is an AnsibleModule, whose __init__ runs
    # _check_locale unconditionally: an unavailable locale inherited from
    # the environment or task is replaced with the best parsable locale
    # before run_command spawns gmake. Without the same fallback gmake's
    # /bin/bash recipe shells start under the invalid locale and print
    # bash's setlocale warning to stderr (issue #3187).
    protected def module_locale_fallback? : Bool
      true
    end

    def execute : PluginResult
      # AnsibleModule's path-type coercion (basic.py's _check_type_path:
      # os.path.expandvars then os.path.expanduser) runs before the module
      # body reads a param, so make really chdirs into, reads and execs the
      # EXPANDED text - and the result echoes that expanded text too. Only
      # the raw string reached make before, so `chdir: $WORK/src` ran in
      # the engine's own cwd (a "No rule to make target" failure where real
      # built the project) and `chdir: ~/x` echoed back unexpanded.
      chdir_param = @params["chdir"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: chdir") unless chdir_param
      chdir = expand_tilde(expand_dollar_vars(chdir_param))

      target = explicit_null_param?("target") ? nil : @params["target"]?
      targets = target_list

      # AnsibleModule's mutually_exclusive check counts present keys, in
      # parameters.py's exact wording.
      exclusive_count = (@params.has_key?("target") ? 1 : 0) + (@params.has_key?("targets") ? 1 : 0)
      if exclusive_count > 1
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: target|targets")
      end

      # A bare, empty or null `make:` is passed through exactly as given:
      # real only falls back to get_bin_path when the param IS None, so the
      # empty string really is the executable it tries (and fails) to spawn.
      make_param = explicit_null_param?("make") ? nil : @params["make"]?
      make_bin = make_param.try { |value| expand_tilde(expand_dollar_vars(value)) }
      if make_bin.nil?
        # Real make.py prefers gmake (non-Linux make implementations)
        # before falling back to system make, and get_bin_path returns
        # the ABSOLUTE resolved path - the `command` result echoes it.
        make_bin = which_bin("gmake") || which_bin("make")
        return PluginResult.new(changed: false, failed: true, msg: missing_executable_message("make")) unless make_bin
      end

      jobs_val = jobs_param
      file = explicit_null_param?("file") ? nil : @params["file"]?.try { |value| expand_tilde(expand_dollar_vars(value)) }

      command = [make_bin]
      if jobs = jobs_val
        command << "-j" << py_str(jobs)
      end
      unless file.nil?
        command << "-f" << file
      end

      if target && !target.empty?
        command << target
      elsif targets && !targets.empty?
        command.concat(targets)
      end

      params_val : JSON::Any? = nil
      if @params.has_key?("params") && !explicit_null_param?("params")
        parsed = parse_params_dict(@params["params"])
        unless parsed && parsed.as_h?
          return PluginResult.new(changed: false, failed: true, msg: "params must be a dictionary")
        end
        params_val = parsed
        parsed.as_h.each do |key, value|
          # Real: f"={v!s}" for non-None values (Python str() - a bool
          # becomes "True"/"False", a number its decimal digits), a bare
          # key for None.
          command << if value.raw.nil?
            key
          else
            "#{key}=#{py_str(value)}"
          end
        end
      end

      full_command = command.map { |part| shlex_quote(part) }.join(' ')
      # run_command expands ~ and $VARS in EVERY argv element before Popen
      # (default expand_user_and_vars=True), so the executed target/params
      # resolve while the result's `command` still echoes base_command
      # unexpanded; a failure's `cmd` reports the expanded argv.
      exec_args = command.map { |part| expand_tilde(expand_dollar_vars(part)) }
      exec_full_command = exec_args.map { |part| shlex_quote(part) }.join(' ')
      check_mode = true?(@params["_ansible_check_mode"]?)
      # An explicit `make:` param is used verbatim - real make.py never
      # existence-checks it, so the failure surfaces at run_command's
      # spawn of the -q check: basic.py's OSError handler does
      # fail_json(rc=errno, stdout='', stderr='', msg="Error executing
      # command.", cmd=..., exception=ex) - the [ERROR] header composes
      # "<msg>: <exception>" while the dumped result keeps the bare msg
      # (live-verified against ansible-playbook 2.19.11:
      # `make: /tmp/kpg-work/out2.txt` with no such file). The probe has
      # to reproduce the child's OWN exec resolution (Popen with cwd=chdir:
      # a bare name through PATH, a relative path against chdir), because
      # a `File.exists?` test called `make: gmake` and `make: ./mk`
      # missing where real ran them, and let an existing non-executable
      # file or a directory through to the shell, which reported bash's
      # rc 126 and its own message where real fails the spawn with EACCES
      # (issue #2612).
      if !make_param.nil? && (errno = exec_errno(exec_args[0], chdir))
        return PluginHelpers::RunCommandFailure.exec_failure(exec_args[0], errno, "#{exec_full_command} -q")
      end

      # Real run_command(cwd=chdir) normalizes the directory with
      # abspath(expanduser(cwd)) BEFORE its isdir check (ignore_invalid_cwd
      # True default: only a real directory reaches the subprocess). The
      # expanduser half matters: a `~`-led chdir (`~/awx-operator`) checked
      # as the literal string never exists, so make ran in the engine's own
      # cwd and failed with "No rule to make target '<target>'" where real
      # ansible reached the repo's Makefile (issue #789,
      # jesperberth.awx_k8s_install's "Make deploy"). Running argv directly
      # with cwd, not `cd ... &&` through a wrapper bash, matches Popen's
      # clean gmake environment - bash sources ~/.bashrc for sshd sessions
      # and leaks its exports/stderr into gmake and every recipe child
      # (issue #3193).
      run_chdir = Dir.exists?(chdir) ? chdir : nil

      query_result = remote_exec("#{exec_full_command} -q", argv: exec_args + ["-q"], chdir: run_chdir)
      needs_rebuild = query_result[:exit_code] != 0

      # Ansible reports NO msg anywhere - just stdout/stderr (sanitized
      # rstrip) and the shlex-quoted base command the -q check built.
      # Ansible 2.19.11 registered order (live-verified, `{{ r | to_json }}`):
      # changed, failed, stdout, stderr, target, targets, params, chdir,
      # file, jobs, command - exit_json(changed=..., failed=False, ...)
      # emits failed EXPLICITLY (second), and the module echoes its raw
      # params back (null when absent). stdout_lines/stderr_lines land
      # after command via the register-time lines augmentation, exactly
      # where Ansible's registered result shows them.
      if check_mode
        query_stdout = sanitize(query_result[:stdout])
        query_stderr = sanitize(query_result[:stderr])
        if refusal = utf8_refusal(query_stdout, query_stderr)
          return refusal
        end
        return PluginResult.new(changed: needs_rebuild, failed: false, stdout: query_stdout, stderr: query_stderr, command: full_command,
          failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
          key_order: %w[changed failed stdout stderr target targets params chdir file jobs command])
      end

      unless needs_rebuild
        query_stdout = sanitize(query_result[:stdout])
        query_stderr = sanitize(query_result[:stderr])
        if refusal = utf8_refusal(query_stdout, query_stderr)
          return refusal
        end
        return PluginResult.new(changed: false, failed: false, stdout: query_stdout, stderr: query_stderr, command: full_command,
          failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
          key_order: %w[changed failed stdout stderr target targets params chdir file jobs command])
      end

      result = remote_exec(exec_full_command, argv: exec_args, chdir: run_chdir)
      unless result[:exit_code] == 0
        if refusal = utf8_refusal(result[:stdout], result[:stderr])
          return refusal
        end
        # Real run_command(check_rc=True) fails with fail_json(cmd=<the
        # shlex-quoted failing command>, rc, stdout, stderr, msg=<stderr
        # rstripped of ALL trailing whitespace - no "make failed:" prefix>).
        # The stdout/stderr here are run_command's RAW values (the module's
        # own sanitize_output return never happens - fail_json raises), and
        # the action layer derives *_lines from those raw values
        # (action/__init__.py), so stderr keeps its trailing newline while
        # msg loses it. The old shape carried none of cmd/*_lines
        # (issue #789: the fatal dump was missing "cmd", "stderr_lines" and
        # "stdout_lines"). msg is not the bare stderr: run_command builds
        # it as heuristic_log_sanitize(stderr.rstrip), whose crude
        # user:pass@host scrubbing mangles text that merely LOOKS like a
        # credential (issue #2612: gmake's `-f ''` help text, whose
        # `Report bugs to <bug-make@gnu.org>` line real reports as
        # "gmake:********@gnu.org>").
        return PluginResult.new(changed: false, failed: true,
          msg: PluginHelpers::HeuristicLogSanitize.sanitize(result[:stderr].rstrip),
          cmd: exec_full_command,
          rc: result[:exit_code],
          stdout: result[:stdout],
          stderr: result[:stderr],
          stdout_lines: PluginHelpers::AnsibleSplitlines.split(result[:stdout]),
          stderr_lines: PluginHelpers::AnsibleSplitlines.split(result[:stderr]),
          key_order: ["changed", "cmd", "msg", "rc", "stdout", "stderr", "stdout_lines", "stderr_lines"])
      end

      final_stdout = sanitize(result[:stdout])
      final_stderr = sanitize(result[:stderr])
      if refusal = utf8_refusal(final_stdout, final_stderr)
        return refusal
      end
      PluginResult.new(changed: true, failed: false, stdout: final_stdout, stderr: final_stderr, command: full_command,
        failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
        key_order: %w[changed failed stdout stderr target targets params chdir file jobs command])
    end

    private def utf8_refusal(*parts : String) : PluginResult?
      parts.each do |part|
        next if part.valid_encoding?
        if refusal = PluginHelpers::StrictUtf8Response.refusal_result(part.to_slice)
          return refusal
        end
      end
      nil
    end

    private def py_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil                  then "None"
      when String               then raw
      when Bool                 then raw ? "True" : "False"
      when Int64, Int32, UInt64 then raw.to_s
      when Float64              then PyDump.py_float_str(raw)
      when Array(JSON::Any)
        "[" + raw.map { |item| py_repr(item) }.join(", ") + "]"
      when Hash(String, JSON::Any)
        "{" + raw.map { |key, item| "#{PythonRepr.string(key)}: #{py_repr(item)}" }.join(", ") + "}"
      else
        value.to_s
      end
    end

    private def py_repr(value : JSON::Any) : String
      raw = value.raw
      raw.is_a?(String) ? PythonRepr.string(raw) : py_str(value)
    end

    # AnsibleModule's check_type_dict over the wire text of `params`:
    # a JSON/Python-literal object, or the quote-aware key=value syntax,
    # coerced to the dict the module body then reads and echoes.
    private def parse_params_dict(raw : String) : JSON::Any?
      if raw.strip.starts_with?('{')
        parsed = JSON.parse(raw) rescue nil
        return parsed if parsed && parsed.as_h?
        literal = PythonLiteral.dict_json(raw)
        return literal if literal && literal.as_h?
        return nil
      end
      return nil unless raw.includes?('=')
      fields = kv_fields(raw)
      return nil unless fields.all?(&.includes?('='))
      result = Hash(String, JSON::Any).new
      fields.each do |field|
        key, value = field.split('=', 2)
        result[key] = JSON::Any.new(value)
      end
      JSON::Any.new(result)
    end

    private def kv_fields(raw : String) : Array(String)
      fields = [] of String
      field_buffer = ""
      in_quote : Char? = nil
      in_escape = false
      raw.strip.each_char do |char|
        if in_escape
          field_buffer += char
          in_escape = false
        elsif char == '\\'
          in_escape = true
        elsif in_quote.nil? && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote == char
          in_quote = nil
        elsif in_quote.nil? && (char == ',' || char == ' ')
          fields << field_buffer unless field_buffer.empty?
          field_buffer = ""
        else
          field_buffer += char
        end
      end
      fields << field_buffer unless field_buffer.empty?
      fields
    end

    # AnsibleModule's check_type_int over a string: Decimal(value) must
    # have no fractional part, so "3.0", "02", "+5" and "1e2" all
    # become the int that both `-j` and the result echo.
    private def parse_python_int_text(text : String) : Int64?
      match = /\A([+-]?)([0-9_]*)(?:\.([0-9_]*))?(?:[eE]([+-]?[0-9]+))?\z/.match(text.strip)
      return nil unless match
      int_part = match[2].delete('_')
      frac_part = (match[3]? || "").delete('_')
      return nil if int_part.empty? && frac_part.empty?
      digits = (int_part + frac_part).lstrip('0')
      return 0_i64 if digits.empty?
      exponent_text = match[4]?
      exponent = exponent_text ? exponent_text.to_i? : 0
      return nil unless exponent
      return nil if exponent.abs > 1000
      shift = exponent - frac_part.size
      if shift < 0
        trim = -shift
        return nil if digits.size < trim
        return nil unless digits[digits.size - trim, trim].chars.all?('0')
        digits = digits[0...digits.size - trim]
        return 0_i64 if digits.empty?
      else
        return nil if digits.size + shift > 19
        digits += "0" * shift
      end
      unsigned = digits.to_u64?
      return nil unless unsigned
      negative = match[1]? == "-"
      if unsigned > Int64::MAX.to_u64
        return Int64::MIN if negative && unsigned == Int64::MAX.to_u64 + 1
        return nil
      end
      negative ? -unsigned.to_i64 : unsigned.to_i64
    end

    # AnsibleModule's list coercion for `targets`: a STRING is split on ','
    # with no trimming (so `targets: "one, two"` really does ask make for
    # " two", and "" becomes [""], a truthy one-element list), while a
    # native list reaches the module as-is. krikri's wire comma-joins a
    # plain YAML list, but a whole-span templated `targets: "{{ var }}"`
    # arrives as a real array and an explicit `[]` as the text "[]":
    # splitting those as one string ran `make '["one"' '"two"]'` and failed
    # where real ran both targets, and `[]` became the literal target "[]"
    # (issue #2612).
    private def target_list : Array(String)?
      return nil unless @params.has_key?("targets")
      return nil if explicit_null_param?("targets")
      if (native = non_string_param("targets")) && (members = native.as_a?)
        return members.map { |member| Krikri.non_string_param_text(member) }
      end

      text = @params["targets"]
      # An empty list reaches the plugin wire as the TEXT "[]" (see
      # parse_module_params' empty-container branch, which keeps a literal
      # `[]` distinguishable from ""), so decode a leading-bracket array
      # rather than treating it as one target named "[]". That branch
      # already collapses `[]` and a template rendering an empty list onto
      # the same text, so a target literally named "[]" (a quoted string)
      # is the one spelling this reads as the empty list.
      if text.starts_with?('[') && (parsed = (JSON.parse(text) rescue nil))
        if members = parsed.as_a?
          return members.map { |member| Krikri.non_string_param_text(member) }
        end
      end

      text.split(',')
    end

    # AnsibleModule's int coercion of `jobs` - the result echoes the int the
    # module ran with, not the string the task spelled (issue #2612:
    # `jobs: 2` registered `"jobs": "2"`). A native bool is also a Python
    # int (check_type_int returns it unchanged), so it stays True/False.
    private def jobs_param : JSON::Any?
      return nil unless @params.has_key?("jobs")
      return nil if explicit_null_param?("jobs")
      if native = non_string_param("jobs")
        case raw = native.raw
        when Bool
          return native
        when Int64
          return native
        when Int32
          return JSON::Any.new(raw.to_i64)
        when Float64
          if raw == raw.trunc && raw >= Int64::MIN && raw <= Int64::MAX
            return JSON::Any.new(raw.to_i64)
          end
        end
      end
      text = @params["jobs"]
      if parsed = parse_python_int_text(text)
        JSON::Any.new(parsed)
      else
        JSON::Any.new(text)
      end
    end

    # The errno run_command's Popen would die with spawning *exe*, or nil
    # when the child would exec it. A relative path resolves against *cwd*
    # (Popen's own cwd is chdir, so `make: ./mk` means chdir/mk), a bare
    # name through execvpe's PATH search.
    private def exec_errno(exe : String, cwd : String) : Int32?
      probe = exe
      if !exe.empty? && !exe.starts_with?('/') && exe.includes?('/')
        probe = File.join(Dir.exists?(cwd) ? cwd : Dir.current, exe)
      end
      failure = PluginHelpers::RunCommandFailure.exec_check(probe)
      return nil unless failure

      # ENOEXEC is not a failure real ever reports: glibc's execvpe re-runs
      # an executable file it cannot identify through /bin/sh, and the shell
      # this plugin's own command goes through does the same, so such a
      # `make:` really does run.
      return nil if failure[0] == 8

      # An EMPTY executable is EACCES to Python, not the ENOENT exec_check's
      # PATH walk answers: execvpe turns "" into one directory candidate per
      # PATH entry, and the kernel reports each of those EACCES.
      exe.empty? ? 13 : failure[0]
    end

    # Real sanitize_output: None -> "", else rstrip("\r\n").
    private def sanitize(output : String) : String
      output.rstrip("\r\n")
    end

    # Real get_bin_path: absolute path of the first executable match in
    # PATH order.
    private def which_bin(name : String) : String?
      paths = ENV["PATH"]?.try(&.split(':')) || ["/usr/bin", "/bin"]
      paths.each do |dir|
        candidate = "#{dir}/#{name}"
        return candidate if File::Info.executable?(candidate) && !File.directory?(candidate)
      end
      nil
    end

    # Python shlex.quote: bare only when every char is in
    # [\w@%+=:,./-] (ASCII), else single-quoted with '"'"'" escaping.
    private def shlex_quote(value : String) : String
      return "''" if value.empty?
      return value if value.matches?(/\A[A-Za-z0-9_@%+=:,.\-\/]+\z/)

      "'" + value.gsub("'", "'\"'\"'") + "'"
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::MakePlugin.new(config)
plugin.run
