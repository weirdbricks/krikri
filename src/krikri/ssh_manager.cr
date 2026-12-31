require "process"
require "file_utils"
require "json"
require "openssl"

# SSH Manager - CLI-based implementation
# Uses native SSH command with ControlMaster for connection pooling
require "./cli_options"
require "./shell"
require "./spawn_error"
require "./timing_profile"
require "./bigint_json"
require "./plugin_daemon"
require "./connection_settings"
require "./ssm_transport"
require "./ssm_unreachable_msg"
require "./ansible_config"
require "./run_options"
require "./shell_type_setting"

@[Link("util")]
lib LibSshStdinPty
  fun openpty = openpty(amaster : LibC::Int*, aslave : LibC::Int*, name : LibC::Char*, termp : Void*, winp : Void*) : LibC::Int
end

module Krikri
  class SSHManager
    # Default per-command execution timeout for #exec/#exec_script/
    # #daemon_send. Ansible has no default command-duration limit at all
    # (only `async:` tasks set an explicit max duration); a generous
    # bound still protects against a wedged command while leaving room
    # for compile-from-source/large-package-install tasks.
    DEFAULT_EXEC_TIMEOUT_SECONDS = 3600

    # Control socket directory - stable across processes (no pid suffix),
    # mirroring Ansible's ~/.ansible/cp so a later invocation can reuse a
    # still-alive ControlPersist master. Socket names under it are
    # per-target (get_control_path), so concurrent processes on different
    # hosts never share a socket; concurrent clients on the same target's
    # mux socket are exactly what Ansible does.
    @@control_path_dir = File.join(ENV["HOME"]? || Path.home.to_s, ".ansible", "cp")

    # Read-only accessor for diagnostics/specs (the spec suite pins the
    # pid-independent directory).
    def self.control_path_dir : String
      @@control_path_dir
    end

    # Connection pool statistics
    @@stats = {
      "connections_created" => 0,
      "connections_reused"  => 0,
      "commands_executed"   => 0,
      "files_uploaded"      => 0,
      "files_downloaded"    => 0,
    }

    # Initialize - ensure the control directory exists and is safe to use.
    # Called from every SSH operation; each directory only needs creating
    # once, so the Dir.exists? stat is guarded by a per-directory flag.
    @@control_dirs_ready = Set(String).new

    def self.init : Nil
      init_control_dir(@@control_path_dir)
    end

    # Ensure *dir* exists, is owner-only (0700) and belongs to this user,
    # the same checks the default ~/.ansible/cp directory has always had.
    # ansible_control_path_dir/env/ini can move the directory, so the
    # check is per path rather than a single module flag.
    def self.init_control_dir(dir : String) : Nil
      return if @@control_dirs_ready.includes?(dir)
      existed = Dir.exists?(dir)
      Dir.mkdir_p(dir) unless existed
      # ansible's makedirs_safe only touches a directory it creates; the
      # default ~/.ansible/cp keeps krikri's stricter hardening for a
      # pre-existing directory too (0700 + ownership check).
      if !existed
        File.chmod(dir, 0o700)
      elsif dir == @@control_path_dir
        # Control sockets live here; the directory must never be
        # group/world-readable (0700 also blocks another local user
        # pre-creating it to hijack the sockets). Both this chmod and the
        # ownership check below run even when the directory already existed,
        # so a pre-existing wrong directory is never used unverified.
        File.chmod(dir, 0o700)
        # Close the mkdir->chmod window: verify the directory is actually
        # ours and not a foreign-owned dir planted (or left) at this
        # predictable path. Better to hard-fail than multiplex over sockets
        # a third party can read.
        if File.info(dir).owner_id != LibC.getuid.to_s
          raise "SSH control path dir #{dir} is not owned by the current user - refusing to use it"
        end
      end
      @@control_dirs_ready.add(dir)
    end

    # --- connection password (sshpass) support ---------------------------
    #
    # `-k`/`--ask-pass`/`--connection-password-file` and inventory
    # `ansible_password`/`ansible_ssh_pass` register a password here
    # against the exact (host, user, port) triple every ssh/scp/rsync call
    # is keyed on. It is handed to sshpass ONLY through the SSHPASS
    # environment variable (`sshpass -e`), never on argv where `ps` could
    # read it.
    @@connection_passwords = Hash({String, String, Int32?}, String).new

    # sshpass presence, resolved once per process (availability cannot
    # change mid-run).
    @@sshpass_available : Bool? = nil

    def self.sshpass_available? : Bool
      cached = @@sshpass_available
      return cached unless cached.nil?

      # A PATH search, not a spawned `which`: this probe runs from the
      # synchronize action plugin, and a minimal PATH without `which`
      # crashed the whole playbook with File::NotFoundError (issue #1643).
      @@sshpass_available = !Process.find_executable("sshpass").nil?
    end

    # Spec seam - availability is a process-wide PATH answer, so tests
    # that need the "sshpass missing" path (or need it NOT to fire on a
    # machine that happens to lack sshpass) pin the result directly.
    def self.sshpass_available_for_spec=(available : Bool?)
      @@sshpass_available = available
    end

    # A registered password is delivered via `sshpass -e` when sshpass is
    # installed, or OpenSSH's SSH_ASKPASS fallback when it is not
    # (ansible-core's default password_mechanism=ssh_askpass).
    # Registration therefore never raises.
    def self.register_connection_password(host : String, user : String, port : Int32?, password : String?) : Nil
      return unless password
      @@connection_passwords[{host, user, port}] = password
    end

    # Resolves the connection password for one target; a nil password never
    # erases a password registered elsewhere for the same triple.
    def self.password_for(host : String, user : String, port : Int32?) : String?
      @@connection_passwords[{host, user, port}]?
    end

    # Spec seam - the registry is process-global, so tests clear it
    # rather than leaking passwords (or the triple keys) between specs.
    def self.clear_connection_passwords_for_spec : Nil
      @@connection_passwords.clear
    end

    # argv prefix for ssh/scp when a password is set. With sshpass
    # installed the password travels only in SSHPASS (`sshpass -e`), never
    # on argv. Without sshpass the argv stays unwrapped and the askpass
    # overlay in #sshpass_env carries the password (also env-only).
    def self.sshpass_prefix(password : String?) : Array(String)
      return [] of String unless password
      sshpass_available? ? ["sshpass", "-e"] : [] of String
    end

    def self.sshpass_env(password : String?) : Hash(String, String)?
      password ? connection_password_env(password) : nil
    end

    # Only called with a non-nil password; #sshpass_env handles the nil case.
    private def self.connection_password_env(password : String) : Hash(String, String)
      if sshpass_available?
        {"SSHPASS" => password}
      else
        env = {
          "SSHPASS"             => password,
          "SSH_ASKPASS"         => askpass_helper_path,
          "SSH_ASKPASS_REQUIRE" => "force",
        } of String => String
        env["DISPLAY"] = "-" unless ENV.has_key?("DISPLAY")
        env
      end
    end

    # The extra ssh option ansible-core emits on every ssh/scp invocation
    # under its default password_mechanism=ssh_askpass (ssh.py), bounding
    # password prompts to one so a wrong password fails fast.
    def self.askpass_args : Array(String)
      ["-o", "NumberOfPasswordPrompts=1"]
    end

    # ansible-core's ssh connection plugin adds these whenever NO connection
    # password is configured (ssh.py's "ansible_password/ansible_ssh_password
    # not set" block): without them ssh falls through to keyboard-interactive
    # and password prompts on an auth failure, and the askpass noise lines
    # ("ssh_askpass: exec ...", "Permission denied, please try again.")
    # pollute the unreachable stderr that ansible's fatal msg embeds
    # verbatim (issue #887: ansible's rejected-user stderr is just the
    # known-hosts warning plus the `user@host: Permission denied` line).
    # With a password configured sshpass/askpass handle the prompt the way
    # ansible's password path does, so the options stay off there.
    def self.no_password_auth_args(password : String?) : Array(String)
      password ? [] of String : [
        "-o", "KbdInteractiveAuthentication=no",
        "-o", "PreferredAuthentications=gssapi-with-mic,gssapi-keyex,hostbased,publickey",
        "-o", "PasswordAuthentication=no",
      ]
    end

    # The SSH_ASKPASS helper for the no-sshpass fallback: a tiny shell
    # script that answers ssh's password prompt with SSHPASS from the
    # environment - the same env-only channel `sshpass -e` uses. Created
    # once per process in a fresh owner-only (0700) temp dir and removed
    # at exit.
    @@askpass_helper : String? = nil
    @@askpass_cleanup_registered = false

    def self.askpass_helper_path : String
      cached = @@askpass_helper
      return cached if cached

      # A fresh, unpredictable, owner-only (0700) directory created with
      # mkdir (which fails if the name exists): the helper receives the
      # connection password in its environment, so another local user must
      # not be able to pre-create the path or swap the file.
      dir = File.join(Dir.tempdir, "krikri-askpass-#{Random::Secure.hex(12)}")
      Dir.mkdir(dir, 0o700)
      path = File.join(dir, "askpass.sh")
      File.write(path, "#!/bin/sh\nprintf '%s\\n' \"$SSHPASS\"\n", perm: 0o700)
      unless @@askpass_cleanup_registered
        @@askpass_cleanup_registered = true
        at_exit do
          File.delete(path) if File.exists?(path)
          Dir.delete(dir) if Dir.exists?(dir)
        rescue
          nil
        end
      end
      @@askpass_helper = path
      path
    end

    # Runs *block* (given the spawned *process*) on a separate fiber and
    # bounds it to *timeout_seconds* wall-clock time. SSH keepalives only
    # bound an established session, not a local blocking Process#wait or
    # a stdin pipe write blocked because nothing is reading the other
    # end.
    #
    # On timeout, SIGKILLs the process and gives it a 5s grace to actually
    # exit and report a status before returning a synthesized timeout
    # failure. The spawned fiber is left to finish on its own (a killed
    # child unblocks wait / fails pipe writes), so nothing leaks
    # permanently.
    #
    # Public (not private) so the timeout semantics can be spec'd directly
    # against a real local process - see test/unit/ssh_manager_timeout_test.cr.
    def self.run_with_timeout(
      process : Process,
      timeout_seconds : Int32,
      &block : Process -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    ) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      channel = Channel(NamedTuple(exit_code: Int32, stdout: String, stderr: String)).new(1)

      spawn do
        result = begin
          block.call(process)
        rescue ex
          {exit_code: 255, stdout: "", stderr: "SSH execution failed: #{ex.message}"}
        end
        channel.send(result)
      end

      select
      when result = channel.receive
        result
      when timeout(timeout_seconds.seconds)
        begin
          process.terminate(graceful: false)
        rescue
        end
        select
        when result = channel.receive
          result
        when timeout(5.seconds)
          {exit_code: 255, stdout: "", stderr: "SSH command timed out after #{timeout_seconds}s (host likely unreachable) and did not exit even after being killed"}
        end
      end
    end

    # Process::Status#exit_code raises RuntimeError for a signal-killed
    # process (the run_with_timeout SIGKILL path). Map a signal death to
    # the conventional 128+signal value; anything else passes through.
    private def self.signal_safe_exit_code(status : Process::Status) : Int32
      if status.normal_exit?
        status.exit_code
      elsif signal = status.exit_signal?
        128 + signal.to_i
      else
        # Unreachable on Unix: a status with no signal is a Normal exit
        # reason, so the branch above already took it. Only Windows can
        # land here (it never reports a signal) - fall back to the
        # conventional "died abnormally" code rather than raising.
        128
      end
    end

    # Signatures that mean one of ansible's own NOT_SSH_ERRORS: some
    # other program - not ssh(1) - produced the 255 exit, so the
    # transport itself was fine (plugins/connection/ssh.py's
    # b_NOT_SSH_ERRORS, scanned in BOTH streams).
    private NOT_SSH_ERROR_SIGNATURES = [
      "Traceback (most recent call last):", # Python 2.6 failing while invoking a script via -m
      "PHP Parse error:",                   # PHP always exits with an error
      "chmod: invalid mode",                # chmod, mostly on AIX
      "chmod: A flag or octal number is not correct.",
    ]

    # stderr shapes only ssh(1) itself (or this class's own rescue/
    # timeout paths) ever produce. These only matter for a NON-255 exit
    # (which ssh never uses for its own failures, but this class's
    # synthesized timeout/rescue results and sshpass wrappers can):
    #   - A remote module crash's stderr comes from the remote bash/
    #     plugin process (a loader error like "error while loading
    #     shared libraries", a traceback, a plain "Permission denied"
    #     from touching a root-owned file) - none of those match these
    #     shapes, so it keeps its generic failed-task booking.
    #     "Permission denied" specifically only matches with ssh's own
    #     " (publickey..." auth-method list attached, which a remote
    #     command's stderr never carries.
    #   - Conversely a remote command COULD print transport-adjacent
    #     text of its own (a curl's "Connection timed out"), so bare
    #     phrases like that are NOT matched here - the connect-failure
    #     shape is only recognized with ssh's own "ssh: connect to host"
    #     prefix attached.
    private CONNECTION_FAILURE_PATTERNS = [
      "ssh: connect to host",         # connect refused/timed out/no route/network unreachable
      "Could not resolve hostname",   # ssh: Could not resolve hostname X ...
      "Permission denied (publickey", # auth never succeeded (ssh appends the method list)
      "kex_exchange_identification",  # banner exchange failed/reset
      "ssh_exchange_identification",
      "Host key verification failed",
      "Received disconnect from",         # ssh client's own line when the server drops the session (auth phase)
      "Too many authentication failures", # MaxAuthTries hit: the agent/keys offered before the right one
      "SSH command timed out",            # run_with_timeout's own hung-connection synthesis
      "SSH execution failed",             # exec's rescue path
      "SSH script execution failed",      # exec_script's rescue path
    ]

    # True when *exit_code*/*stderr*/*stdout* mean the SSH transport
    # itself failed - no command ever ran on the remote - as opposed to
    # a remote plugin crashing after a successful connection.
    #
    # The rule is ansible's own: ssh(1) reserves exit 255 for its own
    # failures, and ansible's ssh connection plugin books EVERY 255 as
    # AnsibleConnectionFailure (UNREACHABLE) apart from
    # NOT_SSH_ERROR_SIGNATURES (ssh.py's _handle_error). A remote plugin's
    # own exit status arrives through sshd (a normal nonzero exit or
    # 128+N), never as ssh's 255 (issue #1663).
    private def self.not_ssh_error_signature?(stdout : String, stderr : String) : Bool
      NOT_SSH_ERROR_SIGNATURES.any? { |signature| stdout.includes?(signature) || stderr.includes?(signature) }
    end

    def self.connection_level_failure?(exit_code : Int32, stderr : String, stdout : String = "") : Bool
      return false if exit_code == 0
      if exit_code == 255
        # The SSM transport composes its typed failures with an "SSM "
        # prefix. Configuration/document errors stay failed tasks even at
        # 255; other SSM texts are transport failures even when their
        # detail contains a word from the ssh exclusion list.
        return false if SsmUnreachableMsg.task_failure_text?(stderr)
        return true if SsmUnreachableMsg.unreachable_text?(stderr)
        return !not_ssh_error_signature?(stdout, stderr)
      end
      CONNECTION_FAILURE_PATTERNS.any? { |pattern| stderr.includes?(pattern) }
    end

    # Exception counterpart of #connection_level_failure? - an scp/rsync/
    # ssh failure surfaces as a raised "Failed to upload/download ..."
    # whose detail embeds ssh's own stderr, so the same pattern list
    # decides whether the exception means "the transport never got
    # there" (UNREACHABLE in Ansible) or something else that must
    # keep propagating (a missing local file, a staging-dir safety
    # refusal, an engine bug). Message-only, no exit code to gate on.
    def self.connection_level_exception?(ex : Exception) : Bool
      return ex.connection_failure? if ex.is_a?(TransferFailureError)
      return true if ex.is_a?(SshTransportFailureError)
      connection_level_exception_message?(ex.message.to_s)
    end

    private def self.connection_level_exception_message?(message : String) : Bool
      return false if SsmUnreachableMsg.task_failure_text?(message)
      SsmUnreachableMsg.unreachable_text?(message) ||
        CONNECTION_FAILURE_PATTERNS.any? { |pattern| message.includes?(pattern) } ||
        message.includes?("scp: Connection closed")
    end

    # ssh.py's own retry decision: a 255 exit whose streams carry no
    # NOT_SSH_ERRORS signature is the ssh command failing, which is exactly
    # what _handle_error turns into AnsibleConnectionFailure (and what
    # _ssh_retry then retries). A remote command's own 1..254 status, a 255
    # some other program explains, and a controller-side spawn error (raised,
    # never returned) are final on the first attempt in real ansible too.
    private def self.retriable_connection_failure?(exit_code : Int32, stderr : String, stdout : String) : Bool
      exit_code == 255 && !not_ssh_error_signature?(stdout, stderr)
    end

    # WHY: ansible-core's ssh plugin decorates every exec and file
    # transfer with _ssh_retry (plugins/connection/ssh.py), so one
    # operation makes `reconnection_retries + 1` attempts at the
    # transport, pausing 2**attempt - 1 seconds (capped at 30) and
    # narrating one `ssh_retry:` line at display.vv before dialling again
    # (issue #2880). Exceptions are deliberately not retried: krikri only
    # raises them for a controller-side spawn failure.
    private def self.with_ssh_retries(host : String, retries : Int32, ssh_cmd : Array(String), & : -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      total = ssh_retry_attempts(retries)
      attempt = 1
      loop do
        result = begin
          yield
        rescue ex : SshCommandNotExecutableError
          raise ex if attempt >= total
          pause = ssh_retry_pause(attempt - 1)
          narrate_ssh_retry_exception(host, attempt, ssh_cmd, pause, ex.retry_text)
          sleep(pause.seconds) if pause > 0
          attempt += 1
          next
        rescue ex : SSHControllerError
          raise ex if attempt >= total
          pause = ssh_retry_pause(attempt - 1)
          narrate_ssh_retry_exception(host, attempt, ssh_cmd, pause, ex.retry_text)
          sleep(pause.seconds) if pause > 0
          attempt += 1
          next
        end
        while attempt < total && retriable_connection_failure?(result[:exit_code], result[:stderr], result[:stdout])
          wait_before_ssh_retry(host, attempt, ssh_cmd)
          result = yield
          attempt += 1
        end
        return result
      end
    end

    private def self.ssh_retry_attempts(retries : Int32) : Int32
      retries < 0 ? 1 : retries + 1
    end

    private def self.wait_before_ssh_retry(host : String, attempt : Int32, ssh_cmd : Array(String)) : Nil
      pause = ssh_retry_pause(attempt - 1)
      narrate_ssh_retry(host, attempt, ssh_cmd, pause)
      sleep(pause.seconds) if pause > 0
    end

    # The retry count for one transport operation: the connection's resolved
    # option, else the env/ini layers a caller without a ConnectionSettings
    # still shares (real has no connection-less ssh path; this only covers
    # krikri's own bare calls, which have no task vars to read).
    private def self.retries_for(connection : ConnectionSettings?) : Int32
      connection.try(&.retries) || AnsibleConfig.ssh_retries || 0
    end

    # _ssh_retry's `pause = 2 ** attempt - 1`, capped at 30 seconds.
    private def self.ssh_retry_pause(attempt : Int32) : Int32
      pause = (1 << attempt) - 1
      pause > 30 ? 30 : pause
    end

    # _ssh_retry's narration, one line per retry, only at -vv (real's
    # display.vv with `host=`, which prefixes the line with `<host> `) and
    # worded exactly as real words it. A plugin process (bin/plugins/*)
    # never has RunOptions.verbosity set, so this can never pollute the JSON
    # result stream one writes to stdout.
    private def self.narrate_ssh_retry(host : String, attempt : Int32, ssh_cmd : Array(String), pause : Int32) : Nil
      return unless RunOptions.verbosity >= 2
      puts "<#{host}> ssh_retry: attempt: #{attempt}, ssh return code is 255. cmd (#{python_argv_repr(ssh_cmd)}...), pausing for #{pause} seconds"
    end

    # _ssh_retry's exception branch: it catches any AnsibleError (a spawn
    # failure, a controller-side ssh error) and retries it like a 255,
    # narrating the exception's str() at -vv.
    private def self.narrate_ssh_retry_exception(host : String, attempt : Int32, ssh_cmd : Array(String), pause : Int32, detail : String) : Nil
      return unless RunOptions.verbosity >= 2
      puts "<#{host}> ssh_retry: attempt: #{attempt}, caught exception(#{detail}) from cmd (#{python_argv_repr(ssh_cmd)}...), pausing for #{pause} seconds"
    end

    # The argv as real's `"%s..." % to_text(list_of_bytes)` renders it: a
    # Python list repr of bytes literals, plus the ellipsis its caller
    # appends. Only backslash and quote escaping is modelled - the rest of
    # bytes.__repr__ (\xNN for non-printables) cannot arise from an argv
    # krikri builds itself.
    private def self.python_argv_repr(argv : Array(String)) : String
      String.build do |repr|
        repr << '['
        argv.each_with_index do |arg, index|
          repr << ", " if index > 0
          repr << "b'" << arg.gsub('\\', "\\\\").gsub('\'', "\\'") << '\''
        end
        repr << ']'
      end
    end

    # Real's ActionBase wraps every low-level remote command as
    # `<executable> -c <shlex.quote(command)>` using the connection's shell
    # executable (C.DEFAULT_EXECUTABLE = /bin/sh unless
    # ansible_shell_executable overrides it - issue #3048).
    def self.wrap_remote_command(command : String, shell_executable : String? = nil) : String
      executable = shell_executable || ShellTypeSetting.default_executable
      "#{executable} -c #{shell_quote(command)}"
    end

    private def self.resolved_shell_executable(connection : ConnectionSettings?, shell_executable : String?) : String
      shell_executable || connection.try(&.shell_executable) || ShellTypeSetting.default_executable
    end

    # Shared spawn-failure classification for #exec and #exec_script: an
    # un-spawnable ssh binary is ansible's FAILED-task controller error
    # (issue #1683); other spawn failures synthesize 255, or raise
    # SpawnError when the caller asked.
    private def self.spawn_failure_result(ssh_cmd : Array(String), ex : Exception, spawned : Bool, raise_spawn_errors : Bool, message_prefix : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      if !spawned && ex.is_a?(File::Error)
        raise SshCommandNotExecutableError.from_spawn_failure(ssh_cmd[0], ex)
      end
      if raise_spawn_errors && !spawned
        raise SpawnError.new("Failed to spawn process: #{ex.message}")
      end
      {
        exit_code: 255,
        stdout:    "",
        stderr:    "#{message_prefix}: #{ex.message}",
      }
    end

    # Execute command on remote host
    # *port* nil means "let ssh resolve it" (no -p flag; ~/.ssh/config and
    # /etc/ssh/ssh_config apply) - only an explicit port overrides.
    def self.exec(
      host : String,
      user : String,
      command : String,
      port : Int32? = nil,
      timeout : Int32 = DEFAULT_EXEC_TIMEOUT_SECONDS,
      identity_file : String? = nil,
      extra_args : Array(String) = [] of String,
      fresh_connection : Bool = false,
      raise_spawn_errors : Bool = false,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
      shell_executable : String? = nil,
      wrap_command : Bool = true,
      caller_args : Array(String) = [] of String,
    ) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      if conn = connection
        if conn.ssm?
          @@stats["commands_executed"] += 1
          return SsmTransport.exec(conn, command, timeout)
        end
      end

      init
      @@stats["commands_executed"] += 1

      # Build SSH command with ControlMaster for connection pooling
      password = password_for(host, user, port)
      # `ControlPath=none` is OpenSSH's own "multiplexing disabled" spelling:
      # this invocation never attaches to (nor creates) a pooled master, so
      # it makes a real end-to-end connection attempt of its own. The task-end
      # tmpdir cleanup exec uses this - a ride-along on a pooled master whose
      # remote end died mid-task would answer from the stale local pipe and
      # mask exactly the host death it exists to detect (issue #400).
      control_path = fresh_connection ? "none" : get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection), connection)

      # Pass the command through the configured shell executable so the
      # remote side interprets operators like ||, &&, |, > exactly as
      # real's `_low_level_execute_command` does; the default /bin/sh
      # (not /bin/bash) is ansible's own DEFAULT_EXECUTABLE (issue #3048).
      # raw passes executable=False to that helper, so it skips the wrap
      # and lets the remote login shell run the command (issue #3054); its
      # explicit `executable:` was already wrapped by execute_raw_direct.
      shell = resolved_shell_executable(connection, shell_executable)
      wrapped_command = wrap_command ? wrap_remote_command(command, shell) : command

      host_key_setting = host_key_checking_for(host, user, port, connection)
      ssh_cmd = ssh_argv(control_path, identity_file, port, connection_option_user(user, connection), host, [wrapped_command], password, extra_options: extra_args, ssh_executable: ssh_executable, host_key_checking: host_key_setting, caller_args: caller_args, timeout: connection.try(&.timeout), ssh_args: connection.try(&.ssh_args))

      # One transport attempt. Real's retry decorator re-runs the whole
      # command, so each attempt starts from empty output buffers rather
      # than appending to the failed one's.
      run_once = -> {
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        # False until Process.new succeeds - see LocalExecutor.exec's twin
        # comment for the spawn-vs-ran distinction (#704).
        spawned = false
        stdin_pty : {IO::FileDescriptor, IO::FileDescriptor}? = nil
        begin
          if ENV["KRIKRI_TEST_FORCE_SPAWN_FAILURE"]?
            raise IO::Error.new("simulated spawn failure (KRIKRI_TEST_FORCE_SPAWN_FAILURE)")
          end
          stdin_pty = open_stdin_pty
          process = spawn_ssh_command(ssh_cmd, password, stdout, stderr, stdin_pty)
          spawned = true

          run_with_timeout(process, timeout) do |proc|
            status = proc.wait
            {
              exit_code: signal_safe_exit_code(status),
              stdout:    stdout.to_s,
              stderr:    stderr.to_s,
            }
          end
        rescue ex
          spawn_failure_result(ssh_cmd, ex, spawned, raise_spawn_errors, "SSH execution failed")
        ensure
          close_stdin_pty(stdin_pty)
        end
      }
      retries = retries_for(connection)
      result = TimingProfile.measure("transport.ssh_exec", "transport") do
        with_ssh_retries(host, retries, ssh_cmd, &run_once)
      end
      if err = controller_error_for(result, password, host_key_setting)
        raise err
      end
      result
    end

    # Ansible's ssh plugin gives ssh a local pty on stdin for every command
    # that does not pipeline data (ssh.py opens pty.openpty() and passes
    # stdin=slave). With -tt OpenSSH copies that local pty's termios into the
    # remote pty request; with a pipe or closed stdin isatty(0) is false and
    # ssh sends an empty mode list, so sshd resets the remote pty to speed 0
    # with OPOST/ONLCR/ECHO/ICANON/ISIG all off (issue #2983). Returns nil
    # when no pty can be allocated, falling back to the pipe like ansible.
    private def self.open_stdin_pty : {IO::FileDescriptor, IO::FileDescriptor}?
      master_fd = 0
      slave_fd = 0
      ret = LibSshStdinPty.openpty(
        pointerof(master_fd), pointerof(slave_fd),
        Pointer(LibC::Char).null, Pointer(Void).null, Pointer(Void).null)
      return nil if ret != 0
      master = IO::FileDescriptor.new(master_fd)
      slave = IO::FileDescriptor.new(slave_fd)
      master.close_on_exec = true
      slave.close_on_exec = true
      {master, slave}
    end

    private def self.close_stdin_pty(pty : {IO::FileDescriptor, IO::FileDescriptor}?) : Nil
      return unless pty
      pty[1].close unless pty[1].closed?
      pty[0].close unless pty[0].closed?
    end

    private def self.spawn_ssh_command(ssh_cmd : Array(String), password : String?,
                                       stdout : IO, stderr : IO,
                                       stdin_pty : {IO::FileDescriptor, IO::FileDescriptor}?) : Process
      env = sshpass_env(password)
      process = TimingProfile.measure("transport.ssh_spawn", "transport.spawn") do
        if pty = stdin_pty
          Process.new(
            ssh_cmd[0],
            ssh_cmd[1..],
            env: env,
            input: pty[1],
            output: stdout,
            error: stderr
          )
        else
          Process.new(
            ssh_cmd[0],
            ssh_cmd[1..],
            env: env,
            output: stdout,
            error: stderr
          )
        end
      end
      # The child owns a dup'd copy of the slave now; the parent's copy only
      # has to go so its finalizer cannot close the fd under the session.
      stdin_pty.try { |pty| pty[1].close unless pty[1].closed? }
      process
    end

    # Runs *script* on the remote host via `ssh ... <shell> -s`, piped over
    # that single invocation's own stdin - used by TaskExecutor's batch
    # path (batching, on by default; --no-batching disables it) to run
    # several plugin invocations
    # in one SSH round trip. Deliberately separate from `exec`: `exec`
    # wraps a command through `<shell> -c <string>`, which has no stdin of
    # its own to carry a whole script through; this uses `<shell> -s`
    # (reads its script from stdin) specifically so the caller can hand
    # over a multi-step script without needing to escape it into a
    # single command-line string. The shell is ansible_shell_executable
    # like real's low-level commands, defaulting to /bin/sh (issue #3048).
    def self.exec_script(
      host : String,
      user : String,
      script : String,
      port : Int32? = nil,
      timeout : Int32 = DEFAULT_EXEC_TIMEOUT_SECONDS,
      identity_file : String? = nil,
      extra_args : Array(String) = [] of String,
      raise_spawn_errors : Bool = false,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
      shell_executable : String? = nil,
    ) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      if conn = connection
        if conn.ssm?
          @@stats["commands_executed"] += 1
          return SsmTransport.exec_script(conn, script, timeout)
        end
      end

      init
      @@stats["commands_executed"] += 1

      password = password_for(host, user, port)
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection), connection)

      shell = resolved_shell_executable(connection, shell_executable)
      host_key_setting = host_key_checking_for(host, user, port, connection)
      ssh_cmd = ssh_argv(control_path, identity_file, port, connection_option_user(user, connection), host, [shell, "-s"], password, extra_options: extra_args, ssh_executable: ssh_executable, host_key_checking: host_key_setting, timeout: connection.try(&.timeout), ssh_args: connection.try(&.ssh_args))

      # One transport attempt; each retry gets a fresh pair of buffers and
      # re-feeds the script over its own stdin, exactly like real's retried
      # exec_command (which builds a new Popen per attempt).
      run_once = -> {
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        # False until Process.new succeeds - see LocalExecutor.exec's twin
        # comment for the spawn-vs-ran distinction (#704).
        spawned = false
        begin
          if ENV["KRIKRI_TEST_FORCE_SPAWN_FAILURE"]?
            raise IO::Error.new("simulated spawn failure (KRIKRI_TEST_FORCE_SPAWN_FAILURE)")
          end
          process = TimingProfile.measure("transport.ssh_spawn", "transport.spawn") do
            Process.new(
              ssh_cmd[0],
              ssh_cmd[1..],
              env: sshpass_env(password),
              input: Process::Redirect::Pipe,
              output: stdout,
              error: stderr
            )
          end
          spawned = true

          run_with_timeout(process, timeout) do |proc|
            # A dead endpoint's ssh can exit before reading its script
            # (ansible_ssh_executable stubs that fail the dial, or a
            # transport dying on connect), which closes the pipe under
            # this write and raises EPIPE. That is not the command's
            # outcome: ssh's own stderr and exit status are, and they are
            # read below as usual. Losing that race reported "SSH
            # execution failed: write ... Broken pipe" instead of ssh's
            # own error, intermittently depending on scheduling (issue
            # #1705; the same race py_module's args write hit in #1188).
            begin
              proc.input.print(script)
            rescue IO::Error
            ensure
              proc.input.close rescue nil
            end

            status = proc.wait
            {
              exit_code: signal_safe_exit_code(status),
              stdout:    stdout.to_s,
              stderr:    stderr.to_s,
            }
          end
        rescue ex
          spawn_failure_result(ssh_cmd, ex, spawned, raise_spawn_errors, "SSH script execution failed")
        end
      }
      retries = retries_for(connection)
      result = TimingProfile.measure("transport.ssh_script", "transport") do
        with_ssh_retries(host, retries, ssh_cmd, &run_once)
      end
      if err = controller_error_for(result, password, host_key_setting)
        raise err
      end
      result
    end

    # Persistent remote executor's controller half: keeps ONE
    # `ssh ... -- <fat-plugin> --daemon` Process alive per daemon key and
    # speaks the length-prefixed protocol plugin_daemon.cr implements on
    # the remote end directly over its stdin/stdout pipes - subsequent
    # calls are a write+read on an already-open pipe, no new process on
    # either side.
    #
    # Deliberately opt-in (only when PluginManager.daemon_enabled? is
    # true) and used by both solo and batched remote plugin dispatch; see
    # PluginManager.daemon_eligible? for exclusions. Safety rests on one
    # fiber per daemon key (one fiber per played host, plus daemon_scope
    # for delegate_to:), so a given daemon is never touched by two fibers
    # at once.
    #
    # Keyed on (host, user, port, become_user, connection signature): a
    # daemon runs as one fixed user, so become tasks get their own daemon
    # (`sudo -H -n -u <become_user> -- <binary> --daemon`); nil in the
    # become slot is the no-become daemon.
    alias DaemonKey = {String, String, Int32?, String?, String}

    @@daemon_processes = Hash(DaemonKey, Process).new

    # Consecutive daemon failures per key: a daemon that cannot start at
    # all (sudo password refused, requiretty, etc.) would otherwise cost
    # a wasted ssh spawn on every task. After MAX_DAEMON_FAILURES in a row
    # the key stops being tried; any success resets it, so a daemon killed
    # by a reboot is lazily respawned afterwards.
    @@daemon_failures = Hash(DaemonKey, Int32).new(0)
    MAX_DAEMON_FAILURES        =  3
    SUDO_PROBE_TIMEOUT_SECONDS = 60

    # Whether a daemon for this key is worth attempting at all. Public
    # so PluginManager can skip the attempt before building a request,
    # rather than learning about it from a raised exception.
    def self.daemon_unavailable?(host : String, user : String, port : Int32?, become_user : String?, sig : String = "", daemon_scope : String? = nil) : Bool
      @@daemon_failures[{host, user, port, become_user, daemon_key_sig(sig, daemon_scope)}] >= MAX_DAEMON_FAILURES
    end

    # A daemon is one resident process serving exactly one fiber's requests
    # (see @@daemon_processes' one-fiber-per-host argument). A
    # `delegate_to:` task breaks that: every delegating host runs on its
    # own fiber but all of them connect to the same delegate, so keying the
    # daemon by the delegate alone would hand them one pipe - and a daemon
    # serves one request at a time, so those tasks would run one after
    # another where ansible runs them in parallel. Folding the delegating
    # host into the connection signature gives each of those fibers its own
    # connection and daemon, which is also what ansible does (one
    # connection per host).
    def self.daemon_key_sig(sig : String, daemon_scope : String?) : String
      return sig unless daemon_scope
      digest = OpenSSL::Digest.new("SHA256")
      digest.update("#{sig}\0#{daemon_scope}")
      digest.final.hexstring[0, 16]
    end

    # Spec seams: install/remove a Process as the cached daemon for a
    # key, so #daemon_send's dispatch-vs-response-lost classification can
    # be tested against a LOCAL fake daemon process with no SSH in the
    # loop (a fresh spawn would dial a real host).
    def self.seed_daemon_process_for_spec(host : String, user : String, port : Int32?, become_user : String?, process : Process, sig : String = "") : Nil
      @@daemon_processes[{host, user, port, become_user, sig}] = process
    end

    def self.clear_daemon_for_spec(host : String, user : String, port : Int32?, become_user : String?, sig : String = "") : Nil
      kill_daemon(host, user, port, become_user, sig)
      @@daemon_failures.delete({host, user, port, become_user, sig})
    end

    # Drops the failure stamps of EVERY daemon key on one connection (all
    # become_user variants share the ssh session and target-side plugin
    # staging dir). Used when the "daemon cannot start" belief turns out
    # stale after missing-binary recovery re-uploaded the binary (issue
    # #1158). Does not kill a running daemon, which serves from its own
    # already-loaded binary.
    def self.clear_daemon_failures(host : String, user : String, port : Int32?, sig : String = "") : Nil
      @@daemon_failures.reject! do |key, _|
        key[0] == host && key[1] == user && key[2] == port && key[4] == sig
      end
    end

    # Raised when a daemon request WAS sent (the frame was fully written
    # into the pipe) but no usable response came back - a timeout waiting
    # for the response, a truncated/malformed frame, an unparseable one.
    # In that state the module may already have run inside the daemon, so
    # the caller must NOT re-execute it over a fallback transport: a
    # non-idempotent module (a bare command:, an append, an email) would
    # apply twice. See PluginManager#execute_remote_plugin_transport,
    # which turns this into a failed-task result instead of its usual
    # fall-through to the one-shot path - or, when #transport_lost? is
    # set (the pipe itself died or timed out on a cached daemon), into an
    # UNREACHABLE result, which is how Ansible classifies a connection
    # that dies while its module runs.
    class DaemonDispatchUnknownError < Exception
      # True when the response was lost because the pipe/transport itself
      # died or timed out on an already-cached daemon (EOF on the read, a
      # hung read hitting the wall-clock timeout). Real Ansible books a
      # connection that dies while its module runs as UNREACHABLE - the
      # host is dropped from the play and the run exits 4 - not as a
      # failed (ignorable) task. False for a daemon that answered with
      # unusable bytes (framing garbage): there the transport is alive,
      # the module ran and produced garbage, which stays a failed task.
      getter? transport_lost : Bool

      def initialize(message : String? = nil, cause : Exception? = nil, @transport_lost : Bool = false)
        super(message, cause)
      end
    end

    # The daemon noticed its shell startup files changed since it was
    # spawned (a task copied /root/.bashrc, issue #3045) and stopped before
    # running the next step. The daemon has been killed; callers fall back
    # to a fresh SSH connection, whose login shell sources the current files.
    class DaemonEnvStaleError < Exception
      getter completed : Hash(Int32, JSON::Any)
      getter resume_index : Int32

      def initialize(@completed : Hash(Int32, JSON::Any) = Hash(Int32, JSON::Any).new, @resume_index : Int32 = 0)
        super("daemon shell startup files changed; reopening the shell")
      end
    end

    # Raised when the transport itself failed before any remote command
    # could run, with ssh's own stderr as the message. Ansible books such
    # a failure UNREACHABLE carrying exactly that stderr
    # ("Failed to connect to the host via ssh: <stderr>" from its ssh
    # plugin's _handle_error), so callers that discover it before the
    # usual exec/upload arbitration (a failed daemon spawn, the staging
    # listing's first round trip) raise this instead of letting a later
    # dial's message stand in for it - issue #1697, where a follow-up
    # dial over the dead master's control socket masked the real
    # "Connection refused" with "Shared connection ... closed."
    class SshTransportFailureError < Exception
    end

    # A remote-side upload-staging command (mkdir/cat of the staging
    # round trip) exited nonzero. The host is reachable and the command
    # itself failed, so this is not an SSH transport error.
    #
    # Two message shapes travel in this error:
    # - krikri's OWN staging command failed (the two #initialize overloads
    #   below): ansible's tmpdir-creation shape quoting the command (or the
    #   command's own detail) and its exit status, keeping the remote
    #   command's detail for actionable causes such as a full disk.
    # - ansible's _make_tmp_path probe failed (the #ansible_tmpdir_failure
    #   factory): ansible-core 2.21.6 ActionBase._make_tmp_path's own output
    #   for that command, VERBATIM - its rc==5 / rc==255-over-ssh / ENOSPC
    #   branches and the stdout/stderr appends are ansible's words and are
    #   never re-wrapped in the tmpdir-creation shape (issue #3856).
    class RemoteStagingFailureError < Exception
      PREFIX = "Failed to create temporary directory. "
      ADVICE = "In some cases, you may have been able to authenticate and did not have permissions on the target directory. Consider changing the remote tmp path in ansible.cfg to a path rooted in \"/tmp\", for more error information use -vvv."

      # The default-branch wording ansible's _make_tmp_path composes for a
      # tmpdir-creation command that exited nonzero without a more specific
      # branch matching: the command verbatim plus its exit status.
      def self.default_wording(command : String, exit_code : Int32) : String
        "#{PREFIX}#{ADVICE} Failed command was: #{command}, exited with result #{exit_code}"
      end

      # ansible-core 2.21.6 ActionBase._make_tmp_path's error handling for a
      # failed tmpdir-creation command, byte for byte (issue #3856): the
      # rc==5 ("Authentication failure."), rc==255-over-ssh ("SSH
      # encountered an unknown error...") and ENOSPC (the remote stderr
      # verbatim) branches, in that order, then the default tmpdir-creation
      # wording, then the ", stdout output:" append (any nonempty stdout)
      # and the verbosity>3 ", stderr output:" append. *ssh_transport* is
      # ansible's `self._connection.transport in ('ssh',)` gate on the
      # rc==255 branch; *verbosity* is `display.verbosity`.
      def self.ansible_tmpdir_output(command : String, exit_code : Int32, stdout : String, stderr : String, ssh_transport : Bool, verbosity : Int32) : String
        output =
          if exit_code == 5
            "Authentication failure."
          elsif exit_code == 255 && ssh_transport
            if verbosity > 3
              "SSH encountered an unknown error. The output was:\n#{stdout}#{stderr}"
            else
              "SSH encountered an unknown error during the connection. " \
              "We recommend you re-run the command using -vvvv, which will enable SSH debugging output to help diagnose the issue"
            end
          elsif stderr.includes?("No space left on device")
            stderr
          else
            default_wording(command, exit_code)
          end
        output += ", stdout output: #{stdout}" unless stdout.empty?
        output += ", stderr output: #{stderr}" if verbosity > 3 && !stderr.empty?
        output
      end

      # The error the upload path's tmpdir probe raises for a failed
      # command: ansible's _make_tmp_path output, verbatim (see
      # #ansible_tmpdir_output for the branch order and appends).
      def self.ansible_tmpdir_failure(command : String, exit_code : Int32, stdout : String, stderr : String, ssh_transport : Bool, verbosity : Int32) : RemoteStagingFailureError
        new(ansible_tmpdir_output(command, exit_code, stdout, stderr, ssh_transport, verbosity), :verbatim)
      end

      # Recognizes every message shape this error carries, so the display
      # and loop paths embed it raw under "Task failed: " with no ssh lead
      # (the #3725 wording choice) instead of wrapping a transport lead
      # around ansible's own words. The ENOSPC branch's message is the
      # remote stderr verbatim - arbitrary text - so it is matched by the
      # phrase that selected the branch; a transport error that happened to
      # carry that phrase in its own stderr is not a shape this error
      # produces, and the string-only seam accepts that false match.
      def self.staging_failure_text?(detail : String) : Bool
        text = detail.strip
        text.starts_with?(PREFIX) ||
          text.starts_with?("Authentication failure.") ||
          text.starts_with?("SSH encountered an unknown error") ||
          text.includes?("No space left on device")
      end

      def initialize(command : String, exit_code : Int32)
        super(self.class.default_wording(command, exit_code))
      end

      def initialize(detail : String)
        super("#{PREFIX}#{ADVICE} Failed command was: #{detail}, exited with result 1")
      end

      # ansible's _make_tmp_path output, verbatim (the #ansible_tmpdir_failure
      # factory): the *verbatim* marker keeps this signature distinct from
      # #initialize(detail : String), which wraps a krikri staging detail in
      # the tmpdir-creation shape instead of using the message as-is.
      def initialize(message : String, verbatim : Symbol)
        super(message)
      end
    end

    # A plugin/file transfer's own failure (scp exited nonzero, or was
    # killed by a signal). ansible-core's ssh.py _file_transport_command
    # raises AnsibleConnectionFailure only for exit 255 and an
    # AnsibleError("failed to transfer file to <in> <out>:\n<stdout>\n<stderr>")
    # for any other status, which fails the task; treating every transfer
    # failure as UNREACHABLE dropped the host from the play instead of
    # letting ignore_errors/rescue/following tasks work (issue #3595).
    class TransferFailureError < Exception
      getter exit_code : Int32
      getter stdout : String
      getter stderr : String
      getter in_path : String
      getter out_path : String
      getter method : String

      def initialize(@in_path : String, @out_path : String, @stdout : String, @stderr : String, @exit_code : Int32, @method : String)
        super(build_message)
      end

      def connection_failure? : Bool
        @exit_code == 255
      end

      # The failed task's msg: ansible's executor wraps a raised
      # AnsibleError in "Task failed: " (its ssh.py raises "failed to
      # transfer file to <in> <out>:\n<stdout>\n<stderr>").
      def task_failure_msg : String
        "Task failed: #{message}"
      end

      private def build_message : String
        if connection_failure?
          "Failed to connect to the host via #{@method}: #{@stderr}".rstrip
        else
          "failed to transfer file to #{@in_path} #{@out_path}:\n#{@stdout}\n#{@stderr}".rstrip
        end
      end
    end

    # Raised by #run_io_with_timeout when a daemon pipe operation exceeds
    # its wall-clock budget.
    class DaemonRequestTimeoutError < Exception
    end

    # Sends one request and returns the plugin's own JSON result,
    # unwrapped - the daemon's response IS the plugin's output.
    #
    # Failure classification is split by how far the request got, because
    # the caller's fallback re-EXECUTES the module:
    # - spawn/write failures mean the frame never went out in full, so
    #   nothing dispatched and the exception propagates raw (a stale
    #   daemon fails once as a broken pipe, then lazily respawns).
    # - a lost/unusable RESPONSE after a successful write raises
    #   DaemonDispatchUnknownError, since the module may already have run.
    # *term* rides into the daemon spawn's environment; it is per-run and
    # not part of the daemon key.
    def self.daemon_send(
      host : String,
      user : String,
      port : Int32?,
      remote_binary_path : String,
      module_name : String,
      config : JSON::Any,
      identity_file : String? = nil,
      timeout : Int32 = DEFAULT_EXEC_TIMEOUT_SECONDS,
      become_user : String? = nil,
      become_password : String? = nil,
      extra_args : Array(String) = [] of String,
      daemon_scope : String? = nil,
      ssh_executable : String? = nil,
      term : String? = nil,
      connection : ConnectionSettings? = nil,
      shell_executable : String? = nil,
    ) : JSON::Any
      init
      key = {host, user, port, become_user, daemon_key_sig(connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable), daemon_scope)}
      process = @@daemon_processes[key]? ||
                spawn_daemon(host, user, port, remote_binary_path, identity_file, become_user, become_password, extra_args, key[4], ssh_executable, term, connection, shell_executable)

      request = {"module" => module_name, "config" => config}.to_json

      response = TimingProfile.measure("transport.daemon_send", "transport") do
        begin
          run_io_with_timeout(timeout) do
            write_daemon_frame(process.input, request)
            ""
          end
        rescue ex
          @@daemon_failures[key] += 1
          kill_daemon(host, user, port, become_user, key[4])
          raise ex
        end

        begin
          run_io_with_timeout(timeout) { read_daemon_frame(process.output) }
        rescue ex
          @@daemon_failures[key] += 1
          kill_daemon(host, user, port, become_user, key[4])
          raise DaemonDispatchUnknownError.new("daemon request for '#{module_name}' was sent but its response was lost (#{ex.class.name}: #{ex.message})", ex,
            transport_lost: daemon_response_loss_is_transport?(ex))
        end
      end

      @@daemon_failures.delete(key)

      parsed = begin
        BigJson.parse(response, escape_user_strings: true)
      rescue ex
        @@daemon_failures[key] += 1
        kill_daemon(host, user, port, become_user, key[4])
        # A response DID arrive and frame cleanly; only its content is
        # unusable. Whatever produced it already ran - never re-execute.
        raise DaemonDispatchUnknownError.new("daemon response for '#{module_name}' was not valid JSON (#{ex.message})", ex)
      end
      if parsed["__krikri_env_stale"]?.try(&.as_bool?)
        kill_daemon(host, user, port, become_user, key[4])
        raise DaemonEnvStaleError.new
      end
      parsed
    end

    # A lost daemon response is a TRANSPORT death when the pipe itself
    # gave nothing usable because it went away - EOF (the ssh process
    # behind the daemon exited: connection dropped, host rebooted, sshd
    # killed) - or when the read hit the wall-clock timeout ("host likely
    # unreachable"). A daemon that answered with garbage frames ("daemon
    # frame too large") did NOT lose the transport - it produced unusable
    # output while alive, which stays a failed task, not an unreachable
    # host.
    private def self.daemon_response_loss_is_transport?(ex : Exception) : Bool
      ex.is_a?(IO::Error) || ex.is_a?(DaemonRequestTimeoutError)
    end

    # Sends a whole batch of steps as ONE daemon request, with the same
    # connection/framing and failure split as #daemon_send: a request that
    # never went out raises raw (the caller may safely re-send the group
    # as a script), while a lost or unparseable response after a
    # successful write raises DaemonDispatchUnknownError.
    #
    # Returns plugin results keyed by step index; an ABSENT index never
    # ran (the daemon stopped at an earlier failing step). Every step must
    # agree on become_user, which selects the resident daemon - see
    # TaskExecutor#run_batch_steps.
    def self.daemon_send_batch(
      host : String,
      user : String,
      port : Int32?,
      remote_binary_path : String,
      steps : Array(NamedTuple(module_name: String, config: JSON::Any, ignore_errors: Bool)),
      identity_file : String? = nil,
      timeout : Int32 = DEFAULT_EXEC_TIMEOUT_SECONDS,
      become_user : String? = nil,
      become_password : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      term : String? = nil,
      connection : ConnectionSettings? = nil,
      shell_executable : String? = nil,
    ) : Hash(Int32, JSON::Any)
      init
      key = {host, user, port, become_user, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable)}
      # Set by the inner rescues below when they have already stamped
      # this failure; the outer rescue must not count it again (#3448).
      failure_stamped = false
      begin
        process = @@daemon_processes[key]? ||
                  spawn_daemon(host, user, port, remote_binary_path, identity_file, become_user, become_password, extra_args, key[4], ssh_executable, term, connection, shell_executable)

        payload = steps.map do |step|
          {
            "module"        => JSON::Any.new(step[:module_name]),
            "config"        => step[:config],
            "ignore_errors" => JSON::Any.new(step[:ignore_errors]),
          }
        end
        request = {"batch" => payload}.to_json

        response = TimingProfile.measure("transport.daemon_batch", "transport") do
          begin
            run_io_with_timeout(timeout) { write_daemon_frame(process.input, request) }
          rescue ex
            @@daemon_failures[key] += 1
            failure_stamped = true
            kill_daemon(host, user, port, become_user, key[4])
            raise ex
          end

          begin
            run_io_with_timeout(timeout) { read_daemon_frame(process.output) }
          rescue ex
            @@daemon_failures[key] += 1
            failure_stamped = true
            kill_daemon(host, user, port, become_user, key[4])
            raise DaemonDispatchUnknownError.new("daemon batch request (#{steps.size} step(s)) was sent but its response was lost (#{ex.class.name}: #{ex.message})", ex,
              transport_lost: daemon_response_loss_is_transport?(ex))
          end
        end

        @@daemon_failures.delete(key)

        parsed = begin
          BigJson.parse(response, escape_user_strings: true)
        rescue ex
          @@daemon_failures[key] += 1
          failure_stamped = true
          kill_daemon(host, user, port, become_user, key[4])
          raise DaemonDispatchUnknownError.new("daemon batch response was not valid JSON (#{ex.message})", ex)
        end
        results = Hash(Int32, JSON::Any).new
        if raw_results = parsed["results"]?.try(&.as_h?)
          raw_results.each do |index, value|
            results[index.to_i] = value
          end
        end
        if parsed["__krikri_env_stale"]?.try(&.as_bool?)
          kill_daemon(host, user, port, become_user, key[4])
          resume = parsed["__krikri_env_resume"]?.try(&.as_i?) || 0
          raise DaemonEnvStaleError.new(results, resume)
        end
        results
      rescue ex : DaemonEnvStaleError
        raise ex
      rescue ex
        @@daemon_failures[key] += 1 unless failure_stamped
        kill_daemon(host, user, port, become_user, key[4])
        raise ex
      end
    end

    # *become_user* non-nil spawns the daemon under `sudo -H -n -u <user>
    # --` (matching PluginManager.remote_plugin_target - issue #536).
    #
    # With *become_password* set, the framed stdin protocol must stay
    # clean: if sudo never prompts (NOPASSWD), prepending the password
    # would desynchronize every frame. Probe once with a throwaway
    # `sudo -n ... true` over the same connection: success keeps `sudo -n`,
    # otherwise spawn `sudo -S -p ''` and write the password line before
    # any frame.
    #
    # WHY: this dial mirrors real ansible's exec_command and makes the
    # same 1 + reconnection_retries attempts (issue #2880).
    private def self.spawn_daemon(host : String, user : String, port : Int32?, remote_binary_path : String, identity_file : String?, become_user : String? = nil, become_password : String? = nil, extra_args : Array(String) = [] of String, sig : String = "", ssh_executable : String? = nil, term : String? = nil, connection : ConnectionSettings? = nil, shell_executable : String? = nil) : Process
      control_path = get_control_path(host, user, port, sig, connection_option_user(user, connection), connection)
      password = password_for(host, user, port)
      shell = resolved_shell_executable(connection, shell_executable)

      sudo_needs_password = false
      if become_user && become_password
        probe = exec(
          host, user,
          "sudo -n -u #{shell_quote(become_user)} -- true",
          port,
          timeout: SUDO_PROBE_TIMEOUT_SECONDS,
          identity_file: identity_file,
          extra_args: extra_args,
          ssh_executable: ssh_executable,
          connection: connection,
          shell_executable: shell
        )
        sudo_needs_password = probe[:exit_code] != 0
      end

      ssh_cmd = ssh_argv(control_path, identity_file, port, connection_option_user(user, connection), host,
        [daemon_remote_command(remote_binary_path, become_user, sudo_needs_password, term, shell)], password, extra_options: extra_args, ssh_executable: ssh_executable,
        host_key_checking: host_key_checking_for(host, user, port, connection), timeout: connection.try(&.timeout), ssh_args: connection.try(&.ssh_args))

      retries = retries_for(connection)
      total = ssh_retry_attempts(retries)
      tries = 1
      loop do
        begin
          return spawn_daemon_process(host, user, port, ssh_cmd, password, control_path, become_user, become_password, sudo_needs_password, sig)
        rescue ex : SshTransportFailureError
          raise ex if tries >= total
          wait_before_ssh_retry(host, tries, ssh_cmd)
          tries += 1
        end
      end
    end

    # One daemon dial attempt, from spawn through the handshake. A transport
    # failure raises SshTransportFailureError so #spawn_daemon can retry it;
    # every other failure falls back to the one-shot path.
    private def self.spawn_daemon_process(host : String, user : String, port : Int32?, ssh_cmd : Array(String), password : String?, control_path : String, become_user : String?, become_password : String?, sudo_needs_password : Bool, sig : String) : Process
      process = TimingProfile.measure("transport.daemon_spawn", "transport.spawn") do
        Process.new(
          ssh_cmd[0],
          ssh_cmd[1..],
          env: sshpass_env(password),
          input: Process::Redirect::Pipe,
          output: Process::Redirect::Pipe,
          error: Process::Redirect::Pipe
        )
      end
      # A resident daemon's stderr is never shown, but a daemon that
      # never comes up fails at the SSH transport, and Ansible's
      # unreachable msg is the failing dial's own stderr (issue #1697).
      # Drain it into a bounded buffer for the process's whole life: a
      # pipe nobody reads would fill and block a chatty ssh, and closing
      # it (the previous `error: Close`) is what lost the real error.
      daemon_stderr = IO::Memory.new
      daemon_stderr_drained = Channel(Nil).new(1)
      spawn do
        begin
          drain_daemon_stderr(process.error, daemon_stderr)
        rescue
        ensure
          daemon_stderr_drained.send(nil) rescue nil
        end
      end
      if sudo_needs_password && become_password
        process.input.print(become_password)
        process.input.print('\n')
        process.input.flush
      end
      # Ansible never waits on a resident process, so there is no equivalent
      # of this check there. Without it a plugin binary that lacks the
      # --daemon entry point would be cached and then block the first request
      # on stdin until the full request timeout. A failure here is recorded
      # as MAX_DAEMON_FAILURES so the next calls skip the daemon for this key
      # and pay for at most one handshake per run.
      begin
        PluginDaemon.await_ready(process.output)
      rescue ex
        terminate_daemon_process(process)
        @@daemon_failures[{host, user, port, become_user, sig}] = MAX_DAEMON_FAILURES
        # The daemon's ssh died before the handshake: when its stderr is
        # a transport failure, report THAT (Ansible's own unreachable
        # detail) and drop the failed master's socket so a fallback did
        # not mask the real error with "Shared connection ... closed."
        # (issue #1697). Any other handshake failure (a missing plugin
        # binary, a failed sudo) falls back to the one-shot path.
        stderr_text = collected_daemon_stderr(daemon_stderr_drained, daemon_stderr)
        if !stderr_text.empty? && connection_level_exception_message?(stderr_text)
          File.delete(control_path) if File.exists?(control_path)
          raise SshTransportFailureError.new(stderr_text)
        end
        raise ex
      end
      @@daemon_processes[{host, user, port, become_user, sig}] = process
      process
    end

    # How much of a resident daemon's stderr to keep: ssh's own failure
    # messages are a few lines, so this only bounds a remote process that
    # writes unboundedly into a channel nobody displays.
    DAEMON_STDERR_CAPTURE_LIMIT = 64 * 1024

    private def self.drain_daemon_stderr(io : IO, capture : IO::Memory) : Nil
      buffer = Bytes.new(4096)
      loop do
        read = io.read(buffer)
        break if read <= 0
        remaining = DAEMON_STDERR_CAPTURE_LIMIT - capture.size
        next if remaining <= 0
        capture.write(buffer[0, Math.min(read, remaining)])
      end
    end

    # Waits (briefly) for the drained pipe to close after the daemon
    # process was terminated, then returns what it collected. The wait
    # matters: ssh writes its connect failure just before exiting, and
    # the drain fiber may not have been scheduled yet when the handshake
    # read sees EOF.
    private def self.collected_daemon_stderr(drained : Channel(Nil), capture : IO::Memory) : String
      begin
        select
        when drained.receive
        when timeout(2.seconds)
        end
      rescue
      end
      String.new(capture.to_slice).strip
    end

    # become_user is interpolated into a shell command line here, same
    # as the one-shot path's own target string - it is expected to have
    # already passed `PluginManager.valid_become_user?` at the call
    # site, which is where that allow-list is enforced for both paths.
    # Quoting here is defense in depth: if the allow-list is ever
    # relaxed or bypassed, the shell still sees one argument, not
    # injected command text.
    #
    # *sudo_needs_password* is the probe result from #spawn_daemon (and
    # deliberately NOT the password itself - a password must never land
    # in this string, which travels as an argv element of the local ssh
    # process AND of the remote shell's own `bash -c`). With it set,
    # sudo runs `sudo -H -S -p ''` (read the password from stdin, empty
    # prompt so nothing is written to the daemon channel's stderr) and
    # #spawn_daemon has already put the password line on the stdin pipe
    # ahead of the frames. Public as a spec seam: the -n/-S command
    # construction is pinned directly in the unit tests.
    #
    # *term* is the controller's TERM, forwarded into the daemon's own
    # environment so the module processes it serves see it. Ansible's ssh
    # connection runs every module exec under `ssh -tt` (use_tty defaults
    # to true; only a pipelined module payload, which carries in_data,
    # skips it), so the remote module inherits the controller's TERM -
    # become and non-become alike. A script that colours its output via
    # tput, or gates its colour codes on `$TERM != dumb`, emits ANSI
    # codes there and plain text without TERM (issues #606, #1564).
    # Callers pass nil under pipelining, where ansible's module process
    # keeps the target's own TERM.
    def self.daemon_remote_command(remote_binary_path : String, become_user : String?, sudo_needs_password : Bool = false, term : String? = nil, shell_executable : String? = nil) : String
      term_prefix = term && !term.empty? ? "TERM=#{shell_quote(term)} " : ""
      # Issue #1747: RHEL-family bash builds (SSH_SOURCE_BASHRC) source
      # ~/.bashrc - and through /etc/bashrc every /etc/profile.d script -
      # for an sshd-invoked `bash -c`, so that shell already exports PS1
      # by the time it launches us. Ansible's module process never sees
      # PS1 (its command runs through `/bin/sh -c`, and bash-as-sh drops
      # PS1 for non-interactive children). A resident daemon exec'd
      # straight from this shell would hand PS1 to every task it serves,
      # so drop it here, before the plugin starts.
      ps1_prefix = "unset PS1; "
      # Issue #3048: real launches every remote command through the
      # configured shell executable (default /bin/sh), not a login
      # bash; wrap the daemon launch the same way.
      inner = if become_user
                # -H (set HOME to the become user's) is part of ansible's
                # sudo become plugin's own defaults - without it the daemon
                # keeps HOME=/root and ~/.ansible/tmp resolves wrong (#629).
                flags = sudo_needs_password ? "-H -S -p ''" : "-H -n"
                "#{ps1_prefix}#{term_prefix}sudo #{flags} -u #{shell_quote(become_user)} -- #{shell_quote(remote_binary_path)} --daemon"
              else
                "#{ps1_prefix}#{term_prefix}#{shell_quote(remote_binary_path)} --daemon"
              end
      wrap_remote_command(inner, shell_executable)
    end

    private def self.write_daemon_frame(io : IO, payload : String) : Nil
      bytes = payload.to_slice
      io.write_bytes(bytes.size.to_u32, IO::ByteFormat::BigEndian)
      io.write(bytes)
      io.flush
    end

    # A frame larger than this is corrupt/hostile input (e.g. a MITM'd or
    # compromised daemon sending a garbage length prefix) - refuse to
    # allocate for it rather than OOM'ing the controller on a 4 GiB
    # Bytes.new. Real payloads (plugin result JSON) are nowhere near this.
    MAX_DAEMON_FRAME_BYTES = 256_u64 * 1024 * 1024

    private def self.read_daemon_frame(io : IO) : String
      length = io.read_bytes(UInt32, IO::ByteFormat::BigEndian)
      raise "daemon frame too large (#{length} bytes)" if length.to_u64 > MAX_DAEMON_FRAME_BYTES
      bytes = Bytes.new(length)
      io.read_fully(bytes)
      String.new(bytes)
    end

    # Bounds a blocking local pipe op (a daemon request) to a wall-clock
    # timeout on a separate fiber - the same need as #run_with_timeout
    # (SSH keepalives do not see a blocked local pipe), generalized over
    # the return type. A daemon Process must outlive this call, so a
    # timeout raises and lets the caller's #kill_daemon tear it down.
    private def self.run_io_with_timeout(timeout_seconds : Int32, &block : -> T) : T forall T
      result_channel = Channel(T).new(1)
      error_channel = Channel(Exception).new(1)

      spawn do
        begin
          result_channel.send(block.call)
        rescue ex
          error_channel.send(ex)
        end
      end

      select
      when result = result_channel.receive
        result
      when ex = error_channel.receive
        raise ex
      when timeout(timeout_seconds.seconds)
        raise DaemonRequestTimeoutError.new("daemon request timed out after #{timeout_seconds}s (host likely unreachable)")
      end
    end

    # Best-effort, no grace period - used from #daemon_send's own
    # rescue, where something has already gone wrong and the priority is
    # dropping the stale connection so the NEXT call spawns a fresh one,
    # not waiting around for a clean exit that may never come.
    private def self.kill_daemon(host : String, user : String, port : Int32?, become_user : String? = nil, sig : String = "") : Nil
      process = @@daemon_processes.delete({host, user, port, become_user, sig})
      return unless process

      terminate_daemon_process(process)
    end

    # Shared by #kill_daemon and the handshake failure in #spawn_daemon, the
    # latter of which runs before the process is registered anywhere.
    private def self.terminate_daemon_process(process : Process) : Nil
      begin
        process.input.close
      rescue
      end
      begin
        process.terminate(graceful: false) unless process.terminated?
      rescue
      end
    end

    # meta: reset_connection - drops this host's persistent connection
    # state so the next task opens fresh connections. Two layers exist
    # here: the resident plugin daemons (one ssh process per
    # host/user/port/become_user) and ssh's own ControlMaster socket
    # underneath them. Both are dropped for every key matching the host;
    # the `ssh -O exit` is best-effort (no master socket = no-op).
    def self.reset_connection(host_name : String) : Nil
      SsmRegistry.reset(host_name)

      matching = @@daemon_processes.keys.select { |(host, _, _, _, _)| host == host_name }
      matching.each do |key|
        kill_daemon(*key)
      end
      # Every ControlMaster ever opened for this host - including the
      # daemon keys just dropped and the one-shot sockets no daemon key
      # tracks. A master established under one option set must not survive
      # a meta: reset_connection for tasks that connect differently.
      @@control_paths.select { |(key_host, _, _), _| key_host == host_name }.each do |(host, user, _port), paths|
        paths.each do |control_path|
          exit_control_master(control_path, user, host)
        end
      end
    end

    private def self.exit_control_master(control_path : String, user : String, host : String) : Nil
      Process.run("ssh", ["-O", "exit", "-o", "ControlPath=#{control_path}", "#{user}@#{host}"],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    end

    # Graceful shutdown for every still-open daemon connection, called
    # once at the end of a run. Closes each daemon's stdin (it sees EOF
    # and exits cleanly via plugin_daemon.cr) and returns without waiting
    # for the ssh clients to exit.
    def self.close_all_daemons : Nil
      SsmRegistry.close_all

      processes = @@daemon_processes.values
      @@daemon_processes.clear
      return if processes.empty?

      processes.each do |process|
        begin
          process.input.close
        rescue
        end
      end

      # Do NOT wait for the ssh clients to exit. Each daemon saw EOF on
      # stdin and shuts itself down; the clients exit once the remote side
      # closes the channel, and there is nothing left to read back. Their
      # stdout/stderr are pipes owned here, not our stdio, so they cannot
      # hold up a caller capturing our output.
    end

    # Upload file to remote host via SCP
    def self.upload(
      host : String,
      user : String,
      local_path : String,
      remote_path : String,
      port : Int32? = nil,
      mode : Int32? = 0o644,
      identity_file : String? = nil,
      recursive : Bool = false,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
    )
      if conn = connection
        if conn.ssm?
          @@stats["files_uploaded"] += 1
          SsmTransport.upload(conn, local_path, remote_path, mode, recursive)
          return
        end
      end

      init
      @@stats["files_uploaded"] += 1

      unless recursive ? Dir.exists?(local_path) : File.exists?(local_path)
        raise "Local file not found: #{local_path}"
      end

      password = password_for(host, user, port)
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection), connection)
      host_key_setting = host_key_checking_for(host, user, port, connection)
      scp_extra = connection.try(&.scp_extra_options) || extra_args

      # Use scp with ControlMaster to reuse SSH connection
      scp_cmd = scp_argv(control_path, identity_file, port, connection_option_user(user, connection), host,
        [local_path, scp_remote_target(host, remote_path)], recursive: recursive, connect_timeout: true, password: password, extra_options: scp_extra, ssh_executable: ssh_executable,
        host_key_checking: host_key_setting, scp_executable: connection.try(&.scp_executable), timeout: connection.try(&.timeout), ssh_args: connection.try(&.ssh_args))

      # Real's put_file rides the same _ssh_retry wrapper as its execs, so a
      # refused dial is retried here too (issue #2880).
      scp_transfer(scp_cmd, password, "transport.scp_upload", local_path, remote_path, ssh_executable, host, connection, host_key_setting)

      # Set permissions if different from default. Pass `mode: nil` to
      # suppress this entirely when the caller is uploading a batch of
      # files and can fold one chmod into a round trip it already makes -
      # otherwise this costs an extra round trip *per file*.
      if mode && mode != 0o644
        exec(host, user, "chmod #{mode.to_s(8)} #{Shell.single_quote(remote_path)}", port, identity_file: identity_file, extra_args: extra_args, ssh_executable: ssh_executable, connection: connection)
      end
    end

    # Download file from remote host via SCP
    def self.download(
      host : String,
      user : String,
      remote_path : String,
      local_path : String,
      port : Int32? = nil,
      identity_file : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
      gzip : Bool = false,
    )
      if conn = connection
        if conn.ssm?
          @@stats["files_downloaded"] += 1
          SsmTransport.download(conn, remote_path, local_path, gzip: gzip)
          return
        end
      end

      init
      @@stats["files_downloaded"] += 1

      password = password_for(host, user, port)
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection), connection)
      host_key_setting = host_key_checking_for(host, user, port, connection)
      scp_extra = connection.try(&.scp_extra_options) || extra_args

      # Use scp with ControlMaster to reuse SSH connection
      scp_cmd = scp_argv(control_path, identity_file, port, connection_option_user(user, connection), host,
        [scp_remote_target(host, remote_path), local_path], recursive: false, connect_timeout: false, password: password, extra_options: scp_extra, ssh_executable: ssh_executable,
        host_key_checking: host_key_setting, scp_executable: connection.try(&.scp_executable), timeout: connection.try(&.timeout), ssh_args: connection.try(&.ssh_args))

      # Same _ssh_retry wrapper real puts around fetch_file (issue #2880).
      scp_transfer(scp_cmd, password, "transport.scp_download", remote_path, local_path, ssh_executable, host, connection, host_key_setting)
    end

    # One scp attempt at the transfer (upload or download), from spawn to
    # exit status. The retry loop around it lives in #with_ssh_retries.
    private def self.run_scp_once(scp_cmd : Array(String), password : String?, profile_name : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      out_io = IO::Memory.new
      err_io = IO::Memory.new
      status = TimingProfile.measure(profile_name, "transport") do
        Process.run(
          scp_cmd[0],
          scp_cmd[1..],
          env: sshpass_env(password),
          output: out_io,
          error: err_io
        )
      end
      # Python's Popen.returncode: a normally-exited child's status, or the
      # negative signal number. ssh.py's _handle_error treats only 255 as
      # the ssh transport failing (and logs 1..254); a negative return code
      # is neither, so a signal-killed scp is a transfer failure, not an
      # unreachable host (issue #3594).
      exit_code = if status.normal_exit?
                    status.exit_code
                  elsif signal = status.exit_signal?
                    -signal.to_i
                  else
                    255
                  end
      {exit_code: exit_code, stdout: out_io.to_s, stderr: err_io.to_s}
    end

    # Runs one scp operation under real's _ssh_retry wrapper and raises
    # its transfer failure (issue #3595).
    private def self.scp_transfer(scp_cmd : Array(String), password : String?, profile_name : String,
                                  in_path : String, out_path : String, ssh_executable : String?, host : String,
                                  connection : ConnectionSettings?, host_key_setting : Bool? = nil) : Nil
      result = with_ssh_retries(host, retries_for(connection), scp_cmd) do
        run_scp_once(scp_cmd, password, profile_name)
      end
      if err = controller_error_for(result, password, host_key_setting)
        raise err
      end
      raise_transfer_failure(in_path, out_path, result, ssh_executable) unless result[:exit_code] == 0
    end

    # ansible's ssh.py wraps every scp host in square brackets (IPv4 and
    # hostnames too, IPv6 needs it) and shell-quotes the remote path.
    # Public as a spec seam.
    def self.scp_remote_target(host : String, path : String) : String
      "[#{host}]:#{Shell.quote_arg(path)}"
    end

    # Raises the failure for a nonzero scp transfer, turning a relayed
    # child-ssh exec failure into the controller-error type ansible uses
    # (issue #1683) and otherwise classifying it by real's ssh.py rule:
    # exit 255 is a connection failure (UNREACHABLE), any other nonzero or
    # negative status is a transfer failure that fails the task (issue
    # #3595).
    private def self.raise_transfer_failure(in_path : String, out_path : String, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), ssh_executable : String?) : Nil
      detail = (result[:stderr] + result[:stdout]).strip
      if transfer_ssh_spawn_failure?(detail, ssh_executable)
        raise SshCommandNotExecutableError.from_transfer_report(ssh_executable || "ssh")
      end
      raise TransferFailureError.new(in_path, out_path, result[:stdout], result[:stderr], result[:exit_code], "scp")
    end

    # The child ssh a transfer spawns (scp's `-S` binary, else scp's own
    # default) dies before any protocol runs when the ssh command line
    # itself cannot be executed, and scp relays the exec failure as
    # "<path>: <strerror>" on the first stderr line. True when *detail*
    # carries that shape for *ssh_executable* - the one failure ansible
    # books as a controller error instead of a connection failure
    # (issue #1683). The line must be EXACTLY "<exe>: <spawn strerror>":
    # a child ssh that RAN and failed at connect relays its own stderr
    # through scp, and those lines also start with "ssh: " ("ssh: connect
    # to host ...: Connection refused") but never end in a bare
    # exec-errno string.
    private def self.transfer_ssh_spawn_failure?(detail : String, ssh_executable : String?) : Bool
      exe = ssh_executable || "ssh"
      first_line = detail.lines.first?
      return false unless first_line
      prefix = "#{exe}: "
      return false unless first_line.starts_with?(prefix)
      SshCommandNotExecutableError.spawn_errno_string?(first_line[prefix.size..])
    end

    # Memoized per (host, user, port, options signature, remote user) - the
    # sha1 digest and path never change for the same key, and every transport
    # call on a host would otherwise recompute them.
    @@control_path_cache = Hash({String, String, Int32?, String, String?, String, String?}, String).new

    # Every ControlPath ever opened per (host, user, port), so the
    # connection-teardown path (reset_connection) can
    # reach masters they have no daemon key for - a one-shot exec's
    # master would otherwise outlive its task and get silently reused
    # by a later task whose connection options differ.
    @@control_paths = Hash({String, String, Int32?}, Set(String)).new

    # The connection-options fingerprint a ControlMaster socket (and a
    # resident daemon, which owns one) is keyed on: identity file, ssh
    # extra args, whether a password is in play, the ssh binary itself
    # (ansible_ssh_executable), and the transport options the inventory
    # cannot see - `[ssh_connection] ssh_args` (or ANSIBLE_SSH_ARGS) and
    # the CLI's --ssh-common-args/--ssh-extra-args. Two runs connecting
    # to the same (host, user, port) with different options must not share
    # one authenticated master (issue #1543).
    def self.connection_sig(identity_file : String?, extra_args : Array(String), password : String?, ssh_executable : String? = nil) : String
      scoped_extra = connection_scope_args(extra_args)
      scoped_global = connection_scope_args(configured_ssh_args)
      return "" if identity_file.nil? && scoped_extra.empty? && password.nil? && ssh_executable.nil? && scoped_global.empty?
      digest = OpenSSL::Digest.new("SHA256")
      digest.update("#{identity_file}\0#{scoped_extra.join('\u{1}')}\0#{password ? "1" : "0"}\0#{ssh_executable}\0#{scoped_global.join('\u{1}')}")
      digest.final.hexstring[0, 16]
    end

    # Pseudo-tty flags are per-session, not connection options: ansible's ssh
    # plugin creates its ControlPath from host/port/user and appends `-tt`
    # only to the per-exec argv, so raw reuses the master gather_facts opened
    # instead of dialing a new one whose first-contact known_hosts warning
    # leaks into raw's stderr (issue #2984).
    private def self.connection_scope_args(args : Array(String)) : Array(String)
      args.reject { |arg| arg == "-T" || arg.matches?(/\A-t+\z/) }
    end

    # ansible's ssh.py ControlPath: `~/.ansible/cp/<sha1(host-port-user)[:10]>`
    # where a nil port or remote user formats as Python's "None". *user*
    # stays the real identity for bookkeeping; *identity_user* is the
    # connection's remote_user option for the hash.
    private def self.get_control_path(host : String, user : String, port : Int32?, sig : String, identity_user : String?, connection : ConnectionSettings? = nil) : String
      configured_dir = connection.try(&.control_path_dir)
      dir = configured_dir ? resolve_control_dir(configured_dir) : @@control_path_dir
      configured_path = connection.try(&.control_path)
      cache_key = {host, user, port, sig, identity_user, dir, configured_path}
      @@control_path_cache.fetch(cache_key) do
        init_control_dir(dir)
        control_path = if configured_path && !configured_path.empty?
                         # ansible's ssh.py formats control_path with
                         # `self.control_path % dict(directory=cpdir)`: only
                         # the %(directory)s placeholder is substituted.
                         configured_path.gsub("%(directory)s", dir)
                       else
                         pstring = "#{host}-#{port.nil? ? "None" : port.to_s}-#{identity_user.nil? ? "None" : identity_user}"
                         digest = OpenSSL::Digest.new("SHA1")
                         digest.update(pstring)
                         "#{dir}/#{digest.final.hexstring[0, 10]}"
                       end
        (@@control_paths[{host, user, port}] ||= Set(String).new).add(control_path)
        @@control_path_cache[cache_key] = control_path
      end
    end

    # ansible's ssh.py runs unfrackpath(control_path_dir): `~` and relative
    # paths resolve against the invocation directory.
    private def self.resolve_control_dir(value : String) : String
      expanded = expand_user_path(value)
      expanded.starts_with?('/') ? expanded : File.expand_path(expanded, AnsibleConfig.base_dir)
    end

    # StrictHostKeyChecking value for every ssh/rsync invocation in this
    # file - resolved per dial by #strict_host_key_args below. The
    # variable layer (ansible_host_key_checking /
    # ansible_ssh_host_key_checking, resolved by ConnectionSettings) is
    # registered here by every transport call carrying a resolved
    # ConnectionSettings so connection-less later calls for the same
    # triple (the daemon spawner) reuse it. Missing entry = no variable
    # set anywhere; env, ansible.cfg and the True default decide (issue
    # #1682).
    @@host_key_checkings = Hash({String, String, Int32?}, Bool?).new

    def self.register_host_key_checking(host : String, user : String, port : Int32?, value : Bool?) : Nil
      # An unset variable clears the entry: two inventory names can share
      # one address, and one's `false` must not disable checking for the other.
      if value.nil?
        @@host_key_checkings.delete({host, user, port})
      else
        @@host_key_checkings[{host, user, port}] = value
      end
    end

    # Spec seam - the registry is process-global, so tests clear it
    # between specs (the connection-password registry's own pattern).
    def self.clear_host_key_checkings_for_spec : Nil
      @@host_key_checkings.clear
    end

    # The per-host host_key_checking variable for one transport call: the
    # resolved connection's own value (registered for the triple), or
    # whatever a previous call for the same triple registered, else nil.
    private def self.host_key_checking_for(host : String, user : String, port : Int32?, connection : ConnectionSettings?) : Bool?
      if conn = connection
        register_host_key_checking(host, user, port, conn.host_key_checking)
        return conn.host_key_checking
      end
      @@host_key_checkings[{host, user, port}]?
    end

    # The `-o StrictHostKeyChecking=` argv pair, only present when host
    # key checking is DISABLED: ansible-core's ssh connection plugin adds
    # an option exclusively in that branch (`if
    # self.get_option('host_key_checking') is False: b_args = (b"-o",
    # b"StrictHostKeyChecking=no")`). When checking is enabled it adds
    # NOTHING, so ssh's own default (`ask`) governs - which
    # non-interactively refuses an unknown AND a changed host key ("Host
    # key verification failed", exit 255 -> UNREACHABLE) and writes
    # nothing to known_hosts (issue #1682).
    private def self.strict_host_key_args(host_setting : Bool?) : Array(String)
      if host_key_checking_disabled?(host_setting)
        ["-o", "StrictHostKeyChecking=no"]
      else
        [] of String
      end
    end

    # The full resolution behind #strict_host_key_args - ansible's
    # host_key_checking ladder, each layer only when the one above left
    # it unset: the per-host variable (nil = unset), then
    # ANSIBLE_SSH_HOST_KEY_CHECKING/ANSIBLE_HOST_KEY_CHECKING
    # (ConfigManager._loop_entries keeps the LAST listed env entry found,
    # so the ssh-spelled one outranks the plain one; an empty value is
    # unset, like ANSIBLE_DEPRECATION_WARNINGS's verified behavior), then
    # ansible.cfg ([ssh_connection] outranks [defaults] the same way),
    # then the True default - strict, like ansible.
    private def self.host_key_checking_disabled?(host_setting : Bool?) : Bool
      return !host_setting unless host_setting.nil?
      if raw = ENV["ANSIBLE_SSH_HOST_KEY_CHECKING"]?.presence || ENV["ANSIBLE_HOST_KEY_CHECKING"]?.presence
        return !AnsibleConfig.boolean(raw)
      end
      if (ini = AnsibleConfig.host_key_checking) != nil
        return !ini
      end
      false
    end

    private def self.expand_user_path(path : String) : String
      return path unless path == "~" || path.starts_with?("~/")
      home = ENV["HOME"]? || Path.home.to_s
      path == "~" ? home : File.join(home, path[2..])
    end

    # `-o IdentityFile="<path>"` args for ssh/scp when the inventory
    # specifies ansible_ssh_private_key_file - omitted entirely so ssh
    # falls back to its own default identities/agent, matching
    # Ansible/OpenSSH behavior when no key is given.
    private def self.identity_option(identity_file : String?) : Array(String)
      return [] of String unless identity_file
      ["-o", %(IdentityFile="#{expand_user_path(identity_file)}")]
    end

    private def self.port_option(port : Int32?) : Array(String)
      port ? ["-o", "Port=#{port}"] : [] of String
    end

    private def self.user_option(user : String?) : Array(String)
      return [] of String if user.nil? || user.empty?
      ["-o", %(User="#{user}")]
    end

    private def self.effective_ssh_args(override : String? = nil) : Array(String)
      configured = override.presence || AnsibleConfig.ssh_args
      if configured
        ConnectionSettings.split_ssh_args(configured)
      else
        ["-C", "-o", "ControlMaster=auto", "-o", "ControlPersist=60s"]
      end
    end

    # The ssh plugin's ConnectTimeout fallback when no connection-level
    # timeout was passed (unit tests / bare SSHManager calls).
    private def self.default_connect_timeout : Int32
      CliOptions.cli_timeout || AnsibleConfig.timeout || CliOptions.timeout
    end

    # ansible's ssh.py _bare_run controller-side errors: a configured
    # password plus host-key checking enabled can never verify the key, and
    # old ssh builds either reject ControlPersist or break the pipe. All
    # three raise AnsibleError -> a FAILED task, not UNREACHABLE.
    private def self.controller_error_for(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String),
                                          password : String?, host_key_setting : Bool?) : SSHControllerError?
      stderr = result[:stderr]
      if password && !host_key_checking_disabled?(host_key_setting) &&
         (stderr.includes?("Host key verification failed") || stderr.includes?("read_passphrase: can't open /dev/tty"))
        return SSHControllerError.new("Using a SSH password instead of a key is not possible because Host Key checking is enabled. Please add this host's fingerprint to your known_hosts file to manage this host.")
      end
      if result[:exit_code] != 0 &&
         (stderr.includes?("Bad configuration option: ControlPersist") || stderr.includes?("unknown configuration option: ControlPersist"))
        return SSHControllerError.new("using -c ssh on certain older ssh versions may not support ControlPersist, set ANSIBLE_SSH_ARGS=\"\" (or ssh_args in [ssh_connection] section of the config file) before running again")
      end
      if result[:exit_code] == 255 && stderr.includes?("mux_client_hello_exchange: write packet: Broken pipe")
        return SSHControllerError.new("Data could not be sent because of ControlPersist broken pipe: #{stderr}")
      end
      nil
    end

    # ansible ssh.py's _persistence_controls scan: an explicit
    # ControlPersist in ssh_args/common/extra args gets a matching
    # ControlPath unless one is already present.
    private def self.persistence_control_args(args : Array(String), control_path : String) : Array(String)
      controlpersist = false
      controlpath = false
      args.each do |arg|
        lower = arg.downcase
        if lower.includes?("controlpersist")
          controlpersist = true
        elsif lower.includes?("controlpath")
          controlpath = true
        end
      end
      (controlpersist && !controlpath) ? ["-o", %(ControlPath="#{control_path}")] : [] of String
    end

    private def self.connection_option_user(user : String, connection : ConnectionSettings?) : String?
      connection ? connection.explicit_user : user
    end

    # The ssh options that come from outside the inventory: the project's
    # `[ssh_connection] ssh_args` and the CLI's
    # --ssh-common-args/--ssh-extra-args. One definition because the
    # ControlMaster signature (see #connection_sig) must fingerprint
    # exactly the options the argv carries (issue #1543).
    private def self.configured_ssh_args : Array(String)
      ConnectionSettings.split_ssh_args(AnsibleConfig.ssh_args) + CliOptions.extra_ssh_args
    end

    # The argv behind #pty_request_term: `ssh -G` resolves the whole
    # config chain (system, per-user, and every -o) and prints it instead
    # of connecting, so the identity, port and extra options the real
    # connection would carry have to be present for the answer to be
    # that connection's. Public as a spec seam.
    def self.pty_request_term_argv(identity_file : String?, port : Int32?, user : String, host : String,
                                   extra_args : Array(String) = [] of String,
                                   ssh_executable : String? = nil) : Array(String)
      [ssh_executable || "ssh"] +
        (identity_file ? ["-i", identity_file] : [] of String) +
        (port ? ["-p", port.to_s] : [] of String) +
        extra_args + ["-G", "#{user}@#{host}"]
    end

    # The `SetEnv TERM=<value>` line of an `ssh -G` dump, or nil when the
    # controller's config sets none. Public as a spec seam.
    def self.parse_setenv_term(config : String) : String?
      config.each_line do |line|
        line = line.strip
        next unless line.starts_with?("setenv TERM=")
        value = line["setenv TERM=".size..]
        return value unless value.empty?
      end
      nil
    end

    @@pty_request_terms = Hash({String, String, String, Int32?, String?, String}, String?).new

    # The TERM real's `ssh -tt` puts into its pty request for this
    # connection, or nil when ssh would send its own TERM env (the
    # caller's fallback).
    #
    # ssh(1) fills the pty request's TERM from an effective `SetEnv TERM=`
    # in the ssh_config chain when set, else its own TERM env; asking ssh
    # itself (-G never connects) resolves that precedence without
    # re-implementing ssh_config.
    def self.pty_request_term(identity_file : String?, port : Int32?, user : String, host : String,
                              extra_args : Array(String) = [] of String,
                              ssh_executable : String? = nil) : String?
      key = {ssh_executable || "ssh", host, user, port, identity_file, extra_args.join("\u0000")}
      return @@pty_request_terms[key] if @@pty_request_terms.has_key?(key)

      output = IO::Memory.new
      begin
        Process.run(pty_request_term_argv(identity_file, port, user, host, extra_args, ssh_executable),
          input: Process::Redirect::Close,
          output: output,
          error: Process::Redirect::Close)
      rescue
        # No ssh at all (or a wrapper that refuses the query): the
        # caller's TERM env stands, exactly as before this existed.
        return @@pty_request_terms[key] = nil
      end
      @@pty_request_terms[key] = parse_setenv_term(output.to_s)
    end

    # The full argv every `ssh` invocation in this file spawns (exec,
    # exec_script and spawn_daemon all share the exact same option set) -
    # built in ansible-core ssh.py's _build_command order so a wrapper that
    # inspects or parses the command line sees the same options and shape.
    # *user* is ansible's remote_user option (nil when unset, omitting
    # `-o User=`); the target is the bare host. *caller_args* are ansible's
    # other_args (-tt) that follow NumberOfPasswordPrompts. *ssh_executable*
    # is the connection's `ansible_ssh_executable` (issue #1483): it
    # replaces the bare `ssh` argv[0]. Public as a spec seam.
    def self.ssh_argv(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      user : String?,
      host : String,
      remote_args : Array(String),
      password : String? = nil,
      extra_options : Array(String) = [] of String,
      ssh_executable : String? = nil,
      host_key_checking : Bool? = nil,
      caller_args : Array(String) = [] of String,
      timeout : Int32? = nil,
      ssh_args : String? = nil,
    ) : Array(String)
      args = sshpass_prefix(password) + [ssh_executable || "ssh"]
      args += effective_ssh_args(ssh_args)
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += user_option(user)
      args += ["-o", "ConnectTimeout=#{timeout || default_connect_timeout}"]
      args += CliOptions.extra_ssh_args + extra_options
      args += persistence_control_args(args, control_path)
      args += askpass_args
      args += caller_args
      args + [host] + remote_args
    end

    # Same extraction for the scp argv (upload and download share every
    # option; they differ only in the `-r` flag, the ConnectTimeout
    # option - download has never carried it - and their trailing path
    # pair, hence *recursive*/*connect_timeout*/*local_args*).
    # *ssh_executable* becomes scp's own `-S` argument: scp reaches the
    # target through a child ssh it picks itself, so naming it there is
    # what keeps a wrapper (the jump-host helper ansible_ssh_executable
    # exists for) in the transfer path - ansible lands in the same place
    # through its ssh-executable-based "piped" transfer fallback.
    # Public as a spec seam.
    def self.scp_argv(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      user : String?,
      host : String,
      local_args : Array(String),
      recursive : Bool = false,
      connect_timeout : Bool = true,
      password : String? = nil,
      extra_options : Array(String) = [] of String,
      ssh_executable : String? = nil,
      host_key_checking : Bool? = nil,
      scp_executable : String? = nil,
      timeout : Int32? = nil,
      ssh_args : String? = nil,
    ) : Array(String)
      args = sshpass_prefix(password) + [scp_executable || "scp"]
      # ansible's ssh.py runs the scp_executable binary (default scp) and
      # never passes ansible_ssh_executable to it. Keep the -S fallback
      # only when no explicit scp_executable was configured, preserving
      # krikri's wrapper routing for ansible_ssh_executable-only setups.
      args += (ssh_executable && scp_executable.nil? ? ["-S", ssh_executable] : [] of String)
      args += effective_ssh_args(ssh_args)
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += user_option(user)
      args += ["-o", "ConnectTimeout=#{timeout || default_connect_timeout}"] if connect_timeout
      args += CliOptions.extra_scp_args + extra_options
      args += persistence_control_args(args, control_path)
      args += askpass_args
      args += ["-r"] if recursive
      args + local_args
    end

    # Properly quote a string for shell execution - shared implementation
    # in ./shell.cr (was its own copy, drift risk for a security-relevant
    # primitive).
    private def self.shell_quote(str : String) : String
      Shell.single_quote(str)
    end
  end
end
