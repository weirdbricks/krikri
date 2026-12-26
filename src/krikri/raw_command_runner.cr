require "process"
require "./own_process_group"

# Runs a raw: command on the controller for a local connection.
#
# WHY this is not LocalExecutor: raw must behave like Ansible's local
# connection, which launches every command through
# C.DEFAULT_EXECUTABLE (/bin/sh) with shell=True and no stdin. LocalExecutor's
# argv fast path and its /bin/bash shell change what the command sees - a
# missing binary is worded by bash ("/bin/sh: line 1: X: No such file or
# directory") where real registers dash's "/bin/sh: 1: X: not found"
# (issue #2795, and the live capture behind issue #896).
module Krikri
  module RawCommandRunner
    alias Result = NamedTuple(exit_code: Int32, stdout: String, stderr: String, timed_out: Bool)

    # *timeout* is the task's remaining `timeout:` budget in whole seconds.
    def self.exec(command : String, timeout : Int32? = nil) : Result
      run(["-c", command], nil, timeout)
    end

    # The become-password wrapper carries the password in its own text (the
    # sudo -S pipe it builds), so it must reach /bin/sh as a script on
    # stdin - never as a `-c` argv element another local user could read
    # out of ps. This is the same reason the remote path uses
    # SSHManager.exec_script for it.
    def self.exec_script(script : String, timeout : Int32? = nil) : Result
      run([] of String, script, timeout)
    end

    private def self.run(shell_args : Array(String), stdin_script : String?, timeout : Int32?) : Result
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      input = stdin_script ? Process::Redirect::Pipe : Process::Redirect::Close

      unless timeout
        process = Process.new("/bin/sh", shell_args, input: input, output: stdout, error: stderr)
        feed(process, stdin_script)
        status = process.wait
        return {exit_code: signal_safe_exit_code(status), stdout: stdout.to_s,
                stderr: stderr.to_s, timed_out: false}
      end

      # The task's timeout kill must take the whole command tree down, so
      # the run gets its own process group (see OwnProcessGroup) and the kill targets
      # that group - the same spawn shape PluginManager's local dispatch
      # uses for a `timeout:` task.
      argv = OwnProcessGroup.argv(["/bin/sh"] + shell_args)
      process = Process.new(argv.first, argv[1..], input: input, output: stdout, error: stderr)
      feed(process, stdin_script)
      completed = Channel(Process::Status).new(1)
      spawn do
        begin
          completed.send(process.wait)
        rescue
        end
      end
      select
      when status = completed.receive
        {exit_code: signal_safe_exit_code(status), stdout: stdout.to_s,
         stderr: stderr.to_s, timed_out: false}
      when timeout(timeout.seconds)
        LibC.kill(-process.pid, Signal::KILL.value)
        begin
          process.signal(Signal::KILL) unless process.terminated?
        rescue
        end
        {exit_code: 137, stdout: stdout.to_s, stderr: stderr.to_s, timed_out: true}
      end
    end

    private def self.feed(process : Process, script : String?) : Nil
      return unless script
      begin
        process.input.print(script)
      rescue IO::Error
      ensure
        begin
          process.input.close
        rescue
        end
      end
    end

    private def self.signal_safe_exit_code(status : Process::Status) : Int32
      if status.normal_exit?
        status.exit_code
      elsif signal = status.exit_signal?
        128 + signal.to_i
      else
        128
      end
    end
  end
end
