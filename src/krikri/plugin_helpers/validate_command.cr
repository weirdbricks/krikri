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
        argv = Shell.shlex_split(substitute_path(validate_cmd, path)).map do |word|
          expand_user_and_vars(word, environment)
        end
        exe = argv.first?
        unless exe
          # Python skips an empty `validate:` outright (`if validate:`, and
          # "" is falsy), so nothing reaches run_command for it.
          return {ok: true, rc: 0, stdout: "", stderr: "", exec_failure: nil}
        end

        cleaned = argv.join(" ")
        if errno_reason = RunCommandFailure.exec_check(exe, environment.try(&.["PATH"]?))
          return exec_failure_outcome(exe, errno_reason[0], errno_reason[1], cleaned)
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
        exec_failure_outcome(exe, errno, errno_reason(errno), cleaned)
      end

      private def exec_failure_outcome(exe : String, errno : Int32, reason : String, cleaned : String) : Outcome
        failure = RunCommandFailure.exec_failure(exe, errno, reason, cleaned)
        {ok: false, rc: errno, stdout: "", stderr: "", exec_failure: failure}
      end

      private def errno_reason(errno : Int32) : String
        case errno
        when 13 then "Permission denied"
        when  8 then "Exec format error"
        else         "No such file or directory"
        end
      end

      # Ansible's own substitution is a bare `validate % tempfile` in every
      # module that has the parameter, so the staged path is spliced in RAW
      # and any quoting is the playbook command's own. Shell-quoting it here
      # made those quotes part of the filename - `validate: 'visudo -cf
      # "%s"'` reached visudo as `"'/etc/sudoers.tmp'"`, which it reported as
      # missing, failing a task real Ansible changed (issue #2215,
      # devoinc.sudo).
      private def substitute_path(validate_cmd : String, path : String) : String
        validate_cmd.gsub(/%[s%]/) do |spec|
          spec == "%%" ? "%" : path
        end
      end

      # run_command's per-word `os.path.expanduser(os.path.expandvars(x))`.
      private def expand_user_and_vars(word : String, environment : Hash(String, String)?) : String
        expand_home(expand_env_vars(word, environment), environment)
      end

      # os.path.expandvars: `$NAME` and `${NAME}` come from the environment,
      # and an unset name expands to NOTHING (Python's os.environ lookup, not
      # a shell's "leave it alone"); `$$FOO` is the literal `$` followed by
      # the expansion of `$FOO`, and a `$` that starts no name is verbatim.
      private def expand_env_vars(word : String, environment : Hash(String, String)?) : String
        return word unless word.includes?('$')

        word.gsub(/\$(\w+|\{[^}]*\})/) do |spec|
          name = spec.starts_with?("${") ? spec[2...-1] : spec[1..]
          env_value(name, environment) || ""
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
