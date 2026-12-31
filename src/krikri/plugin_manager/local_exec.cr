require "../plugin_manager"

module Krikri
  class PluginManager
    # `sudo` argv for the local (ansible_connection=local) become path.
    # *interactive* is the probe result (a password is set AND sudo says
    # one is required): `sudo -S -p ''` reads it off the very stdin pipe
    # that carries the plugin's config, prefixed by
    # #local_plugin_stdin - the password itself never appears in this
    # argv. NOOPASSWD keeps the historical `sudo -n` with an untouched
    # stdin, so -K with passwordless sudo behaves exactly as before.
    # *become_flags* is the task's resolved `become_flags:` keyword (or
    # `ansible_become_flags` var). Ansible's sudo plugin hands the list to
    # sudo as-is in place of its own defaults, so krikri does the same:
    # `--login`/`-i` sources the become user's login profile (issue #716:
    # a PATH built there is where `shell: nautobot-server migrate` found a
    # venv-installed command, rc 127 without it), and `-E` preserves the
    # environment (issue #1486: SSH_AUTH_SOCK for an agent-authenticated
    # `git clone` as root).
    private def self.local_sudo_argv(sudo_user : String, plugin_path : String, interactive : Bool, become_flags : String? = nil) : Array(String)
      local_sudo_command_argv(sudo_user, [plugin_path], interactive, become_flags)
    end

    private def self.local_sudo_command_argv(sudo_user : String, command : Array(String), interactive : Bool, become_flags : String? = nil) : Array(String)
      sudo_become_flags(become_flags, interactive) + ["-u", sudo_user, "--"] + command
    end

    # Runs *command* locally under the task's become escalation and
    # captures its streams. Ansible runs its async_wrapper through the
    # become plugin, so the job directory resolves in the become user's
    # HOME rather than the controller login user's: local async uses this
    # for the launch, status read and cleanup that must share that home
    # (issue #3772).
    def self.run_local_command(command : Array(String), input : String, become : Bool, become_user : String?,
                               become_password : String? = nil, become_flags : String? = nil,
                               become_method : String? = nil) : {Int32, String, String}
      sudo_user = become_needed?(become, become_user, local_username) ? become_user : nil
      return run_local_process(command, input) unless sudo_user
      if su_become_method?(become_method)
        return run_local_su_command(command, input, sudo_user, become_flags, become_password)
      end
      interactive = false
      if become_password
        interactive = !sudo_noninteractive?(sudo_user)
      end
      if interactive && !sudo_flags_read_stdin?(sudo_become_flags(become_flags, true))
        interactive = false
      end
      argv = ["sudo"] + local_sudo_command_argv(sudo_user, command, interactive, become_flags)
      run_local_process(argv, local_plugin_stdin(input, become_password, interactive))
    end

    private def self.run_local_process(argv : Array(String), input : String) : {Int32, String, String}
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      process = Process.new(argv.first, argv[1..],
        input: Process::Redirect::Pipe,
        output: stdout,
        error: stderr,
        env: local_plugin_env)
      write_plugin_stdin(process, input)
      status = process.wait
      {status.exit_code, stdout.to_s, stderr.to_s}
    rescue ex
      {127, "", ex.message.to_s}
    end

    private def self.run_local_su_command(command : Array(String), input : String, become_user : String,
                                          become_flags : String?, become_password : String?) : {Int32, String, String}
      marker = su_become_success_marker
      target = command.map { |arg| Shell.quote_arg(arg) }.join(' ')
      flags = become_flags ? Shell.shlex_split(become_flags) : [] of String
      su_args = flags + [become_user, "-c", "/bin/sh -c #{Shell.quote_arg("echo #{marker} ; exec #{target}")}"]
      stdout_buf = IO::Memory.new
      stderr_buf = IO::Memory.new
      stdout_closed = false
      stderr_closed = false
      process = spawn_local_plugin(["su"] + su_args, nil, Process::Redirect::Pipe, Process::Redirect::Pipe)
      spawn do
        read_su_stream(process.output, stdout_buf)
        stdout_closed = true
      end
      spawn do
        read_su_stream(process.error, stderr_buf)
        stderr_closed = true
      end

      password_sent = false
      prompt_offset = 0
      marked = false
      deadline = Time.instant + SU_BECOME_SUCCESS_TIMEOUT_SECONDS.seconds
      loop do
        if stdout_buf.to_s.includes?(marker)
          marked = true
          break
        end
        if stdout_closed && (stderr_closed || process.terminated?)
          break
        end
        if password = become_password
          stderr_text = stderr_buf.to_s
          if password_sent
            break if su_become_password_prompt?(stderr_text[prompt_offset..]? || "")
          elsif su_become_password_prompt?(stderr_text)
            password_sent = true
            prompt_offset = stderr_text.size
            send_su_become_password(process, password)
          end
        end
        break if Time.instant > deadline
        sleep 10.milliseconds
      end

      unless marked
        unless process.terminated?
          begin
            process.signal(Signal::KILL)
          rescue RuntimeError
          end
        end
        return {1, strip_su_become_success(stdout_buf.to_s, marker), stderr_buf.to_s}
      end

      write_plugin_stdin(process, input)
      status = process.wait
      drain_deadline = Time.instant + SU_STREAM_DRAIN_TIMEOUT
      until (stdout_closed && stderr_closed) || Time.instant > drain_deadline
        sleep 1.millisecond
      end
      {status.exit_code, strip_su_become_success(stdout_buf.to_s, marker), stderr_buf.to_s}
    rescue ex
      {127, "", ex.message.to_s}
    end

    # What goes into the local plugin process's stdin: the config, or
    # `<password>\n<config>` when sudo will actually consume that first
    # line.
    private def self.local_plugin_stdin(config : String, become_password : String?, interactive : Bool) : String
      interactive && become_password ? "#{become_password}\n#{config}" : config
    end

    # `sudo -n -u <user> -- true`: does sudo accept this escalation with
    # no password right now? Exit status only - `sudo -n` never prompts
    # and never reads stdin, and a probe must NOT submit a wrong
    # password (PAM failure counters/lockout). Failure to run sudo at
    # all answers "needs a password" conservatively: the -S path then
    # either works or fails the same way `sudo -n` would have.
    def self.sudo_noninteractive?(sudo_user : String) : Bool
      Process.run("sudo", ["-n", "-u", sudo_user, "--", "true"],
        output: Process::Redirect::Close,
        error: Process::Redirect::Close
      ).exit_code? == 0
    rescue IO::Error
      false # no sudo to spawn: "needs a password" is the conservative answer
    end

    # The one spawn for every local plugin process. When a task deadline
    # applies, the deadline kill must take the plugin's WHOLE process tree
    # down (the shell module runs its command as the plugin's own child -
    # a bare SIGKILL to the plugin binary would orphan the `sh -c` and
    # everything under it), so only then does the spawn pay for the
    # OwnProcessGroup wrapper: the spawn gets its own process group, so
    # the kill targets the group. The normal path keeps the exact spawn
    # shape it always had. *argv* is the command and its arguments (no
    # shell involved, so no member needs escaping); *output*/*error* are
    # either IO sinks the process writes into directly or
    # `Process::Redirect::Pipe` for a caller that drains the process's own
    # pipes itself.
    private def self.spawn_local_plugin(argv : Array(String), task_timeout : Int64?, output : Process::Stdio, error : Process::Stdio) : Process
      argv = OwnProcessGroup.argv(argv) if task_timeout_applies?(task_timeout)
      Process.new(argv.first, argv[1..],
        input: Process::Redirect::Pipe,
        output: output,
        error: error,
        env: local_plugin_env
      )
    end

    private def self.execute_local_plugin_impl(plugin_name : String, config : String, become : Bool, become_user : String?, become_password : String? = nil, task_timeout : Int64? = nil, become_flags : String? = nil, become_method : String? = nil, *, stderr_capture : IO? = nil) : JSON::Any
      plugin_path = get_local_plugin_path(plugin_name)
      plugin_path = staged_local_plugin_path(plugin_name, plugin_path) if become && become_user

      # Execute plugin with config via stdin using Process
      stdout = IO::Memory.new
      stderr = IO::Memory.new

      # Same "does this escalation need sudo at all?" gate as before
      # (become_needed? plus a real become_user), plus - only when a
      # become password is actually set - the one-time NOOPASSWD probe
      # that picks `sudo -n` over `sudo -S`.
      sudo_user = become_needed?(become, become_user, local_username) ? become_user : nil
      # `su` builds an entirely different command line (and its own become
      # handshake) from sudo's, so it takes its own transport - ahead of
      # sudo's own password probe, which a su task must never pay for.
      if sudo_user && su_become_method?(become_method)
        begin
          return execute_local_su_plugin(plugin_path, config, sudo_user, become_flags, become_password, task_timeout, stderr_capture)
        rescue ex
          return local_plugin_exception_result(ex, "")
        end
      end
      interactive = false
      if sudo_user && become_password
        interactive = !sudo_noninteractive?(sudo_user)
      end
      # A task's own become_flags replace sudo's default flags, and only
      # -S/--stdin lets sudo take its password off the pipe. Without it,
      # prefixing the plugin's config with the password would feed the
      # password to the PLUGIN as config - fall back to the plain form and
      # let sudo refuse, exactly as Ansible's sudo does with those flags.
      if interactive && !sudo_flags_read_stdin?(sudo_become_flags(become_flags, true))
        interactive = false
      end

      begin
        # No shell involved (args passed as a real argv array, not
        # interpolated into a command string), so become_user doesn't need
        # shell-escaping here - unlike the remote/SSH path below, where
        # it does.
        argv = if sudo_user
                 ["sudo"] + local_sudo_argv(sudo_user, plugin_path, interactive, become_flags)
               else
                 [plugin_path]
               end
        process = spawn_local_plugin(argv, task_timeout, stdout, stderr)

        stdin_data = local_plugin_stdin(config, become_password, interactive)

        if task_timeout
          # Same "bound a blocking pipe op + #wait to a wall-clock deadline
          # on a separate fiber" shape as SSHManager#run_with_timeout (see
          # its comment for why the pipe write needs bounding too). On
          # expiry the process GROUP is SIGKILLed - the spawned fiber's
          # #wait then unblocks and reaps, so nothing leaks - and the
          # `_task_timeout` marker result is returned for the executor to
          # convert into Ansible's Timed-out task failure.
          completed = Channel(Nil).new(1)
          spawn do
            begin
              process.input.print(stdin_data)
              process.input.close
              process.wait
            rescue IO::Error
              # The process is already gone (killed on timeout), so its stdin
              # pipe is too.
            ensure
              # Always settle the select below, whatever was raised.
              completed.send(nil)
            end
          end
          timed_out = false
          select
          when completed.receive
          when timeout(task_timeout.seconds)
            timed_out = true
          end
          if timed_out
            kill_plugin_process_group(process)
            return task_timeout_marker(task_timeout)
          end
          output = stdout.to_s
        else
          # Config to stdin (password line first when sudo -S will read
          # it — see #local_plugin_stdin). #write_plugin_stdin swallows
          # the EPIPE a sudo that already exited leaves behind, so
          # #wait + the parse below book the become failure, never a
          # write error.
          write_plugin_stdin(process, stdin_data)

          process.wait
          output = stdout.to_s
        end

        finish_local_plugin_output(output, stderr.to_s, become: !sudo_user.nil?, stderr_capture: stderr_capture)
      rescue ex
        local_plugin_exception_result(ex, stderr.to_s)
      end
    end

    # The result of a local plugin run that never produced one (its spawn
    # failed, or the su handshake's own transport blew up): a
    # connection-level failure, so `changed_when:`/`failed_when:` can never
    # reinterpret a result no module produced.
    private def self.local_plugin_exception_result(ex : Exception, stderr_text : String) : JSON::Any
      JSON.parse({
        "changed"             => false,
        "failed"              => true,
        "msg"                 => "Plugin execution failed: #{ex.message}",
        "stderr"              => stderr_text,
        "_connection_failure" => true,
      }.to_json)
    end

    # The one place a finished local plugin process's streams become a task
    # result. Both local escalations hand their output here - sudo's direct
    # spawn and su's marker-guarded spawn - so a change to how a local
    # plugin's output is interpreted cannot reach only one of them.
    #
    # *become* is whether sudo was in the command line: sudo can be gone
    # before the plugin ever reads its config, and ansible books that as
    # the become failure ("Premature end of stream waiting for become
    # success." with sudo's stderr appended) rather than unparseable module
    # output. su's own premature end is recognized in-band by its marker
    # wait, so its callers pass false here.
    private def self.finish_local_plugin_output(output : String, stderr_text : String, become : Bool, stderr_capture : IO?) : JSON::Any
      # Everything the plugin process wrote to its own stderr, handed to a
      # caller that has to reproduce async_wrapper's job file - which
      # merges the module's stderr whether or not the module died (its
      # `except` branches carry `stderr` too), so the copy happens before
      # the parse below.
      stderr_capture.try { |capture| capture.print(stderr_text) }

      begin
        normalize_module_result(BigJson.parse(output, escape_user_strings: true))
      rescue ex
        if become && (failure = become_premature_end_result(output, stderr_text))
          return failure
        end
        # Parsing failed - return error with details. Ansible's
        # own equivalent (a become/connection failure, e.g. "Premature
        # end of stream waiting for become success" - no module ever
        # ran, so there's no result JSON to reinterpret) is unignorable
        # by failed_when: - see `_connection_failure`'s own comment on
        # apply_changed_failed_when for why this needs the same marker.
        JSON.parse({
          "changed"             => false,
          "failed"              => true,
          "msg"                 => "Failed to parse plugin output",
          "stdout"              => output,
          "stderr"              => stderr_text,
          "parse_error"         => ex.message,
          "_connection_failure" => true,
        }.to_json)
      end
    end

    # Drains one of the su process's streams into *buffer* until EOF. The
    # caller polls the buffers: the success marker and su's password prompt
    # have to be watched WHILE the process runs, which is why this path
    # can't use the plain IO::Memory sinks the sudo spawn writes into.
    private def self.read_su_stream(io : IO, buffer : IO::Memory) : Nil
      chunk = Bytes.new(SU_READ_CHUNK_BYTES)
      loop do
        count = begin
          io.read(chunk)
        rescue IO::Error
          0
        end
        break if count <= 0
        buffer.write(chunk[0, count])
      end
    end

    # The local `su` escalation. ansible's su become plugin hands the
    # connection a `/bin/sh -c 'echo BECOME-SUCCESS-<id> ; <module>'`
    # wrapper, and the local connection waits for that marker before it
    # sends the module any stdin (plugins/connection/local.py's
    # _ensure_become_success). Both halves matter here:
    #
    # * su that must prompt for a password it was never given blocks at
    #   "Password:" and never reaches the module, so the wait expiring is
    #   the ordinary "no escalation" verdict - ansible raises
    #   AnsibleConnectionFailure and the host is booked UNREACHABLE, with
    #   the collected prompt in the message.
    # * feeding su the module's config while it is still asking for a
    #   password would hand it a bogus password AND cost the module its
    #   payload, which is why the write waits for the marker.
    private def self.execute_local_su_plugin(plugin_path : String, config : String, become_user : String,
                                             become_flags : String?, become_password : String?,
                                             task_timeout : Int64?, stderr_capture : IO?) : JSON::Any
      started = Time.instant
      marker = su_become_success_marker
      argv = local_su_argv(become_user, plugin_path, become_flags, marker)
      stdout_buf = IO::Memory.new
      stderr_buf = IO::Memory.new
      stdout_closed = false
      stderr_closed = false

      # setsid only for the `timeout:` path, exactly like the sudo spawn:
      # its deadline kill must take the whole process group down (see
      # #spawn_local_plugin).
      process = spawn_local_plugin(["su"] + argv, task_timeout,
        Process::Redirect::Pipe, Process::Redirect::Pipe)

      spawn do
        read_su_stream(process.output, stdout_buf)
        stdout_closed = true
      end
      spawn do
        read_su_stream(process.error, stderr_buf)
        stderr_closed = true
      end

      password_sent = false
      prompt_offset = 0
      duplicate_prompt = false
      marked = false
      stream_ended = false
      expired = false
      success_deadline = started + SU_BECOME_SUCCESS_TIMEOUT_SECONDS.seconds
      task_deadline = task_timeout_seconds(task_timeout).try { |budget| started + budget }
      loop do
        if stdout_buf.to_s.includes?(marker)
          marked = true
          break
        end
        # su exited before it ever escalated (its streams are closed, or it
        # is reaped with nothing left to read): ansible tells that apart
        # from the timeout and words it "Premature end of stream".
        if stdout_closed && (stderr_closed || process.terminated?)
          stream_ended = true
          break
        end
        if task_deadline && Time.instant > task_deadline
          expired = true
          break
        end
        if password = become_password
          stderr_text = stderr_buf.to_s
          if password_sent
            # A prompt that shows up again after the password went out is
            # ansible's "Duplicate become password prompt encountered".
            if su_become_password_prompt?(stderr_text[prompt_offset..]? || "")
              duplicate_prompt = true
              break
            end
          elsif su_become_password_prompt?(stderr_text)
            password_sent = true
            prompt_offset = stderr_text.size
            send_su_become_password(process, password)
          end
        end
        break if Time.instant > success_deadline
        sleep 10.milliseconds
      end

      unless marked
        kill_plugin_process_group(process) unless process.terminated?
        # The task's own `timeout:` ran out before the escalation did: that
        # is ansible's Timed-out task failure, not a connection verdict.
        if expired
          return task_timeout_marker(task_timeout)
        end
        stdout_text = stdout_buf.to_s
        stderr_text = stderr_buf.to_s
        # A repeated prompt never escalates either, so it is booked the same
        # connection-level way, carrying the prompt ansible collected.
        if duplicate_prompt
          return su_become_failure_result("Duplicate become password prompt encountered", stdout_text, stderr_text, become_password)
        end
        if stream_ended
          return su_become_failure_result("Premature end of stream", stdout_text, stderr_text, become_password)
        end
        return su_become_timeout_result(stdout_text, stderr_text, become_password)
      end

      write_plugin_stdin(process, config)

      wait_done = Channel(Nil).new(1)
      spawn do
        begin
          process.wait
        rescue IO::Error
          # Closing the pipes of a killed process.
        ensure
          # Always settle the wait below: without a deadline it has no other
          # way out.
          wait_done.send(nil)
        end
      end
      timed_out = false
      if task_timeout
        remaining = started + task_timeout.seconds - Time.instant
        select
        when wait_done.receive
        when timeout(remaining > Time::Span.zero ? remaining : Time::Span.new(nanoseconds: 1))
          timed_out = true
        end
      else
        wait_done.receive
      end
      if timed_out
        kill_plugin_process_group(process)
        return task_timeout_marker(task_timeout)
      end
      # Both readers reach EOF once the process is reaped; bound the wait in
      # case a grandchild inherited the pipes and outlives the plugin.
      drain_deadline = Time.instant + SU_STREAM_DRAIN_TIMEOUT
      until (stdout_closed && stderr_closed) || Time.instant > drain_deadline
        sleep 1.millisecond
      end
      finish_local_plugin_output(strip_su_become_success(stdout_buf.to_s, marker), stderr_buf.to_s, become: false, stderr_capture: stderr_capture)
    end

    # Writes *config* to a plugin process's stdin and closes it. A
    # plugin (or sudo) that exits before reading leaves the read end
    # closed, so the write can hit EPIPE and the close can fail too —
    # both are swallowed and the caller's parse of the (empty) output
    # produces the real verdict (see #finish_local_plugin_output).
    private def self.write_plugin_stdin(process : Process, config : String) : Nil
      begin
        process.input.print(config)
      rescue IO::Error
      ensure
        begin
          process.input.close
        rescue IO::Error
        end
      end
    end

    # The task's own `timeout:` budget, or nil when it set none.
    private def self.task_timeout_seconds(task_timeout : Int64?) : Time::Span?
      return nil unless task_timeout && task_timeout_applies?(task_timeout)
      task_timeout.seconds
    end

    # The password ansible's local connection writes when su prompts (it
    # rides the same stdin pipe the config later uses, exactly like sudo
    # -S). A process that already died just drops the write.
    private def self.send_su_become_password(process : Process, password : String) : Nil
      process.input.print(password, '\n')
      process.input.flush
    rescue IO::Error
    end

    # SIGKILLs *process* and, because the timeout path spawns it under
    # `setsid` (its own session/process group), its whole process group -
    # the plugin's own children (the shell module's `sh -c`, everything
    # IT spawned) would otherwise survive as orphans and run to
    # completion. Best effort in both directions: a group whose members
    # already exited (ESRCH) or a vanished pid is ignored, and a plain
    # direct-child SIGKILL goes out on top so even a spawn that somehow
    # skipped the setsid wrapper still dies.
    private def self.kill_plugin_process_group(process : Process) : Nil
      LibC.kill(-process.pid, Signal::KILL.value)
      begin
        process.signal(Signal::KILL) unless process.terminated?
      rescue RuntimeError
        # Crystal raises RuntimeError when kill(2) fails: the process was gone
        # between the terminated? check and the signal, so the group kill
        # above did its work.
      end
    end
  end
end
