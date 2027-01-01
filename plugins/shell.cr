#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/script_pty_capture"
require "../src/krikri/plugin_helpers/pty_command_runner"

module Krikri
  # Shell Plugin - Execute shell commands with full shell features
  #
  # Parameters:
  #   cmd (required): Shell command to execute
  #   creates (optional): Skip if this file exists
  #   removes (optional): Skip if this file doesn't exist
  #   chdir (optional): Change directory before executing
  #   executable (optional): Shell to use (default: /bin/sh)
  #   argv (optional): Exact argument list, run through the shell
  #     element-wise-quoted and joined (Ansible behavior)
  #   stdin (optional): Data piped to the command's stdin
  #   stdin_add_newline (optional): Append a newline to stdin: (default true)
  #   strip_empty_ends (optional): Rstrip trailing newlines from
  #     stdout:/stderr: (default true)
  #   check_mode (optional): Dry-run mode (always skips for shell)
  #
  # Examples:
  #   shell: echo "Hello" > /tmp/hello.txt
  #
  #   shell: find /var/log -name "*.log" | grep ERROR
  #   args:
  #     creates: /tmp/search-done
  #
  # stdout:/stderr: are rstripped of a trailing \r\n before being returned,
  # matching Ansible's own AnsibleModule.run_command() - see
  # command.cr's own doc comment for how this was found (a real playbook
  # over real SSH comparing captured stdout against a constant).
  class ShellPlugin < BasePlugin
    protected def module_locale_fallback? : Bool
      true
    end

    # ansible.builtin.shell's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.shell). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[stdin_add_newline]
    end

    include PluginHelpers::AnsibleArgValidation

    # ansible-core 2.19.11's registered command/shell result key
    # order - live-verified via `{{ r | to_json }}` on a registered
    # shell: task (the -v dump sorts alphabetically, so the order is
    # only observable programmatically). Same module dict as command's
    # (see command.cr's SUCCESS_KEY_ORDER comment): changed/stdout/
    # stderr/rc/cmd/start/end/delta/msg, then stdout_lines/stderr_lines,
    # failed: false last, with `skipped` inserted between msg and
    # stdout_lines on the check-mode variant (live-verified both shapes,
    # plus the creates:/removes: skip path with null start/end/delta -
    # shell's `cmd` is the command STRING where command's is the argv
    # LIST, same position either way).
    private SUCCESS_KEY_ORDER = %w[changed stdout stderr rc cmd start end delta msg skipped stdout_lines stderr_lines failed warnings]

    # The FAILED (rc != 0) shape is NOT the success order with `failed`
    # moved: Ansible's registered failure runs the module dict
    # (changed/stdout/stderr/rc/cmd/start/end/delta), then fail_json's
    # failed/msg, then stdout_lines/stderr_lines, then the controller's
    # exception - live-verified against ansible-core 2.19.11 for shell
    # (identical to command's, see command.cr's FAILED_KEY_ORDER).
    private FAILED_KEY_ORDER = %w[changed stdout stderr rc cmd start end delta failed msg stdout_lines stderr_lines exception]

    # Real shell module's own argspec - which IS command.py's (bookworm
    # ansible-core 2.14, the harness reference): the shell module is
    # command.py with _uses_shell=True, and its unsupported-parameters
    # message even names itself "ansible.legacy.command" when invoked as
    # ansible.builtin.shell (live-verified via the podman-diff
    # shell_edge_cases SH14 case). Note the list has NO cmd: and NO
    # expand_argument_vars:/warn: - cmd: is an ACTION-plugin-level param
    # the action plugin folds into _raw_params before the module ever
    # sees it (same seam as apt.cr's `use:` note), so it is accepted here
    # but not advertised; expand_argument_vars:/warn: simply don't exist
    # on 2.14 and fail like any other unknown param.
    private SHELL_SPEC = {
      "_raw_params"       => [] of String,
      "_uses_shell"       => [] of String,
      "argv"              => [] of String,
      "chdir"             => [] of String,
      "creates"           => [] of String,
      "executable"        => [] of String,
      "removes"           => [] of String,
      "stdin"             => [] of String,
      "stdin_add_newline" => [] of String,
      "strip_empty_ends"  => [] of String,
    }

    property? check_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    # See command.cr's copy for the full rationale: relative
    # creates:/removes: resolve against chdir: for the existence check,
    # absolute paths are used as-is. Unlike command.cr, shell.cr keeps
    # chdir raw for the `cd` itself (the shell expands ~), so the tilde
    # expansion happens here, on the check path only.
    private def resolve_against_chdir(path : String, chdir : String?) : String
      expanded = expand_tilde(path)
      return expanded if chdir.nil? || expanded.starts_with?('/')
      File.join(expand_tilde(chdir), expanded)
    end

    def execute : PluginResult
      # AnsibleModule setup validation (wording via the shared
      # helper, live-verified vs bookworm 2.14 via the podman-diff
      # shell_edge_cases SH14 case): any param outside the
      # shell/command argspec fails BEFORE anything runs - previously
      # only warn:/expand_argument_vars: were hand-rolled, and with
      # 2.19-era wordings ("(shell)" / "(ansible.legacy.shell)") that
      # don't match the 2.14 harness reference (which names the module
      # ansible.legacy.command with the 10-param supported list).
      unsupported = unsupported_param_keys(@params, SHELL_SPEC).reject { |k| k == "cmd" }
      unless unsupported.empty?
        return unsupported_params_error("ansible.legacy.command", unsupported, SHELL_SPEC)
      end

      # Same `warn:` rejection as command.cr - ansible-core 2.19
      # rejects the removed param identically (message adjusted for the
      # shell module's own supported-parameter list; the tail after
      # "warn." matches ansible-core 2.19's shell argspec).
      # (The warn:/expand_argument_vars: rejections used to be hand-rolled
      # here with 2.19-era wordings; the general argspec check above
      # covers both under the 2.14 reference - see its comment.)

      # Get command (supports direct string, 'cmd' parameter, or 'argv')
      cmd = @params["_raw_params"]? || @params["cmd"]?
      argv = @params["argv"]?
      unless cmd || argv
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "no command given"
        )
      end

      # Bool-typed params: AnsibleModule type-converts them at module
      # setup, after the required-args gate above - now via the shared
      # BasePlugin#validate_bool_params! (see its block comment).
      # Real command.py reports datetime.datetime.now(), the target's local
      # wall clock, not UTC (issue #3068).
      started_at = Time.local
      validate_bool_params!

      # `argv:` works identically on shell to command's argv: - real
      # 2.19.4 shares the same underlying module implementation (the
      # shell module IS command.py with _uses_shell=True), where
      # `args = args or argv` picks the argv list and basic.py's
      # run_command, with use_unsafe_shell=True, shlex_quote's each
      # element and joins them with spaces before the shell ever sees
      # the string. Live-verified: `shell: {argv: [echo, "hello
      # world"]}` -> stdout "hello world". (argv: isn't in shell's own
      # public docs even though it's functional there.) Element-wise
      # single-quoting here is shell-equivalent to shlex_quote and
      # never whitespace-splits an element - that's the whole point of
      # argv: over cmd:/free-form.
      argv_parts = argv.try { |raw| parse_argv_list(raw) }

      # real command.py's args resolution, verbatim (post-validation):
      #   args = module.params['_raw_params'] or module.params['cmd']
      #   args = args or argv          # (the `if not shell and args`
      #                                #  shlex split never runs for shell)
      #   r['cmd'] = args
      # Every falsy step matters: an explicit-null (the wire demotes YAML
      # `cmd:` to "") or EMPTY source falls through to the argv list, and
      # a whitespace-only source stays TRUTHY here (there is no shlex
      # split for shell) and runs `sh -c '   '` - only the empty source
      # with no argv: resolves to None, which run_command raises its
      # "Argument 'args' to run_command must be list or string" TypeError
      # for (rc 257, cmd kept null on the wire; live-verified vs 2.21.6).
      # That shape is emitted at the run_command call site below (after
      # chdir:/creates:/removes:/check mode, exactly where real's
      # run_command raises it), not here.
      raw_source = @params["_raw_params"]?
      source = (raw_source && !raw_source.empty?) ? raw_source : @params["cmd"]?
      # A raw: dispatch through this plugin has NO run_command TypeError to
      # raise - raw.py is an action plugin with no module side and hands the
      # command text straight to the connection - so the empty `_raw_params`
      # raw_missing_command_params filled for a no-command-source raw with
      # `executable:` (issue #766) is the EMPTY COMMAND `<executable> -c ''`
      # runs, not a falsy-args failure. The executor's crash gate has
      # already failed the executable-less cases (issue #765) before this
      # plugin ever runs.
      raw_dispatch = true?(@params["_ansible_raw_dispatch"]?) ||
                     (@params["_module_name"]? || "ansible.builtin.shell").split(".").last == "raw"
      effective_args = (source && !source.empty?) ? source : (raw_dispatch ? "" : argv_parts)
      # Ansible reports the result's `cmd` key as r['cmd'] = args: the raw
      # command STRING (the pre-chdir form) for a string source, the argv
      # LIST for argv:, null when the args chain above resolved to None -
      # never the joined/quoted text the shell actually runs and not the
      # `cd X && ...` prefixed form either.
      reported_cmd = effective_args

      # Check creates parameter (idempotency). `path_or_glob_exists?`
      # (not the old `remote_file_exists?`, which - literal-only and
      # via a shell `test -f` for a remote connection - neither
      # understood a glob pattern nor matched Ansible's own
      # `glob.glob(path)` check) - see that helper's own comment
      # (appsilon.mount_efs's `creates: ".../amazon-efs-utils*deb"`).
      # This plugin already runs ON the target (uploaded+executed
      # remotely, or run locally for a local connection) like every
      # other non-controller-only plugin, so a plain local Dir.glob
      # call here already checks the right (target) filesystem - no
      # separate remote branch needed. Message wording matches
      # Ansible's own exactly (live-verified against ansible-core
      # 2.19.4), not just the functional result.
      # The skip result also carries the FULL command-module shape (rc: 0,
      # cmd, stdout_lines, empty stderr/stderr_lines, null start/end/delta)
      # - Ansible 2.19.4 populates all of those keys on a creates:/removes:
      # skip (see command.cr's identical fix for the full breakdown). A
      # bare msg/stdout result made any `register:` + changed_when:
      # reading of `.rc` on the skip hard-fail where Ansible
      # evaluates cleanly (konstruktoid.docker_rootless's warm run).
      # Read chdir here (pure parameter read, no side effect - the shell's
      # own `cd` still happens further down) so the creates:/removes:
      # checks below resolve a RELATIVE path against it, matching
      # Ansible's command/shell action plugin. Same kyl191.openvpn-shaped
      # divergence as command.cr's copy of this fix - see that one.
      chdir = chdir_param

      # real command.py os.chdir()s BEFORE its creates:/removes: checks, so a
      # bad chdir fails the task even when creates:/removes: would skip it
      chdir_path = chdir.try { |itm| expand_tilde(itm) }
      chdir_invalid = !chdir_path.nil? && !chdir_failure(chdir_path).nil?

      if !chdir_invalid && (creates = @params["creates"]?)
        if path_or_glob_exists?(resolve_against_chdir(creates, chdir))
          skipped_stdout = "skipped, since #{creates} exists"
          # ansible-core 2.19.11 words the check-mode variant of this
          # msg "Would not run command since ..." (the ordinary run says
          # "Did not run command since ..." - live-verified both).
          skip_msg = @check_mode ? "Would not run command since '#{creates}' exists" : "Did not run command since '#{creates}' exists"
          return PluginResult.new(
            changed: false,
            failed: false,
            msg: skip_msg,
            cmd: reported_cmd,
            rc: 0,
            stdout: skipped_stdout,
            stdout_lines: [skipped_stdout],
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          )
        end
      end

      # Check removes parameter (conditional execution) - same real-
      # Ansible message shape as creates: above, with the same full
      # command-module result keys (see the creates: branch).
      if !chdir_invalid && (removes = @params["removes"]?)
        unless path_or_glob_exists?(resolve_against_chdir(removes, chdir))
          skipped_stdout = "skipped, since #{removes} does not exist"
          skip_msg = @check_mode ? "Would not run command since '#{removes}' does not exist" : "Did not run command since '#{removes}' does not exist"
          return PluginResult.new(
            changed: false,
            failed: false,
            msg: skip_msg,
            cmd: reported_cmd,
            rc: 0,
            stdout: skipped_stdout,
            stdout_lines: [skipped_stdout],
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          )
        end
      end

      # The command text the shell actually interprets (pre-chdir): the
      # argv: form is shlex-quoted element-wise and joined (see above), a
      # string source is passed through verbatim. The result's `cmd` key
      # is NOT this text - that is r['cmd'] = args (reported_cmd above) -
      # but the chdir: failure and the spawn below need the actual shell
      # text here already.
      command_string = effective_args.is_a?(Array(String)) ? effective_args.map { |arg| shell_single_quote(arg) }.join(" ") : effective_args.to_s

      # real command.py os.chdir()s BEFORE its check-mode branch, so a
      # missing chdir: fails the task even under --check. Live-verified
      # against ansible-core 2.21.6 in check mode (issue #1403,
      # jackl0phty.nmap's "Execute configure script", whose chdir is
      # created by an unarchive: task that check mode skips; the same
      # shape resurfaced as issue #1407, mcgrof.selftests): ansible
      # fails with "Unable to change directory before execution." and exit
      # code 2, where this engine fell through to the check-mode skip.
      if chdir_path && chdir_failure(chdir_path)
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unable to change directory before execution.",
          _ansible_error_detail: chdir_error_detail(chdir_path),
          cmd: reported_cmd,
          stdout: "",
          stdout_lines: [] of String,
          stderr: "",
          stderr_lines: [] of String,
          start: nil,
          end: nil,
          delta: nil
        )
      end

      # Shell commands don't support check mode (Ansible behavior).
      # Ansible's own command/shell action plugin still populates the
      # FULL normal result shape (cmd/rc/stdout/stdout_lines/stderr/
      # stderr_lines/start/end/delta, all empty/zero/null) rather than a
      # bare skip marker - `register:`-ing this and referencing e.g.
      # `{{ result.stdout }}` downstream (a real, common check-mode-
      # tolerant pattern) needs `stdout` to genuinely be `""`, not
      # missing entirely, or strict module-arg templating (see
      # VarSubstitutor::UndefinedVariableError) now correctly fails the
      # referencing task exactly like Ansible would if the KEY were
      # actually missing - it just isn't, here. Verified live against
      # ansible-core 2.19.4's own `--check` output for this exact case.
      # The `skipping:` verdict only applies when NO creates:/removes:
      # gate is present - see command.cr's identical fix (live-verified
      # against 2.19.11) for the full gate-vs-skip breakdown. A gated
      # would-run is CHANGED (command.py sets r['changed'] = True before
      # the check-mode branch and only clears it to skipped when NEITHER
      # gate param exists), so handlers notified on the task fire in
      # check mode like real's (issue #1070/#1071). The gated result
      # carries NO skipped key at all (real only sets skipped=True in
      # that neither-param case - this engine used to report a spurious
      # "skipped": false readable off a registered var where real's is
      # undefined; live-verified vs real ansible-playbook --check).
      if @check_mode
        gated = @params.has_key?("creates") || @params.has_key?("removes")
        if gated
          return PluginResult.new(
            changed: true,
            failed: false,
            msg: "Command would have run if not in check mode",
            cmd: reported_cmd,
            rc: 0,
            stdout: "",
            stdout_lines: [] of String,
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          )
        end
        return PluginResult.new(
          changed: false,
          failed: false,
          msg: "Command would have run if not in check mode",
          skipped: true,
          cmd: reported_cmd,
          rc: 0,
          stdout: "",
          stdout_lines: [] of String,
          stderr: "",
          stderr_lines: [] of String,
          start: nil,
          end: nil,
          delta: nil,
          key_order: SUCCESS_KEY_ORDER
        )
      end

      # real's run_command raises the no-run args shape HERE (after the
      # chdir:/creates:/removes:/check-mode gates - command.py only calls
      # it at this point): the args chain resolved to None (an empty
      # `cmd:`/free-form source with no argv:) raises TypeError("Argument
      # 'args' to run_command must be list or string") - fail_json rc 257
      # with cmd kept null on the wire and no stdout/stderr keys at all
      # (2.21 live-verified). The exception placeholder rides for the
      # failed_when suppression flow.
      if effective_args.nil?
        result = PluginResult.new(
          changed: false,
          failed: true,
          msg: "Argument 'args' to run_command must be list or string",
          cmd: nil,
          rc: 257
        )
        result.extra["exception"] = JSON::Any.new("(traceback unavailable)")
        return result
      end

      # Get optional parameters
      explicit_executable = @params["executable"]?
      executable = explicit_executable || "/bin/sh"

      # Build full command. argv: form is quoted element-wise and joined
      # (see the comment above); cmd:/free-form is passed through verbatim
      # - the shell does the splitting. `command_string` itself was built
      # above, before the chdir: failure.
      full_cmd = command_string

      # Add chdir if specified
      if chdir
        full_cmd = "cd #{chdir} && #{full_cmd}"
      end

      # The missing-chdir: failure was already returned above (it has to
      # precede the check-mode branch) instead of surfacing as a shell
      # exit code with changed: true from the `cd X &&` prefix.

      # Ansible hands `executable:` to run_command as the SHELL
      # BINARY itself (subprocess executable=), so a nonexistent one
      # raises OSError before any process starts: fail_json(rc=e.errno,
      # msg="Error executing command.", cmd=self._clean_args(args),
      # exception=ex) - changed stays FALSE and rc is the raw errno (2
      # for ENOENT, 13 for EACCES), not a shell "command not found" exit
      # code with changed: true. This engine's remote_exec would have
      # reported exactly that (changed=true, rc=1) - live-verified
      # divergence via the podman-diff command_edge_cases C5 harness case.
      #
      # A directory-less name is NOT checked against the CWD: Python's
      # _execute_child builds its exec candidate list from
      # os.get_exec_path(env) when os.path.dirname(executable) is empty,
      # so `executable: bash` runs wherever bash lives in the target's
      # PATH (live-verified vs 2.19.11: the same task succeeds there).
      # Checking File.file?("bash") instead rejected every bare shell
      # name with a bogus ENOENT - found via stafwag.libvirt's own
      # `shell: ... args: {executable: bash}` "Get the debian code name"
      # task (round 1500184), which failed under this engine while
      # ansible-playbook ran it clean on the paired host.
      checked_executable = executable
      if !executable.includes?('/') && (resolved = resolve_executable_in_path(executable))
        checked_executable = resolved
      end
      if executable != "/bin/sh"
        unless File.file?(checked_executable)
          return spawn_failure_result(2, executable, command_string)
        end
        unless File::Info.executable?(checked_executable)
          return spawn_failure_result(13, executable, command_string)
        end
      end

      # Give this process (and therefore the shell it is about to
      # spawn, and everything under it) a controlling terminal, the way
      # ansible-core's `ssh -tt` does for the whole remote process
      # tree - see ControllingTty's own comment for why the tty is
      # manufactured here rather than requested from ssh. Only a remote
      # dispatch gets one: real's LOCAL connection never asks for a pty, so
      # its module children carry exactly the terminal ansible-playbook
      # itself inherited (usually none), and a manufactured tty there turns
      # a /dev/tty reader that real sees EOF on - sudo's password prompt -
      # into a permanent hang (issue #1728). No-op when a terminal already
      # exists, and a no-op fallback if it cannot be arranged.
      ControllingTty.ensure if @params["__krikri_remote_tty"]?

      # Execute command
      # Note: the command is ALWAYS handed to the module's `executable:`
      # shell (default /bin/sh) via `<executable> -c <string>` -
      # Ansible's shell module (command.py with _uses_shell) runs
      # run_command with the argspec's executable as the shell BINARY,
      # so the default is /bin/sh (dash on Debian), NOT bash. This
      # engine's remote_exec/LocalExecutor wraps shell-forced strings in
      # `bash -c` for its own env-prefix/glob needs, which silently gave
      # the default-shell case bash semantics: `shell: 'if [[ -n
      # "$BASH_VERSION" ]]...'` succeeded as "bash-here" where real
      # /bin/sh correctly printed "not-bash" (found via the podman-diff
      # shell_edge_cases SH4b case). Explicitly invoking the same
      # `<executable> -c <quoted string>` form for the default as for a
      # custom executable makes the outer wrapper irrelevant - the
      # module's own shell does the interpreting, exactly like real.
      #
      # Remote raw is the exception, and it is what real's raw action does
      # with any command it was not given an `executable:` for: raw.py
      # reads `self._task.args.get('executable', False)` - a FALSE default,
      # so the action base's `if executable is None: executable =
      # play_context.executable` never fires and no `<exe> -c` wrap is
      # applied - and hands the bare string to the CONNECTION. sshd then
      # runs it through the login shell (bash on the round hosts), so
      # `raw: opkg update` fails with bash's "bash: line 1: opkg: command
      # not found" on the pty, not dash's "/bin/sh: 1: opkg: not found"
      # (adarnimrod.openwrt-bootstrap's cold+warm divergence, issue #960;
      # the wording only differs remotely because sshd's login shell
      # replaces the /bin/sh the local connection's shell=True uses).
      # LOCAL raw stays wrapped, which is the same /bin/sh real ends up
      # with there, and so does a raw that DOES name `executable:` - real
      # then wraps `<exe> -c '<cmd>'` itself, which krikri sends through
      # the login shell exactly as real does. __raw_pty_merge is set only
      # for remote raw (local raw keeps its two captured streams).
      #
      # The login shell is spelled bare - `bash -c '<cmd>'` - because the
      # diagnostics real surfaces from sshd's session are labelled with the
      # shell's BASENAME ("bash: line 1: ..."). Letting this process's own
      # /bin/bash interpret the string instead labels the identical
      # failure "/bin/bash: line 1: ...", which real never prints.
      remote_raw_login_shell = !@params["_ansible_raw_dispatch"]?.nil? &&
                               explicit_executable.nil? &&
                               !@params["__raw_pty_merge"]?.nil?
      remote_command = if remote_raw_login_shell
                         "bash -c #{shell_single_quote(full_cmd)}"
                       else
                         "#{executable} -c #{shell_single_quote(full_cmd)}"
                       end

      # stdin: (+ stdin_add_newline:) - Ansible hands `data` directly
      # to the spawned command's stdin, appending a newline unless
      # stdin_add_newline is explicitly false (basic.py run_command:
      # `if not binary_data: data += '\n'`, with binary_data wired to
      # `not stdin_add_newline`) - live-verified against 2.19.4 on shell:
      # `wc -l` fed "line1\nline2" counts 2 lines by default, 1 with
      # stdin_add_newline: false. This plugin executes through
      # remote_exec (a shell string over SSH/local), so the same bytes
      # reach the command's stdin by piping a printf; the observable
      # behavior is identical. The `{ ...; }` group keeps operators
      # inside full_cmd (its own pipes, the `cd X && ...` prefix) on the
      # RIGHT side of the pipe, and propagates the command's own exit
      # code unchanged. single-quoted printf data is literal to the
      # shell (newlines, quotes and all) via #shell_single_quote.
      #
      # The feeder's stderr is suppressed: a command that exits without
      # reading stdin can otherwise append bash's "printf: write error:
      # Broken pipe" to the captured stderr. Real Ansible writes stdin
      # through a pipe whose EPIPE the module runner ignores, so the
      # silenced printf matches the real module instead of masking
      # output (the command's own stderr is a different pipeline
      # element and unaffected).
      if stdin_data = @params["stdin"]?
        stdin_add_newline = true?(@params["stdin_add_newline"]?, default: true)
        stdin_payload = stdin_add_newline ? "#{stdin_data}\n" : stdin_data
        remote_command = "printf %s #{shell_single_quote(stdin_payload)} 2>/dev/null | { #{remote_command}; }"
      end

      # __raw_pty_merge: raw: aliases to this plugin and, over a remote
      # connection, real ansible runs it through a pty, so the command's
      # stdout and stderr arrive on ONE stream in execution order (issue
      # #490). The executor's shaping cannot recover that order from two
      # separately captured pipes, so the merge happens here instead -
      # the same `{ ...; } 2>&1` group the remote script run uses. The
      # executor sets the marker only for remote raw; local raw keeps the
      # two captured streams (no pty exists there).
      pty_merge = !@params["__raw_pty_merge"]?.nil?
      remote_command = PluginHelpers::ScriptPtyCapture.pty_merged_command(
        remote_command, pty_merge
      )

      # Under that merge the capture should also be a REAL pty, the way
      # real's `ssh -tt` session is: a pty changes how isatty-sensitive
      # programs behave, not just how their two streams interleave - apt
      # switches to its colored progress meter and drops the "does not
      # have a stable CLI interface" warning only when stdout is a tty
      # (issue #775), and no post-hoc shaping can reproduce either side
      # of that from a pipe capture. The runner allocates the pty on the
      # target (this process runs there), returns the merged master-side
      # capture with an empty stderr, and marks the result so the
      # executor's raw_remote_pty_shape keeps the already-ONLCR'd stdout
      # instead of re-applying the emulation; it returns nil - before
      # anything is spawned - on a pty-less target, where the 2>&1
      # emulation below stays the capture.
      #
      # The pty child also needs the session's TERM: real's raw command
      # always runs with the ssh session's TERM (the client's effective
      # TERM, which sshd installs for the pty session), and
      # terminfo-driven programs read it - dnf emits its \e[1m\e[32m
      # package highlights and abbreviates its table headers only when
      # terminfo resolves, so without TERM the same run renders plain and
      # wide-columned (issue #820). The executor forwards the controller's
      # TERM under __raw_pty_term; it wins over any task `environment:`
      # TERM because real never applies the environment: keyword to a raw
      # command at all - the command sees the ssh session's env, not a
      # module's. Without the marker (no controller TERM) the task's own
      # environment stands, as before.
      pty_result = nil
      if pty_merge
        pty_env = task_environment || Hash(String, String).new
        if (pty_term = @params["__raw_pty_term"]?) && !pty_term.empty?
          pty_env = pty_env.dup
          pty_env["TERM"] = pty_term
        end
        pty_result = PluginHelpers::PtyCommandRunner.exec(
          remote_command, env: pty_env
        )
      end

      # force_shell: the shell module's string is ALWAYS interpreted by
      # the shell on the target, even when it has no metacharacters -
      # without this, a builtin-only command like `command -v foo`
      # would be argv-split and direct-exec'd (and fail: there is no
      # `command` binary), where Ansible's shell module always
      # runs it through /bin/sh.
      result = pty_result || remote_exec(remote_command, force_shell: true)
      ended_at = Time.local
      real_pty = !pty_result.nil?

      # Shell commands always report changed (Ansible behavior)
      # unless they were skipped by creates/removes
      #
      # strip_empty_ends (bool, default true): when true, Ansible
      # rstrips ALL trailing \r/\n characters from stdout/stderr (its
      # command.py: `if strip: r['stdout'] = to_text(r['stdout'])
      # .rstrip("\r\n")`); when false, the raw bytes are returned
      # untouched (live-verified: printf 'out\n\n\n' keeps all 6 bytes
      # with strip_empty_ends: false, collapses to "out" with the
      # default). The result carries the FULL real shell-module shape:
      # cmd is the raw command string, stdout_lines/stderr_lines are
      # derived here (module-side, where Ansible's command.py sets
      # them) from the same splitlines() semantics the executor used to
      # derive them centrally from (Python's str.splitlines()), and msg
      # is left empty on success - Ansible's shell module NEVER sets
      # msg on success (PluginResult omits an empty msg from the wire
      # JSON), and the previous "Command executed successfully" text
      # showed up as a nonstandard key in ad-hoc (`ansible -m shell`)
      # result output. Crystal's String#rstrip(set) strips trailing
      # chars from the set, exactly like Python's str.rstrip("\r\n").
      # The merged pty capture must NOT be stripped: real's raw ACTION
      # returns the pty capture untouched (no command-module strip; the
      # script action behaves the same), so
      # ansible's remote raw stdout keeps the trailing "\r\n" the pty's
      # ONLCR attached - stripping it there was the remaining #490
      # divergence (krikri "out2" vs ansible "out2\r\n").
      strip_empty_ends = PluginHelpers::ScriptPtyCapture.strip_trailing_newlines?(
        true?(@params["strip_empty_ends"]?, default: true), pty_merge
      )
      final_stdout = strip_empty_ends ? result[:stdout].rstrip("\r\n") : result[:stdout]
      final_stderr = strip_empty_ends ? result[:stderr].rstrip("\r\n") : result[:stderr]

      raw_result = PluginResult.new(
        changed: true,
        failed: result[:exit_code] != 0,
        # 2.21 reworded the command/shell non-zero-rc msg (command.py:
        # "The command exited with a non-zero return code.", live-verified
        # vs 2.21.6) - but raw dispatches through this plugin with
        # strip_empty_ends forced off, and raw.py kept the 2.19 wording,
        # so the invoked name decides which text ships.
        msg: result[:exit_code] == 0 ? "" : non_zero_rc_msg,
        include_empty_msg: true,
        cmd: reported_cmd,
        stdout: final_stdout,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(final_stdout),
        stderr: final_stderr,
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(final_stderr),
        rc: result[:exit_code],
        start: started_at.to_s("%F %H:%M:%S.%6N"),
        end: ended_at.to_s("%F %H:%M:%S.%6N"),
        delta: python_delta(ended_at - started_at),
        failed_flag: false,
        # Success paths only - a non-zero rc is a failure result and takes
        # FAILED_KEY_ORDER (Ansible's separate failure shape).
        key_order: result[:exit_code] == 0 ? SUCCESS_KEY_ORDER : FAILED_KEY_ORDER
      )
      # Internal marker for the executor's raw_remote_pty_shape: a real-pty
      # capture's stdout is already the merged, ONLCR'd stream, so the
      # shaping must keep it verbatim (and strip this key back off) rather
      # than re-applying the pipe-capture emulation.
      raw_result.extra["_krikri_real_pty"] = JSON::Any.new(true) if real_pty
      raw_result
    end

    # Parses `argv:`'s JSON-array text into its literal argument list -
    # command.cr's own copy, shared rationale: no shell splitting/quoting
    # at all at parse time (the elements are only shell-quoted when the
    # full command string is assembled, mirroring Ansible's
    # shlex_quote + " ".join). A whole-value `{{ list_var }}` container
    # arg arrives as the double-quoted JSON the wire serialized it to
    # (see substitute_task_params's whole-single-span comment); ONLY that
    # valid JSON is parsed - never a Python-repr repair pass, since a
    # value that merely LOOKS like a container is a plain STRING in
    # ansible-core (live-verified vs ansible-playbook 2.19.11, see
    # apt.cr's parse_package_names).
    private def parse_argv_list(raw : String) : Array(String)
      Array(String).from_json(raw.strip)
    end

    # A spawn that never started fails with run_command's own OSError
    # branch: the fixed message "Error executing command.", the errno as
    # rc, empty stdout/stderr, and `cmd` set to its `_clean_args` - the
    # shlex-quoted join of the argv it tried to spawn, which for shell is
    # [executable, "-c", <command string>]. The OSError text itself
    # reaches only the [ERROR] block, through the `exception` key real
    # fail_json(exception=...) attaches (live-verified against 2.19.11:
    # `shell: {cmd: echo hi, executable: /nope}` fails with msg "Error
    # executing command.", rc 2 and cmd "/nope -c 'echo hi'").
    private def spawn_failure_result(errno : Int32, executable : String, command_string : String) : PluginResult
      PluginHelpers::RunCommandFailure.exec_failure(
        executable, errno, [executable, "-c", command_string].map { |arg| shlex_quote(arg) }.join(' '))
    end

    # 2.21 reworded the non-zero-rc msg in command.py/shell.py ("The
    # command exited with a non-zero return code.", live-verified vs
    # 2.21.6) - but raw.py kept the 2.19 wording, and raw dispatches
    # through this plugin (with strip_empty_ends forced off), so the
    # invoked module name decides which text ships.
    private def non_zero_rc_msg : String
      invoked = @params["_module_name"]? || "ansible.builtin.shell"
      if true?(@params["_ansible_raw_dispatch"]?) || invoked.split(".").last == "raw"
        "non-zero return code"
      else
        "The command exited with a non-zero return code."
      end
    end

    # First executable file named *name* under the PATH Python's own
    # _execute_child would search for a directory-less executable: the
    # task's `environment: PATH` when it sets one (the task env reaches
    # the spawned command as the child environment, so the module-side
    # lookup sees it), otherwise this process's own PATH. nil when nothing
    # matches - the caller then keeps the bare name and fails with the
    # same ENOENT shape real Python raises for an unresolvable name.
    private def resolve_executable_in_path(name : String) : String?
      PluginHelpers::RunCommandFailure.search_path(name, (task_environment.try(&.["PATH"]?)) || ENV["PATH"]?)
    end

    # Python shlex.quote: bare only when every char is in
    # [\w@%+=:,./-], else single-quoted with the '\'' escape - the shape
    # run_command's `_clean_args` joins into its failure `cmd`.
    private def shlex_quote(value : String) : String
      return "''" if value.empty?
      return value if value.matches?(/\A[\w@%+=:,.\-\/]+\z/)

      shell_single_quote(value)
    end

    # Helper to convert string/bool to boolean
  end
end

# Entry point
input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::ShellPlugin.new(config)
plugin.run
