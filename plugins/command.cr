#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/run_command_failure"
require "../src/krikri/plugin_helpers/strict_utf8_response"

module Krikri
  # Command plugin - executes commands
  # Compatible with Ansible's ansible.builtin.command module
  #
  # Parameters:
  #   cmd: Command to execute (or use _raw_params for free-form)
  #   chdir: Change directory before executing
  #   creates: Skip if this file exists (idempotency)
  #   removes: Skip if this file doesn't exist (idempotency)
  #   stdin: Data to send to stdin
  #   stdin_add_newline: Append a newline to stdin: (default true)
  #   strip_empty_ends: Rstrip trailing newlines from stdout:/stderr:
  #     (default true)
  #   executable: Accepted but IGNORED with a warning (Ansible 2.4+
  #     behavior - see #executable_warning below)
  #   check_mode: Dry-run mode (command plugin always skips in check mode)
  #
  # Examples:
  #   command: echo "Hello World"
  #
  #   command: /usr/bin/make
  #   args:
  #     chdir: /opt/myapp
  #     creates: /opt/myapp/built.flag
  #
  # stdout:/stderr: are rstripped of a trailing \r\n before being returned
  # (matching Ansible's own AnsibleModule.run_command(), which does
  # the same) - found the hard way, not assumed: a real playbook
  # comparing `result.stdout == "someuser"` after `command: whoami`
  # failed here despite the values looking identical when printed,
  # because the captured stdout still had its trailing newline;
  # ansible-playbook strips it, so real playbooks are routinely written
  # assuming stdout has no trailing newline.
  class CommandPlugin < BasePlugin
    # ansible-core 2.19.11's registered command/shell result key
    # order - live-verified via `{{ r | to_json }}` on a registered
    # command: task (the -v dump sorts alphabetically, so the order is
    # only observable programmatically). The module builds its result
    # dict as changed/stdout/stderr/rc/cmd/start/end/delta/msg
    # (command.py initializes r['msg'] = ''), then derives
    # stdout_lines/stderr_lines, and _return_formatted appends failed:
    # false last; the check-mode variant inserts `skipped` between msg
    # and stdout_lines (live-verified both shapes). The same order held
    # on the creates:/removes: skip paths (start/end/delta null) and on
    # the shell variant (cmd a string there). krikri's success result
    # passes failed_flag: false, so its `failed` lands at the listed
    # tail position; Ansible's `ansible_facts`/`warnings` keys have no
    # krikri equivalent (warnings, when the executable: warning fires,
    # is listed last to match Ansible's position after failed).
    private SUCCESS_KEY_ORDER = %w[changed stdout stderr rc cmd start end delta msg skipped stdout_lines stderr_lines failed warnings]

    # A FAILED command/shell result (rc != 0) is NOT the success shape with
    # `failed` moved: Ansible's registered failure (live-verified against
    # ansible-core 2.19.11 via `{{ r | to_json }}` for both command and
    # shell) runs changed, stdout, stderr, rc, cmd, start, end, delta -
    # the module's own result dict in its construction order - then
    # fail_json's failed/msg (the module calls fail_json(msg=...) with no
    # extra kwargs, so both land after the dict), then the action plugin's
    # derived stdout_lines/stderr_lines, then the controller-appended
    # exception. The success order (above) interleaves msg before
    # stdout_lines and puts failed at the tail, so the two shapes need
    # separate lists.
    private FAILED_KEY_ORDER = %w[changed stdout stderr rc cmd start end delta failed msg stdout_lines stderr_lines exception]

    # ansible.builtin.command's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.command). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[expand_argument_vars stdin_add_newline strip_empty_ends]
    end

    property? check_mode : Bool

    def initialize(config : JSON::Any)
      super(config)
      @check_mode = true?(@params["_ansible_check_mode"]?)
    end

    # Resolves a creates:/removes: path for the existence check above:
    # a RELATIVE path is joined onto chdir: (Ansible's own
    # behavior), an already-absolute path is used as-is (chdir: never
    # changes an absolute path's meaning), and a leading ~ was already
    # expanded by #expand_tilde to an absolute home path. No Dir.cd
    # here and no cwd side effects - when the file exists the task
    # skips cleanly without ever needing to change directory at all.
    private def resolve_against_chdir(path : String, chdir : String?) : String
      expanded = expand_tilde(path)
      return expanded if chdir.nil? || expanded.starts_with?('/')
      File.join(chdir, expanded)
    end

    # Ansible 2.19.4's command module still ACCEPTS `executable:` but
    # ignores it entirely - main() drops it with `module.warn(...)` when
    # _uses_shell is false, and the task succeeds normally. Live-verified:
    # `command: {cmd: "echo hi", executable: /bin/bash}` runs `echo` via
    # execvp (no shell) and the result carries:
    #   "warnings": ["As of Ansible 2.4, the parameter 'executable' is no
    #   longer supported with the 'command' module. Not using '/bin/bash'."]
    # This engine previously never read the param at all (silent tolerance,
    # no warning). module.warn accumulates into whatever exit_json/fail_json
    # comes next, so the warning is attached to EVERY result after arg
    # validation - skip (creates:/removes:), check mode, chdir failure,
    # spawn failure, and normal execution alike.
    private def executable_warning : Array(String)?
      exe = @params["executable"]?
      return nil unless exe
      ["As of Ansible 2.4, the parameter 'executable' is no longer supported with the 'command' module. Not using '#{exe}'."]
    end

    # Attaches #executable_warning to a result using the same
    # extra["warnings"] convention apache2_module.cr already uses
    # (matches Ansible's top-level result["warnings"] list).
    private def with_executable_warning(result : PluginResult) : PluginResult
      if warnings = executable_warning
        result.extra["warnings"] = JSON.parse(warnings.to_json)
      end
      result
    end

    def execute : PluginResult
      # ansible-core 2.19 removed the long-deprecated `warn:` param
      # from command/shell and now rejects it at module-arg validation
      # with exactly this message. Found live-benchmarking
      # cloudalchemy.node_exporter / cloudalchemy.bind_exporter (round
      # 195 re-runs): both roles' "Gather currently installed version"
      # command tasks carry `warn:`, which only runs on the WARM pass
      # (the version probe is skipped cold because the binary doesn't
      # exist yet), so cold ran clean on both engines and warm diverged -
      # Ansible rc=2 "Unsupported parameters ... warn", crystal
      # tolerated it and rc=0'd. This engine now rejects it the same way
      # (same message, shell.cr shares this via its own copy below).
      if @params.has_key?("warn")
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unsupported parameters for (ansible.legacy.command) module: warn. Supported parameters include: _raw_params, _uses_shell, argv, chdir, cmd, creates, executable, expand_argument_vars, removes, stdin, stdin_add_newline, strip_empty_ends."
        )
      end

      # Get command (supports 'cmd', free-form, or 'argv')
      cmd = @params["cmd"]? || @params["_raw_params"]?
      argv = @params["argv"]?

      unless cmd || argv
        return PluginResult.new(
          changed: false,
          failed: true,
          msg: "Missing required parameter: cmd"
        )
      end

      # Bool-typed params: AnsibleModule type-converts them at module
      # setup, after the required-args gate above - now via the shared
      # BasePlugin#validate_bool_params! (see its block comment).
      validate_bool_params!

      # `argv:` gives the exact argument list literally - no shell
      # quoting/splitting at all, ansible-core's own command.py runs
      # it via `run_command(argv, ...)` (a list) rather than shlex-
      # splitting a string. Kept as its own cmd_parts source rather than
      # joining into a `cmd` string and reusing #parse_command below,
      # which would re-introduce exactly the quoting argv exists to
      # avoid (kyl191.openvpn's own `-subj /CN={{ openvpn_ca_cn[:64]
      # }}/` argv element, containing spaces from a CN value, must reach
      # openssl as ONE argument).
      argv_parts = argv.try { |raw| parse_argv_list(raw) }

      # real command.py's args resolution, verbatim (post-validation):
      #   args = module.params['_raw_params'] or module.params['cmd']
      #   if not shell and args: args = shlex.split(args)
      #   args = args or argv
      #   r['cmd'] = args
      # Every falsy step matters: an explicit-null (the wire demotes YAML
      # `cmd:` to "") or EMPTY source falls through to the next, a
      # whitespace-only string shlex-splits to the EMPTY list which is
      # falsy again - so `cmd: '   '` ends as args None (run_command's
      # "Argument 'args' to run_command must be list or string" TypeError
      # with cmd kept null on the wire) while `argv: []` ends as the empty
      # LIST (Popen's IndexError, reported as the "list index out of
      # range" generic failure with cmd "") - live-verified vs 2.21.6.
      # Both shapes are emitted at the run_command call site below (after
      # chdir:/creates:/removes:/check mode, exactly where real's
      # run_command raises them), not here.
      raw_source = @params["_raw_params"]?
      source = (raw_source && !raw_source.empty?) ? raw_source : @params["cmd"]?
      args_list = if source && !source.empty?
                    parts = parse_command(source)
                    parts.empty? ? nil : parts
                  end
      effective_args = args_list || argv_parts
      # Ansible returns the (shlex-split, unexpanded) args as `cmd` on every
      # path - the argv LIST for argv:, the split list for a string source,
      # null when the args chain above resolved to None.
      cmd_list = effective_args

      # Check creates parameter (idempotency). Ansible reports this
      # as an ORDINARY "ok" result (changed: false), never a task-level
      # "skipping:" - `skipped:` here used to be a genuine divergence in
      # its own right (this codebase's recap counted it under
      # `skipped=`, Ansible's own recap counts it under `ok=`),
      # confirmed live against ansible-core 2.19.4: `ok: [localhost] =>
      # {"changed": false, ..., "msg": "Did not run command since '...'
      # exists"}`, recap `ok=1 skipped=0`.
      # The result also carries the FULL command-module shape (rc: 0, cmd,
      # stdout_lines, empty stderr/stderr_lines, null start/end/delta) -
      # verified live against 2.19.4 (`{"changed": false, "rc": 0, ...
      # "stdout": "skipped, since ... exists", "stdout_lines": [...]}`).
      # konstruktoid.docker_rootless's own "Enable lingering for the Docker
      # user" task registers this very skip and reads `user_linger.rc` in
      # its changed_when: (rc==0 AND stdout not containing 'skipped' ->
      # changed: false) - with `rc` missing the attribute access hard-
      # failed the warm run ("object of type 'dict' has no attribute
      # 'rc'") where Ansible evaluates cleanly.
      # Read chdir here (a pure parameter read, no side effect - the
      # actual Dir.cd still only happens further down, right before
      # executing the command) so the creates:/removes: checks below can
      # resolve a RELATIVE path against it. Ansible's own
      # command/shell action plugin resolves a relative creates:/removes:
      # against chdir: when both are given (chdir changes what
      # "relative" means for the whole task, not just the command's own
      # execution). Found via kyl191.openvpn's warm run: its "Generate CA
      # key" task (argv: openssl req ..., chdir: "{{ openvpn_key_dir }}",
      # creates: ca-key.pem) re-ran on every single warm pass because
      # the check below tested "ca-key.pem" against the plugin process's
      # own inherited cwd (the SSH session's home) instead of
      # openvpn_key_dir, never finding the file and always concluding
      # "must run" - where ansible-playbook reported changed=0.
      chdir = chdir_param.try { |itm| expand_tilde(itm) }

      # real command.py os.chdir()s BEFORE its creates:/removes: checks, so a
      # bad chdir fails the task even when creates:/removes: would skip it
      chdir_invalid = !chdir.nil? && !File.directory?(chdir)

      if !chdir_invalid && (creates = @params["creates"]?)
        if path_or_glob_exists?(resolve_against_chdir(creates, chdir))
          skipped_stdout = "skipped, since #{creates} exists"
          # ansible-core 2.19.11 words the check-mode variant of this
          # msg "Would not run command since ..." (the ordinary run says
          # "Did not run command since ..." - live-verified both).
          skip_msg = @check_mode ? "Would not run command since '#{creates}' exists" : "Did not run command since '#{creates}' exists"
          return with_executable_warning(PluginResult.new(
            changed: false,
            failed: false,
            msg: skip_msg,
            cmd: cmd_list,
            rc: 0,
            stdout: skipped_stdout,
            stdout_lines: [skipped_stdout],
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          ))
        end
      end

      # Check removes parameter (conditional execution) - same real-
      # Ansible "ok", not "skipping:", shape as creates: above, with the
      # same full command-module result keys (see the creates: branch).
      if !chdir_invalid && (removes = @params["removes"]?)
        unless path_or_glob_exists?(resolve_against_chdir(removes, chdir))
          skipped_stdout = "skipped, since #{removes} does not exist"
          skip_msg = @check_mode ? "Would not run command since '#{removes}' does not exist" : "Did not run command since '#{removes}' does not exist"
          return with_executable_warning(PluginResult.new(
            changed: false,
            failed: false,
            msg: skip_msg,
            cmd: cmd_list,
            rc: 0,
            stdout: skipped_stdout,
            stdout_lines: [skipped_stdout],
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          ))
        end
      end

      # real command.py os.chdir()s BEFORE its check-mode branch, so a
      # missing chdir: fails the task even under --check. Live-verified
      # against ansible-core 2.21.6 in check mode (issue #1403,
      # jackl0phty.nmap's "Execute configure script", whose chdir is
      # created by an unarchive: task that check mode skips; the same
      # shape resurfaced as issue #1407, mcgrof.selftests): ansible
      # fails with "Unable to change directory before execution." and exit
      # code 2, where this engine fell through to the check-mode skip.
      if chdir && !File.directory?(chdir)
        # The result keeps the FULL real command-module shape
        # (cmd/stdout/stdout_lines/stderr/stderr_lines/start/end/delta)
        # but carries NO rc key - Ansible's chdir failure happens inside
        # run_command, whose fail_json seeds rc=None, yet the controller's
        # result normalization (UnifiedTaskResult.as_result_dict) drops
        # every declared field whose value is null. So the rendered and
        # registered result has no rc at all, while start/end/delta
        # (arbitrary extra keys, not declared fields) stay null.
        # Emitting rc:null here diverged on ansible-core 2.21.6 (podman-diff,
        # krikri 0.9.2474); the pre-2.21 shape genuinely had rc:null, but the
        # reference engine krikri targets now omits it.
        # The key ORDER matters too: real's registered result keeps the
        # module dict's own order (stdout, stderr, cmd, then
        # start/end/delta) and the controller appends the *_lines splits
        # LAST - `{{ r | to_json }}` showed cmd ahead of stdout here until
        # these kwargs followed that order (issue #2615).
        return with_executable_warning(PluginResult.new(
          changed: false,
          failed: true,
          msg: "Unable to change directory before execution.",
          _ansible_error_detail: chdir_error_detail(chdir),
          stdout: "",
          stderr: "",
          cmd: cmd_list,
          start: nil,
          end: nil,
          delta: nil,
          stdout_lines: [] of String,
          stderr_lines: [] of String
        ))
      end

      # Command module doesn't support check mode (Ansible behavior).
      # Ansible's own command/shell action plugin still populates the FULL
      # normal result shape (cmd/rc/stdout/stdout_lines/stderr/
      # stderr_lines/start/end/delta, all empty/zero/null) rather than a
      # bare skip marker - see shell.cr's identical fix for why this
      # matters now that module-arg templating is strict (verified live
      # against ansible-core 2.19.4's own `--check` output).
      #
      # The `skipping:` verdict only applies when NO creates:/removes:
      # gate is present. With a gate (live-verified against 2.19.11 and
      # against a real `ansible-playbook --check` on this host), the
      # module runs its own gate logic even in check mode: when the gate
      # would have let the command through, real command.py sets
      # r['changed'] = True BEFORE its check-mode branch and only reverts
      # it (adding skipped: true) when NEITHER gate param exists - so the
      # gated would-run case reports changed: true ("Command would have
      # run if not in check mode", recap changed=1), not an "ok" - the
      # module never ran anything in check mode, but ansible still counts
      # the would-be run as changed, and handlers notified on the task
      # fire (issue #1070/#1071: this engine used to say "ok" where
      # ansible said "changed" and ran the handler). The gated result
      # carries NO skipped key at all (real only sets skipped=True in the
      # neither-param case - a spurious "skipped": false was readable off
      # a registered var where real's is undefined); only the "Would not
      # run command since ..." shapes (the check-mode wording - the
      # ordinary run says "Did not run command since ...") stay
      # changed: false. Reporting the would-run case as "skipping:"
      # shifted both engines' recap counters (real ok=4/skipped=3, this
      # engine ok=3/skipped=4 on the same playbook).
      if @check_mode
        gated = @params.has_key?("creates") || @params.has_key?("removes")
        if gated
          return with_executable_warning(PluginResult.new(
            changed: true,
            failed: false,
            msg: "Command would have run if not in check mode",
            cmd: cmd_list,
            rc: 0,
            stdout: "",
            stdout_lines: [] of String,
            stderr: "",
            stderr_lines: [] of String,
            start: nil,
            end: nil,
            delta: nil,
            key_order: SUCCESS_KEY_ORDER
          ))
        end
        return with_executable_warning(PluginResult.new(
          changed: false,
          failed: false,
          msg: "Command would have run if not in check mode",
          skipped: true,
          cmd: cmd_list,
          rc: 0,
          stdout: "",
          stdout_lines: [] of String,
          stderr: "",
          stderr_lines: [] of String,
          start: nil,
          end: nil,
          delta: nil,
          key_order: SUCCESS_KEY_ORDER
        ))
      end

      # Get optional parameters
      stdin_data = @params["stdin"]?

      # The missing-chdir: failure was already returned above (it has to
      # precede the check-mode branch), so only the execution itself is
      # left here. Do NOT mutate this process's own cwd at all - the child
      # below gets its cwd via Process.new's chdir: instead. The old
      # approach
      # (process-global Dir.cd) relied on this plugin process being
      # one-shot-per-task, which is true for the normal exec path but
      # FALSE under --persistent-daemon mode: there ONE long-lived
      # process dispatches every task on the connection in a loop, so a
      # Dir.cd here leaked into every later task on that connection
      # (round 813358, markosamuli.nvm - a later task deleted the chdir
      # directory and a still-later plain command: inherited the stale
      # deleted cwd and failed with a getcwd/shell-init error, something
      # Ansible can never hit since it execs a fresh process per
      # task). An earlier variant that tried to RESTORE the original cwd
      # after the run was worse still: on a remote SSH+`become_user:`
      # invocation the process starts with cwd inherited from the SSH
      # login user's home (root's, `/root`, mode 700), and restoring to
      # that path as an unprivileged become_user with no permission on
      # `/root` at all raised an uncaught `Dir.cd` exception AFTER the
      # real command had already run successfully, crashing an
      # otherwise-successful task. ssh_hardening/nextcloud-shaped
      # `command: ... chdir: X become_user: www-data` tasks hit that
      # every time (robertdebock.nextcloud's own `Configure nextcloud`
      # task, `chdir: /var/www/html/nextcloud`, `become_user: www-data`).

      # Execute command using Crystal's Process
      stdout = IO::Memory.new
      stderr = IO::Memory.new

      # The resolved command as real's `args = args or argv` chain left it
      # (see the chain above): a non-empty argv list, or nothing at all.
      # Declared here (not inside the begin below) so the normal-result
      # PluginResult after the begin/rescue can carry it as the result's
      # `cmd` key - Ansible's command module returns the argv LIST
      # itself (live-verified against 2.19.4: `cmd: ["echo", "hi"]`).
      cmd_parts = effective_args || [] of String
      # Ansible reports the argv as given (live-verified vs 2.19.11:
      # `command: test -e ~/x` -> "cmd": ["test","-e","~/x"]) even though
      # run_command expands `~`/`$VAR` on the copy it executes.
      reported_cmd = cmd_parts

      # command.py records datetime.datetime.now() - the target's local
      # wall clock, not UTC (live-verified against 2.21.6 under TZ=America/New_York).
      started_at = Time.local
      begin
        # Ansible's AnsibleModule.run_command (expand_user_and_vars,
        # driven by the command module's expand_argument_vars, default true)
        # expands BOTH `~` (including the `~user` form, via the passwd
        # database - not a shell, so this happens even though command: runs
        # nothing through one) and `$VAR`/`${VAR}` on EVERY argv token, not
        # just the executable. `command: tar -xzf /tmp/x.tar.gz -C ~root/bin
        # starship` (viasite-ansible.zsh's "Extract starship to ~root/bin"
        # task, round 200970) left `~root/bin` literal as tar's -C argument
        # and failed with "tar: ~root/bin: Cannot open" where Ansible
        # ran it at /root/bin. Order matches Python's own
        # os.path.expanduser(os.path.expandvars(x)): variables first, then
        # tilde, so `~$USER` resolves.
        if true?(@params["expand_argument_vars"]?, default: true)
          cmd_parts = cmd_parts.map { |part| expand_user_and_vars(part) }
        end
        # real's run_command raises the two no-run shapes HERE - after the
        # chdir:/creates:/removes:/check-mode gates above, since command.py
        # only calls it at this point - and the shapes differ: an args
        # chain that resolved to None (an empty or whitespace-only
        # `cmd:`/free-form source with no argv:) raises TypeError("Argument
        # 'args' to run_command must be list or string") - fail_json rc 257
        # with cmd kept null on the wire and no stdout/stderr keys at all
        # (2.21 live-verified; the 2.19-era shape ran the empty command
        # through the shell instead) - while the empty LIST of `argv: []`
        # reaches Popen([]), whose IndexError takes run_command's generic
        # exception branch ("list index out of range"). The exception
        # placeholder rides for the failed_when suppression flow.
        if effective_args.nil?
          result = PluginResult.new(
            changed: false,
            failed: true,
            msg: "Argument 'args' to run_command must be list or string",
            cmd: nil,
            rc: 257
          )
          result.extra["exception"] = JSON::Any.new("(traceback unavailable)")
          return with_executable_warning(result)
        end
        if cmd_parts.empty?
          return with_executable_warning(
            PluginHelpers::RunCommandFailure.generic_failure("list index out of range", ""))
        end
        command_name = cmd_parts.first
        # Ansible's AnsibleModule.run_command (expand_user=True, the
        # default) os.path.expanduser's the executable, so
        # `command: '~/.rvm/bin/rvm autolibs 4'` runs the binary at the
        # invoking user's home (rvm.ruby's own "Configure rvm" task:
        # `command: '{{ rvm1_rvm }} autolibs ...'` with
        # `rvm1_rvm: ~/.rvm/bin/rvm` - Ansible changed, this engine
        # failed with "Error executing process: '~/.rvm/bin/rvm': No such
        # file or directory"). expand_tilde is the same HOME-first
        # expansion Python's own expanduser does.
        command_name = expand_tilde(command_name)
        args = cmd_parts[1..]

        # An EMPTY executable (`argv: ['']`, `cmd: "''"`) is a bare name
        # whose execvpe PATH search stats every `dir/` candidate - each one
        # is a directory, so every execve fails EACCES and glibc's
        # seen_eacces fallback reports Permission denied (live-verified vs
        # 2.21.6: `argv: ['']` fails "[Errno 13] Permission denied: b''"
        # with `"cmd": "''"`). Crystal's posix_spawn reports that spawn as
        # ENOENT instead, so the verdict is made here - the same pre-check
        # class as the ENOEXEC probe below. A PATH of only empty components
        # (one empty candidate, execve("") -> ENOENT, no seen_eacces) is
        # the one spelling real reports as "No such file or directory".
        if command_name.empty?
          path_lookup = ((task_path_env = task_environment) && task_path_env["PATH"]?) || ENV["PATH"]?
          errno = path_lookup.try(&.split(':').any? { |component| !component.empty? }) ? 13 : 2
          return with_executable_warning(
            PluginHelpers::RunCommandFailure.exec_failure("", errno,
              PluginHelpers::RunCommandFailure.clean_args(cmd_parts)))
        end

        # Process.new's `env:` sets the CHILD's environment, but the
        # executable lookup itself (execvp) searches the PARENT's PATH -
        # so `environment: PATH: <venv>/bin` + `command: ara-manage`
        # failed with "No such file or directory" even though the binary
        # exists in the overridden PATH (Ansible runs commands via
        # /bin/sh -c with the env exported FIRST, so its lookup uses the
        # new PATH - buluma.ara_api's migration task, round 190).
        # Resolve the executable against the task's own PATH override
        # before spawning; fall back to the bare name (parent PATH
        # lookup, unchanged behavior without an override).
        if (task_env = task_environment) && (override_path = task_env["PATH"]?)
          resolved = PluginHelpers::RunCommandFailure.search_path(command_name, override_path)
          command_name = resolved if resolved
        end

        # Ansible's command module hands the argv to Popen, which execve()s
        # it directly (shell=False), so a file the kernel will not run fails
        # the module with that OSError's errno: rc 8, "Exec format error"
        # (l3d.restic's "(INSTALL) Test the binary" on a zero-byte
        # restic-0.15.1 left behind by a failed `bzip2 -dc > ...`, round
        # 1796026179). The Process.new below cannot report it - it uses
        # execvpe, whose glibc compatibility fallback runs such a file
        # through /bin/sh instead, so an empty one exits 0 and the task was
        # reported ok where Ansible failed.
        if format_failure = exec_format_failure(command_name, cmd_parts, chdir)
          return with_executable_warning(format_failure)
        end

        # Give this process (and therefore the command spawned below,
        # and everything under it) a controlling terminal, the way
        # ansible-core's `ssh -tt` does for the whole remote process
        # tree - see ControllingTty's own comment for why the tty is
        # manufactured here rather than requested from ssh. Only a remote
        # dispatch gets one: real's LOCAL connection never asks for a pty,
        # so its module children carry exactly the terminal
        # ansible-playbook itself inherited (usually none), and a
        # manufactured tty there turns a /dev/tty reader that real sees EOF
        # on - sudo's password prompt - into a permanent hang (issue
        # #1728). stdout and stderr stay the separate pipes they already
        # were (Ansible's own module keeps them separate too - only its
        # ssh-level channel is merged by -tt); stdin is the pty's slave,
        # discussed below.
        ControllingTty.ensure if @params["__krikri_remote_tty"]?

        # Without stdin: Ansible's child always has a valid fd 0 (inherited
        # from the module). A CLOSED fd 0 makes the child's first open()
        # (postfix's main.cf) land on fd 0, which changed how often postmap
        # re-read main.cf and so how many "overriding earlier entry"
        # warnings it printed (triplepoint.secure_emailer). /dev/null keeps
        # fd 0 occupied and reads as immediate EOF.
        #
        # On a remote dispatch that inherited fd 0 is real's pty, not
        # /dev/null (see ControllingTty#slave_io), so the manufactured
        # pty's slave takes its place: programs branch on `[ -t 0 ]`
        # (nix's installer's per-store-path dots, issue #2143) and a read
        # waits for an answer instead of seeing EOF at once - ssh's own
        # end of the channel is never written to, but it is never closed
        # either, so a prompt that reads stdin times out under real
        # ansible (VerneMQ's EULA, issue #2490) rather than failing
        # immediately. A task's own `stdin:` keeps its pipe - real's
        # run_command switches to subprocess.PIPE for `data:` too.
        remote_tty = @params["__krikri_remote_tty"]? ? ControllingTty.slave_io : nil
        if stdin_data
          process = Process.new(command_name, args, env: task_environment, chdir: chdir,
            output: stdout, error: stderr, input: Process::Redirect::Pipe)
        elsif remote_tty
          process = Process.new(command_name, args, env: task_environment, chdir: chdir,
            output: stdout, error: stderr, input: remote_tty)
        else
          process = File.open("/dev/null", "r") do |null_stdin|
            Process.new(command_name, args, env: task_environment, chdir: chdir,
              output: stdout, error: stderr, input: null_stdin)
          end
        end

        # Send stdin if provided. Ansible appends a newline to the
        # data unless stdin_add_newline is explicitly false (its
        # run_command: `if not binary_data: data += '\n'`, with
        # binary_data wired to `not stdin_add_newline`) - live-verified
        # against 2.19.4: `wc -l` fed "line1\nline2" counts 2 lines by
        # default, 1 with stdin_add_newline: false.
        if stdin_data && process.input
          stdin_add_newline = true?(@params["stdin_add_newline"]?, default: true)
          process.input.print(stdin_add_newline ? "#{stdin_data}\n" : stdin_data)
          process.input.close
        end

        status = process.wait
        exit_code = status.exit_code
        ended_at = Time.local
      rescue ex
        # A failed SPAWN never reaches the command module's own result
        # shape: Ansible's AnsibleModule.run_command catches the
        # OSError itself and calls fail_json with its fixed "Error
        # executing command." message, the errno as `rc`, EMPTY
        # stdout/stderr and the printable argv as `cmd` - so a
        # `register:`'d result still has .rc/.stdout/.stderr populated
        # (see the long note above) and the task is NOT reported changed.
        # Live-verified against 2.19.11: `command: /bin/does-not-exist`
        # fails with {"changed": false, "cmd": "/bin/does-not-exist",
        # "msg": "Error executing command.", "rc": 2, "stderr": "",
        # "stderr_lines": [], "stdout": "", "stdout_lines": []} while the
        # [ERROR] block reads "Module failed: Error executing command:
        # [Errno 2] No such file or directory: b'/bin/does-not-exist'" -
        # the exception text reaches the block (and only the block) as the
        # result's `exception` key.
        return with_executable_warning(
          PluginHelpers::RunCommandFailure.exec_failure(ex, command_name || "",
            PluginHelpers::RunCommandFailure.clean_args(cmd_parts)))
      end

      # strip_empty_ends (bool, default true): when true, Ansible
      # rstrips ALL trailing \r/\n characters from stdout/stderr
      # (`to_text(r['stdout']).rstrip("\r\n")` in its command.py, applied
      # only `if strip`); when false, the raw bytes are returned untouched
      # (live-verified: printf 'out\n\n\n' keeps all 6 bytes with
      # strip_empty_ends: false, collapses to "out" with the default).
      # The result carries the FULL real command-module shape: cmd is the
      # argv LIST itself, stdout_lines/stderr_lines are derived here
      # (module-side, exactly where Ansible's command.py sets them)
      # from the same splitlines() semantics the executor used to derive
      # them centrally from (Python's str.splitlines()), and msg is an
      # explicit "" on success - real command.py initializes r['msg'] =
      # '' and exit_json's it verbatim (live-verified: both
      # `ansible -m command` and `-m shell` ad-hoc successes carry
      # "msg": ""), so include_empty_msg keeps the key on the wire
      # instead of PluginResult's omit-empty-msg default dropping it.
      # The previous "Command executed successfully" text showed up as a
      # nonstandard key in ad-hoc (`ansible -m command`) result output.
      # Crystal's String#rstrip(set) strips trailing chars from the set,
      # exactly like Python's str.rstrip("\r\n").
      strip_empty_ends = true?(@params["strip_empty_ends"]?, default: true)
      final_stdout = strip_empty_ends ? stdout.to_s.rstrip("\r\n") : stdout.to_s
      final_stderr = strip_empty_ends ? stderr.to_s.rstrip("\r\n") : stderr.to_s

      # Ansible's module response serializer refuses undecodable output: 2.21
      # writes the module's dict through its strict profile JSON, so the
      # lone surrogates run_command's surrogateescape decode leaves for
      # bytes that are not UTF-8 are REFUSED there - the task fails with
      # the refusal text instead of returning them (live-verified vs 2.21.6
      # on `command: cat <binary>`, issue #2615). command.py asks
      # run_command for bytes (encoding=None), so arbitrary output is
      # exactly what reaches this point. The dict's own order decides which
      # string is named: stdout, then stderr, then the cmd list.
      refusal = PluginHelpers::StrictUtf8Response.refusal_detail(final_stdout.to_slice) ||
                PluginHelpers::StrictUtf8Response.refusal_detail(final_stderr.to_slice) ||
                reported_cmd.compact_map { |arg| PluginHelpers::StrictUtf8Response.refusal_detail(arg.to_slice) }.first?
      if refusal
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: #{refusal}", _ansible_error_detail: refusal)
      end

      # Command module always reports changed (unless skipped)
      # This matches Ansible behavior
      with_executable_warning(PluginResult.new(
        changed: true,
        failed: exit_code != 0,
        msg: exit_code == 0 ? "" : "The command exited with a non-zero return code.",
        include_empty_msg: true,
        cmd: reported_cmd,
        stdout: final_stdout,
        stdout_lines: PluginHelpers::AnsibleSplitlines.split(final_stdout),
        stderr: final_stderr,
        stderr_lines: PluginHelpers::AnsibleSplitlines.split(final_stderr),
        rc: exit_code,
        # command.py's start/end/delta (str(datetime) forms in local wall
        # time; never byte-matchable - the parity harness masks them)
        start: started_at.to_s("%F %H:%M:%S.%6N"),
        end: ended_at.to_s("%F %H:%M:%S.%6N"),
        delta: python_delta(ended_at - started_at),
        failed_flag: false,
        # Success paths only - a non-zero rc is a failure result and takes
        # FAILED_KEY_ORDER (Ansible's separate failure shape).
        key_order: exit_code == 0 ? SUCCESS_KEY_ORDER : FAILED_KEY_ORDER
      ))
    end

    # The ENOEXEC (rc 8) verdict Process.new swallows (see the call site).
    # A relative argv[0] must be probed where the CHILD would resolve it:
    # against chdir: when the task sets one, this process's cwd otherwise
    # (spawn inherits it). Leaving relative paths unprobed (the old rule,
    # which only trusted absolute ones) ran a zero-byte ./script through
    # Crystal's execvpe /bin/sh fallback and reported ok where real fails
    # with rc 8 (issue #2615) - the same class as #2078/#2104, which only
    # ever covered an absolute path. A bare name the PATH search cannot
    # place is still left to the spawn's own ENOENT.
    private def exec_format_failure(command_name : String, argv : Array(String), chdir : String?) : PluginResult?
      path = resolve_exec_path(command_name)
      return nil unless path
      probe = if path.starts_with?('/') || chdir.nil?
                path
              else
                File.join(chdir, path)
              end
      return nil unless File.file?(probe) && File::Info.executable?(probe)
      return nil if PluginHelpers::RunCommandFailure.executable_format?(probe)
      # A never-started exec reports _clean_args' rendering of the argv
      # run_command actually handed Popen - the EXPANDED one - while
      # `exception` keeps the b'...' name Popen itself saw.
      PluginHelpers::RunCommandFailure.exec_failure(path, 8,
        PluginHelpers::RunCommandFailure.clean_args(argv))
    end

    # The executable a bare argv[0] names, for the ENOEXEC probe above.
    # Deliberately a plain PATH search - see
    # RunCommandFailure.search_path's own comment for why this must not
    # consult the working directory (issue #2509).
    private def resolve_exec_path(command_name : String) : String?
      return nil if command_name.empty?
      return command_name if command_name.includes?('/')
      PluginHelpers::RunCommandFailure.search_path(command_name, ENV["PATH"]?)
    end

    # Parse command string into command and arguments, honoring quoted
    # arguments. A naive space-split mangles a quoted arg like
    # `awk -F: '{print $1}' /etc/passwd` (used by dev-sec os_hardening)
    # into three broken pieces - awk then gets `'{print` as its program and
    # fails. Ansible's command module delivers the quoted text as one
    # argv element, so a quoted argument here is kept whole and the quotes
    # (single or double) stripped, matching how Process.new would have
    # received it under a shell-less invocation.
    # `environment:` (Ansible's per-task env-var keyword), forwarded
    # here as a JSON blob under the `_environment` param key by
    # TaskExecutor#build_plugin_config (already {{ }}-substituted). Unlike
    # every other plugin, command.cr execs `command_name`/`args` directly
    # via Process.new rather than through a shell - BasePlugin#remote_exec's
    # `export K=V; ...` shell-prefix trick (which every *other* plugin's
    # shelled-out commands go through automatically) has nothing to attach
    # to here, so this reads the same `_environment` param directly and
    # passes it through Process.new's own `env:` instead.
    # Per-token expansion mirroring Ansible's
    # `os.path.expanduser(os.path.expandvars(x))` (basic.py run_command):
    # variables first, then tilde.
    private def expand_user_and_vars(token : String) : String
      expand_tilde(expand_vars(token))
    end

    # os.path.expandvars semantics: `$VAR` and `${VAR}` are replaced from
    # the environment; an unset variable is left in place verbatim (never
    # an error). Lookup uses the task's own `environment:` override (via
    # the `_environment` param, same source Process.new gets) first so a
    # `environment: PATH: ...`-style variable expands to the task's value,
    # falling back to this process's inherited environment.
    private def expand_vars(s : String) : String
      task_env = task_environment
      String.build do |out_io|
        cursor = 0
        s.scan(/\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))/) do |mat|
          out_io << s[cursor...mat.begin(0)]
          name = mat[1]? || mat[2]?
          next unless name
          out_io << (task_env.try(&.[]?(name)) || ENV[name]? || mat[0])
          cursor = mat.end(0)
        end
        out_io << s[cursor..]
      end
    end

    private def task_environment : Process::Env
      env_json = @params["_environment"]?
      env = env_json ? Hash(String, String).from_json(env_json) : nil
      env = nil if env && env.empty?
      env = with_usable_locale(env)
      env ? env.transform_values { |v| v.as(String?) } : nil
    end

    # Parses `argv:`'s JSON-array text into its literal argument list - no
    # shell splitting/quoting at all (that's the whole point of argv: over
    # cmd:/free-form). A whole-value `{{ list_var }}` container arg
    # arrives as the double-quoted JSON the wire serialized it to (see
    # substitute_task_params's whole-single-span comment); ONLY that valid
    # JSON is parsed - never a Python-repr repair pass, since a value that
    # merely LOOKS like a container (a literal `"['a']"` string, or a
    # `{% if %}...{% else %}['a']{% endif %}` block's rendered output) is
    # a plain STRING in ansible-core (live-verified vs
    # ansible-playbook 2.19.11, see apt.cr's parse_package_names).
    private def parse_argv_list(raw : String) : Array(String)
      Array(String).from_json(raw.strip)
    end

    private def parse_command(cmd : String) : Array(String)
      parts = [] of String
      current = String::Builder.new
      in_single = false
      in_double = false
      started = false

      chars = cmd.each_char.to_a
      i = 0
      while i < chars.size
        char = chars[i]
        if in_single
          if char == '\''
            in_single = false
            started = true
          else
            current << char
          end
        elsif in_double
          # Inside double quotes Python shlex.split (posix mode), which
          # ansible's command module uses, honors ONLY \" and \\ as
          # escapes - any other backslash is kept literally (so `"x\y"`
          # is one element `x\y`, not `xy`), and `$`/backtick are never
          # escapes here ($ expansion is handled elsewhere in this file).
          if char == '\\' && i + 1 < chars.size && (chars[i + 1] == '"' || chars[i + 1] == '\\')
            current << chars[i + 1]
            i += 1
          elsif char == '"'
            in_double = false
            started = true
          else
            current << char
          end
        else
          case char
          when '\''
            in_single = true
            started = true
          when '"'
            in_double = true
            started = true
          when '\\'
            next_is_space_or_end = i + 1 >= chars.size || {' ', '\t', '\n'}.includes?(chars[i + 1])
            if !started && next_is_space_or_end
              # Ansible's task-arg parser (ansible.parsing.splitter.
              # split_args, run BEFORE Jinja templating on the whole `cmd:`/
              # `command:` string) treats a bare `\` - a whole token on its
              # own, delimited by whitespace or string boundaries on both
              # sides, exactly like split(' ')'s `token == '\\'` check -
              # as a line-continuation marker: dropped entirely, not an
              # escape of the following character. This is a documented,
              # intentional Ansible authoring convention for writing a
              # long `command:` as if it were multiple lines. Found
              # benchmarking buluma.influxdb2's own `influx ping \ --host
              # "{{ influxdb_host }}"` task: treating this `\ ` as "escape
              # this space into the current token" (the old, uniform
              # behavior below) produced a malformed `" --host"` argv
              # element (stray leading space) that real `influx`'s cobra-
              # based CLI parser rejects outright as an unknown
              # subcommand - while ansible-playbook strips the lone
              # `\` and rejoins the remaining words with single spaces,
              # producing the well-formed `influx ping --host <url>` and
              # succeeding.
              i += 1 if i + 1 < chars.size
            elsif i + 1 < chars.size
              # Unquoted backslash-escape (shlex/POSIX shell semantics,
              # not just a literal character) - the char immediately
              # after is taken verbatim and the backslash itself dropped.
              # Ansible's command module parses `cmd:` the same way
              # (Python's shlex.split). Found via konstruktoid-hardening's
              # own `find ... -exec aa-enforce {} \;` - without this, the
              # final argv token was the two characters `\;` instead of
              # find's actual required terminator `;`, and find rejected
              # it outright ("missing argument to `-exec'"). This branch
              # only fires when the backslash is NOT a standalone token
              # (already part of a word, or followed by a non-whitespace
              # char) - see the line-continuation case above for the
              # whitespace-delimited case.
              current << chars[i + 1]
              i += 1
              started = true
            else
              current << char
              started = true
            end
          when ' ', '\t', '\n'
            if started
              parts << current.to_s
              current = String::Builder.new
              started = false
            end
          else
            current << char
            started = true
          end
        end
        i += 1
      end

      parts << current.to_s if started
      parts
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::CommandPlugin.new(config)
plugin.run
