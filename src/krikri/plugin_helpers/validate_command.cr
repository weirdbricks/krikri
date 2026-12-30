require "system/user"
require "../shell"
require "./ansible_splitlines"
require "./run_command_failure"

module Krikri
  module PluginHelpers
    # Ansible's `validate:` parameter, run the way AnsibleModule.run_command
    # runs it.
    #
    # Every module that has the parameter (copy.py, template.py,
    # lineinfile.py, blockinfile.py, replace.py, assemble.py) hands
    # run_command a STRING, and run_command shlex-splits a string and
    # execve()s that argv directly - `shell = False`, no /bin/sh anywhere in
    # the path (basic.py's run_command). The consequences the plugins have
    # to reproduce:
    #
    # 1. Quotes in the command are argv quoting, not shell quoting: the
    #    role's own `validate: 'visudo -cf "%s"'` (issue #2215) hands visudo
    #    the path without the quotes.
    # 2. `>`, `|`, `;`, `&&` and a leading `!` are ordinary argv words. They
    #    are NOT shell syntax, so `validate: "cat %s > /dev/null"` makes cat
    #    open a file named `>` and fail - live-verified against
    #    ansible-playbook 2.21.6, which reports
    #    `{"exit_status": 1, "msg": "failed to validate", "stderr": "cat: '>':
    #    No such file or directory\n", "stdout": "hello world\n", ...}`.
    # 3. Each word is expanded with Python's
    #    `os.path.expanduser(os.path.expandvars(word))` before the exec
    #    (run_command's expand_user_and_vars, on by default).
    # 4. A validator that is not installed never reaches the module's own
    #    `if rc != 0` branch: run_command's OSError handler fail_jsons FIRST,
    #    with rc = the execve errno, empty streams, msg "Error executing
    #    command." and the "[Errno N] <reason>: b'<exe>'" exception text
    #    (RunCommandFailure's exec_failure shape), which is what the [ERROR]
    #    block renders as "Module failed: Error executing command: ...".
    #    Running the command through `/bin/sh -c` instead turns that into a
    #    child that DID start (rc 127, "/bin/sh: 1: <exe>: not found" on
    #    stderr), which is how krikri reported aalaesar.manage-bind's
    #    "Setup default zones" task before issue #2482:
    #      real:   {"checksum": ..., "cmd": "/usr/sbin/named-checkzone db.root
    #              <TMP>", "msg": "Error executing command.", "rc": 2, ...}
    #      krikri: {"exit_status": 127, "msg": "failed to validate", "stderr":
    #              "/bin/sh: 1: /usr/sbin/named-checkzone: not found\n", ...}
    #
    # All six modules share this one runner, so a validate: command behaves
    # identically whichever module carries it.
    module ValidateCommand
      extend self

      # `ok`/`rc`/the two raw streams of a validator that actually ran;
      # `exec_failure` is the run_command failure result instead when it
      # never started (and then every other field is the empty/zero one).
      alias Outcome = NamedTuple(
        ok: Bool,
        rc: Int32,
        stdout: String,
        stderr: String,
        exec_failure: Krikri::PluginResult?)

      # Runs *validate_cmd* against *path*, substituting the staged path for
      # `%s` exactly as the modules' own `validate % tempfile` does (raw
      # splice, and `%%` collapsed to a single `%` as Python's % formatting
      # does). *environment* is the task's `environment:` dict, which real
      # ansible puts on the module process: it decides PATH lookups, HOME
      # and `$VAR` expansion, and it is what the validator runs with.
      def run(validate_cmd : String, path : String, environment : Hash(String, String)? = nil) : Outcome
        formatted, format_error = format_template(validate_cmd, path)
        if format_error
          failure = Krikri::PluginResult.module_crash(format_error)
          return {ok: false, rc: 1, stdout: "", stderr: "", exec_failure: failure}
        end
        argv = begin
          Shell.shlex_split(formatted).map do |word|
            expand_user_and_vars(word, environment)
          end
        rescue ex : Shell::ShlexError
          # run_command shlex-splits its string before spawning; shlex's
          # ValueError makes the module's top-level handler fail_json with
          # "Invalid command syntax in run_command" and the shlex text as
          # the exception (live-verified against ansible-core 2.21.6).
          failure = Krikri::PluginResult.new(changed: false, failed: true, msg: "Invalid command syntax in run_command")
          failure.extra["exception"] = JSON::Any.new(ex.message.to_s)
          return {ok: false, rc: 1, stdout: "", stderr: "", exec_failure: failure}
        end
        exe = argv.first?
        unless exe
          # Python skips an empty `validate:` outright (`if validate:`, and
          # "" is falsy), so nothing reaches run_command for it.
          return {ok: true, rc: 0, stdout: "", stderr: "", exec_failure: nil}
        end

        cleaned = RunCommandFailure.clean_args(argv)
        if errno_reason = RunCommandFailure.exec_check(exe, environment.try(&.["PATH"]?))
          return exec_failure_outcome(exe, errno_reason[0], cleaned)
        end

        execute(exe, argv, environment, cleaned)
      end

      # copy.py's and template.py's validate failure:
      # fail_json(msg="failed to validate", exit_status=rc, stdout=out,
      # stderr=err), the streams RAW and unstripped. *checksum* is the staged
      # content's sha1: the copy ACTION plugin (and template's action through
      # it) fills local_checksum into ANY result lacking one, run_command
      # failures included, which is why the issue's fatal carries it.
      def copy_failure(outcome : Outcome, checksum : String) : Krikri::PluginResult
        if failure = outcome[:exec_failure]
          failure.extra["checksum"] = JSON::Any.new(checksum)
          return failure
        end

        stdout = outcome[:stdout]
        stderr = outcome[:stderr]
        Krikri::PluginResult.new(
          changed: false,
          failed: true,
          msg: "failed to validate",
          checksum: checksum,
          exit_status: outcome[:rc],
          stdout: stdout,
          stdout_lines: AnsibleSplitlines.split(stdout),
          stderr: stderr,
          stderr_lines: AnsibleSplitlines.split(stderr),
        )
      end

      # lineinfile.py's, blockinfile.py's, replace.py's and assemble.py's
      # validate failure: fail_json(msg="failed to validate: rc:%s error:%s"
      # % (rc, err)) - STDERR alone, unstripped, and no stdout/rc keys. The
      # msg real dumps therefore ends with the validator's own trailing
      # newline, which is why its [ERROR] block shows a blank line before
      # `Origin:` (live-verified against 2.21.6, issue #2482).
      def edit_failure(outcome : Outcome) : Krikri::PluginResult
        if failure = outcome[:exec_failure]
          return failure
        end

        Krikri::PluginResult.new(
          changed: false,
          failed: true,
          msg: "failed to validate: rc:#{outcome[:rc]} error:#{outcome[:stderr]}",
        )
      end

      private def execute(exe : String, argv : Array(String), environment : Hash(String, String)?, cleaned : String) : Outcome
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        status = Process.run(exe, argv[1..], output: stdout, error: stderr, env: environment)
        {
          ok: status.success?, rc: status.exit_code,
          stdout: stdout.to_s, stderr: stderr.to_s, exec_failure: nil,
        }
      rescue ex : File::Error
        # exec_check above already answered every deterministic case; this
        # covers a binary that vanished between the check and the spawn.
        errno = ex.os_error.try(&.value.to_i32) || 2
        exec_failure_outcome(exe, errno, cleaned)
      end

      private def exec_failure_outcome(exe : String, errno : Int32, cleaned : String) : Outcome
        failure = RunCommandFailure.exec_failure(exe, errno, cleaned)
        {ok: false, rc: errno, stdout: "", stderr: "", exec_failure: failure}
      end

      # Ansible's own substitution is a bare `validate % tempfile` in every
      # module that has the parameter: Python's %-formatting of one string
      # argument. The staged path is spliced in RAW and any quoting is the
      # playbook command's own. Shell-quoting it here made those quotes part
      # of the filename - `validate: 'visudo -cf "%s"'` reached visudo as
      # `"'/etc/sudoers.tmp'"`, which it reported as missing, failing a task
      # real Ansible changed (issue #2215, devoinc.sudo). Format errors
      # (more than one conversion, %%s, incomplete %, %d with a str) raise
      # out of replace.py/copy.py/etc as a module crash, so they come back
      # as the crash text.
      private def format_template(template : String, arg : String) : {String, String?} # ameba:disable Metrics/CyclomaticComplexity
        chars = template.chars
        output = String::Builder.new
        i = 0
        used_arg = false
        while i < chars.size
          char = chars[i]
          if char != '%'
            output << char
            i += 1
            next
          end

          i += 1
          return {output.to_s, "incomplete format"} if i >= chars.size
          if chars[i] == '%'
            output << '%'
            i += 1
            next
          end
          return {output.to_s, "format requires a mapping"} if chars[i] == '('

          flags = String::Builder.new
          while i < chars.size && "#0- +".includes?(chars[i])
            flags << chars[i]
            i += 1
          end

          width_value : Int32? = nil
          if i < chars.size && chars[i] == '*'
            return {output.to_s, "* wants int"}
          else
            width_start = i
            while i < chars.size && chars[i].ascii_number?
              i += 1
            end
            unless width_start == i
              width_value = chars[width_start...i].join.to_i?
            end
          end

          precision_value : Int32? = nil
          if i < chars.size && chars[i] == '.'
            i += 1
            if i < chars.size && chars[i] == '*'
              return {output.to_s, "* wants int"}
            else
              precision_start = i
              while i < chars.size && chars[i].ascii_number?
                i += 1
              end
              precision_value = chars[precision_start...i].join.to_i?
            end
          end

          i += 1 if i < chars.size && "hlL".includes?(chars[i])
          return {output.to_s, "incomplete format"} if i >= chars.size

          conversion = chars[i]
          return {output.to_s, "not enough arguments for format string"} if used_arg
          case conversion
          when 's', 'r', 'a'
            used_arg = true
            value = case conversion
                    when 'r' then "'#{escape_single_quoted(arg)}'"
                    when 'a' then "'#{escape_single_quoted(arg)}'"
                    else          arg
                    end
            if (precision = precision_value) && value.size > precision
              value = value[0, precision]
            end
            if (width = width_value) && value.size < width
              padding = (flags.to_s.includes?('-') ? "" : " " * (width - value.size))
              value = flags.to_s.includes?('-') ? value + (" " * (width - value.size)) : padding + value
            end
            output << value
          when 'd', 'i', 'u'
            return {output.to_s, "%#{conversion} format: a real number is required, not str"}
          when 'o', 'x', 'X'
            return {output.to_s, "%#{conversion} format: an integer is required, not str"}
          when 'e', 'E', 'f', 'F', 'g', 'G'
            return {output.to_s, "must be real number, not str"}
          when 'c'
            return {output.to_s, "%c requires int or char"} unless arg.size == 1
            used_arg = true
            output << arg
          else
            return {output.to_s, "unsupported format character '#{conversion}' (0x#{conversion.ord.to_s(16)}) at index #{i}"}
          end
          i += 1
        end
        unless used_arg
          return {output.to_s, "not all arguments converted during string formatting"}
        end
        {output.to_s, nil}
      end

      private def escape_single_quoted(text : String) : String
        String.build do |builder|
          text.each_char do |char|
            case char
            when '\\' then builder << "\\\\"
            when '\'' then builder << "\\'"
            else           builder << char
            end
          end
        end
      end

      # run_command's per-word `os.path.expanduser(os.path.expandvars(x))`.
      private def expand_user_and_vars(word : String, environment : Hash(String, String)?) : String
        expand_home(expand_env_vars(word, environment), environment)
      end

      # os.path.expandvars: `$NAME` and `${NAME}` come from the environment,
      # and a name that is not set is left VERBATIM (Python's lookup, not a
      # shell's empty expansion); `$$FOO` is the literal `$` followed by the
      # expansion of `$FOO`, and a `$` that starts no name is verbatim.
      private def expand_env_vars(word : String, environment : Hash(String, String)?) : String
        return word unless word.includes?('$')

        word.gsub(/\$(\w+|\{[^}]*\})/) do |spec|
          name = spec.starts_with?("${") ? spec[2...-1] : spec[1..]
          env_value(name, environment) || spec
        end
      end

      # os.path.expanduser: only a LEADING `~` expands, either bare (the
      # module process's $HOME first, its passwd entry second) or `~user`.
      private def expand_home(word : String, environment : Hash(String, String)?) : String
        return word unless word.starts_with?('~')

        slash = word.index('/') || word.size
        name = word[1...slash]
        rest = word[slash..]
        home = if name.empty?
                 env_value("HOME", environment) || System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
               else
                 System::User.find_by?(name: name).try(&.home_directory)
               end
        home ? home + rest : word
      end

      private def env_value(name : String, environment : Hash(String, String)?) : String?
        if environment
          return environment[name] if environment.has_key?(name)
        end
        ENV[name]?
      end
    end
  end
end
