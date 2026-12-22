#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"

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

      target = @params["target"]?
      targets = target_list

      # AnsibleModule's mutually_exclusive check counts non-empty
      # values, in parameters.py's exact wording.
      exclusive_count = (target && !target.empty? ? 1 : 0) + (targets && !targets.empty? ? 1 : 0)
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
      file = @params["file"]?.try { |value| expand_tilde(expand_dollar_vars(value)) }

      command = [make_bin]
      if jobs = @params["jobs"]?
        command << "-j" << jobs
      end
      if file
        command << "-f" << file
      end

      if target && !target.empty?
        command << target
      elsif targets && !targets.empty?
        command.concat(targets)
      end

      params_val : JSON::Any? = nil
      if params_json = @params["params"]?.presence
        parsed = JSON.parse(params_json) rescue nil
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
      if !make_param.nil? && (errno = exec_errno(make_bin, chdir))
        return PluginHelpers::RunCommandFailure.exec_failure(make_bin, errno, "#{full_command} -q")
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

      query_result = remote_exec("#{full_command} -q", argv: command + ["-q"], chdir: run_chdir)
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
        return PluginResult.new(changed: needs_rebuild, failed: false, stdout: sanitize(query_result[:stdout]), stderr: sanitize(query_result[:stderr]), command: full_command,
          failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
          key_order: %w[changed failed stdout stderr target targets params chdir file jobs command])
      end

      return PluginResult.new(changed: false, failed: false, stdout: sanitize(query_result[:stdout]), stderr: sanitize(query_result[:stderr]), command: full_command,
        failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
        key_order: %w[changed failed stdout stderr target targets params chdir file jobs command]) unless needs_rebuild

      result = remote_exec(full_command, argv: command, chdir: run_chdir)
      unless result[:exit_code] == 0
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
          cmd: full_command,
          rc: result[:exit_code],
          stdout: result[:stdout],
          stderr: result[:stderr],
          stdout_lines: PluginHelpers::AnsibleSplitlines.split(result[:stdout]),
          stderr_lines: PluginHelpers::AnsibleSplitlines.split(result[:stderr]),
          key_order: ["changed", "cmd", "msg", "rc", "stdout", "stderr", "stdout_lines", "stderr_lines"])
      end

      PluginResult.new(changed: true, failed: false, stdout: sanitize(result[:stdout]), stderr: sanitize(result[:stderr]), command: full_command,
        failed_flag: true, target: target, targets: targets, params: params_val, chdir: chdir, file: file, jobs: jobs_val,
        key_order: %w[changed failed stdout stderr target targets params chdir file jobs command])
    end

    private def py_str(value : JSON::Any) : String
      case value.raw
      when String  then value.as_s
      when Bool    then value.as_bool ? "True" : "False"
      when Int64   then value.as_i64.to_s
      when Float64 then value.as_f.to_s
      else              value.to_s
      end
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
    # `jobs: 2` registered `"jobs": "2"`).
    private def jobs_param : JSON::Any?
      @params["jobs"]?.try { |value| (parsed = value.to_i64?) ? JSON::Any.new(parsed) : JSON::Any.new(value) }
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
    # [\w@%+=:,./-] (ASCII), else single-quoted with '"'" escaping.
    private def shlex_quote(value : String) : String
      return "''" if value.empty?
      return value if value.matches?(/\A[\w@%+=:,.\-\/]+\z/)

      Shell.single_quote(value)
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::MakePlugin.new(config)
plugin.run
