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
    # #daemon_send. Ansible has NO default command-duration limit
    # at all - a foreground task runs until it completes, however long
    # that takes (only `async:` tasks get an explicit max duration);
    # what actually detects a genuinely dead/unreachable host is the SSH
    # connection's own keepalive (ServerAliveInterval=60 x
    # ServerAliveCountMax=3 below, ~180s to a hard disconnect), which
    # this timeout duplicates and undercuts. Previously 300s (5 minutes)
    # - too short for entirely ordinary, legitimately slow real-world
    # tasks: found live re-benchmarking buluma.netdata (round 163
    # regression check) - its own installer genuinely compiles from
    # source and took a confirmed 1536s (~25.6 minutes) on the
    # ansible-playbook side; crystal's identical task was killed at
    # exactly 300s ("SSH command timed out... did not exit even after
    # being killed") despite the remote command still actively running
    # and eventually would have succeeded. The same 300s cap likely also
    # explains 2 earlier "flaky"-looking incidents this session
    # (robertdebock.luks, geerlingguy.java - both ordinary `dnf install`
    # calls that occasionally took a bit over 300s on a slow mirror/cold
    # host, not a genuine hang) that were chased down as one-off infra
    # flakiness via isolated re-tests rather than recognized as this
    # same root cause at the time. Raised to a generous but still-bounded
    # 1 hour - long enough for realistic compile-from-source/large-
    # package-install tasks, while the SSH keepalive above still catches
    # a truly dead connection in ~3 minutes regardless of this value.
    DEFAULT_EXEC_TIMEOUT_SECONDS = 3600

    # Control socket directory - STABLE across processes (no pid suffix),
    # with per-(user, host, port) socket names below it, mirroring
    # Ansible's own ssh.py connection plugin (a fixed ~/.ansible/cp dir,
    # one hashed socket per target). Cross-PROCESS master reuse is
    # Ansible behavior: a second `ansible-playbook` invocation minutes
    # after the first rides the first run's still-alive ControlPersist
    # master instead of dialing a fresh incoming TCP connection - which
    # is the ONLY thing that kept f500.ufw's warm rerun reachable (the
    # role leaves `ufw default deny incoming` + `ufw --force enable`
    # with no allow rules; any NEW incoming connection - krikri's warm
    # run included - times out, and Ansible's own warm rerun fails
    # identically once its master socket is moved away, verified live on
    # fresh Atlantic.net hosts). The per-process (pid-suffixed) layout
    # this replaced (0.9.770) traded that reuse away to fix a concurrent-
    # process mux race; the pid-scoped dir meant a new process could
    # never find a previous run's master even when one was alive, so
    # every krikri invocation dialed fresh. Socket names here are already
    # per-target (get_control_path), so concurrent processes on DIFFERENT
    # hosts never share a socket; concurrent clients on the SAME host's
    # mux socket are exactly what Ansible does and what the ssh mux
    # protocol itself is designed for.
    @@control_path_dir = File.join(ENV["HOME"]? || Path.home.to_s, ".ansible", "cp")

    # Read-only accessor for diagnostics/specs - the stable control-socket
    # directory itself carries no secrets, and the spec suite pins its
    # pid-independence (the exact property f500.ufw's warm-rerun lockout
    # hinged on).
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

    # Initialize - ensure control directory exists.
    # Called from exec/exec_script/upload/download/rsync_upload/
    # rsync_upload_batch, i.e. once per SSH operation, for a directory
    # that only ever needs creating once - so the Dir.exists? stat is
    # guarded by a flag rather than re-run every time.
    @@control_dir_ready = false

    def self.init : Nil
      return if @@control_dir_ready
      Dir.mkdir_p(@@control_path_dir) unless Dir.exists?(@@control_path_dir)
      # Control sockets live here; the directory must never be
      # group/world-readable (0700 also blocks another local user
      # pre-creating the dir before we do and hijacking the sockets).
      # Both this chmod and the ownership check below run even when the
      # directory ALREADY existed (the mkdir_p above is then a no-op) -
      # so a foreign-owned or world-readable pre-existing directory is
      # caught here, not bypassed: chmod by a non-owner fails loudly and
      # the owner check raises. There is no window where a pre-existing
      # wrong directory is used without being verified.
      File.chmod(@@control_path_dir, 0o700)
      # Close the mkdir->chmod window: verify the directory we now own is
      # actually OURS and not a foreign-owned dir planted (or left) at
      # this predictable path - same exit condition the batch dir's
      # parent check uses. Better to hard-fail than multiplex over
      # sockets a third party can read.
      if File.info(@@control_path_dir).owner_id.to_s != LibC.getuid.to_s
        raise "SSH control path dir #{@@control_path_dir} is not owned by the current user - refusing to use it"
      end
      @@control_dir_ready = true
    end

    # Get connection pool statistics
    def self.stats : Hash(String, Int32)
      @@stats
    end

    # --- connection password (sshpass) support ---------------------------
    #
    # `-k`/`--ask-pass`/`--connection-password-file` and an inventory
    # `ansible_password`/`ansible_ssh_pass` land as host vars; the entry
    # points register them here against the exact (host, user, port)
    # triple every ssh/scp/rsync call in this file is keyed on, so all of
    # them pick the password up without threading it through ~15 call
    # sites. The password itself is handed to sshpass ONLY through the
    # SSHPASS environment variable (`sshpass -e`) - never on argv, where
    # any local user's `ps` could read it.
    @@connection_passwords = Hash({String, String, Int32?}, String).new

    # sshpass presence, resolved once per process (same reasoning as
    # @@rsync_available - availability cannot change mid-run).
    @@sshpass_available : Bool? = nil

    def self.sshpass_available? : Bool
      cached = @@sshpass_available
      return cached unless cached.nil?

      # A PATH search, not a spawned `which`: this probe runs from the
      # synchronize action plugin, and a task whose PATH is minimal (the
      # role that found issue #1643 ran with no rsync at all) crashed the
      # whole playbook with File::NotFoundError when `which` itself was
      # missing. Presence on PATH is all the caller needs, and every
      # launch site resolves sshpass the same way.
      @@sshpass_available = !Process.find_executable("sshpass").nil?
    end

    # Spec seam - availability is a process-wide PATH answer, so tests
    # that need the "sshpass missing" path (or need it NOT to fire on a
    # machine that happens to lack sshpass) pin the result directly.
    def self.sshpass_available_for_spec=(available : Bool?)
      @@sshpass_available = available
    end

    # A registered connection password is delivered to ssh by one of two
    # mechanisms, mirroring ansible-core 2.19's connection plugin (whose
    # default password_mechanism is ssh_askpass): `sshpass -e` when the
    # sshpass program is installed, and OpenSSH's own SSH_ASKPASS
    # mechanism when it is not. Registration therefore never raises - a
    # password without sshpass is not an error (ansible-core succeeds in
    # exactly this situation), the askpass fallback covers it.
    def self.register_connection_password(host : String, user : String, port : Int32?, password : String?) : Nil
      return unless password
      @@connection_passwords[{host, user, port}] = password
    end

    # Resolves the connection password for one target. A nil password is
    # the only no-op (never erases a password registered elsewhere for
    # the same triple); a found password is delivered by whichever
    # mechanism the spawn sites pick - `sshpass -e` when sshpass is
    # available, the askpass env overlay otherwise (see #sshpass_prefix
    # and #sshpass_env).
    def self.password_for(host : String, user : String, port : Int32?) : String?
      @@connection_passwords[{host, user, port}]?
    end

    # Spec seam - the registry is process-global, so tests clear it
    # rather than leaking passwords (or the triple keys) between specs.
    def self.clear_connection_passwords_for_spec : Nil
      @@connection_passwords.clear
    end

    # argv prefix for ssh/scp when a password is set. With sshpass
    # installed the password travels only in SSHPASS (`sshpass -e` reads
    # it from its own environment) - never on argv, where any local
    # user's `ps` could read it. Without sshpass the argv stays
    # unwrapped and the askpass overlay in #sshpass_env carries the
    # password instead (also env-only).
    def self.sshpass_prefix(password : String?) : Array(String)
      return [] of String unless password
      sshpass_available? ? ["sshpass", "-e"] : [] of String
    end

    def self.sshpass_env(password : String?) : Hash(String, String)?
      password ? connection_password_env(password) : nil
    end

    # *password* is already narrowed to String by #sshpass_env's own nil
    # filter (kept as a separate method so a nil instantiation of
    # #sshpass_env never types the dead branch against String).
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
    # under its default password_mechanism=ssh_askpass (ssh.py's
    # `if password_mechanism == "ssh_askpass"` block), regardless of whether
    # a connection password is configured: bounding the password prompts to
    # one makes a wrong password fail fast instead of cycling through the
    # helper. Kept as a spec seam with the historical password argument.
    def self.askpass_args(_password : String? = nil) : Array(String)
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
    # environment - the same env-only channel `sshpass -e` uses, so the
    # password never lands on argv or in a world-readable file. Written
    # once per process (owner-executable only, staged through a private
    # temp name + atomic rename so concurrent ssh spawns never see a
    # half-written file) and removed at exit.
    @@askpass_helper : String? = nil
    @@askpass_cleanup_registered = false

    def self.askpass_helper_path : String
      cached = @@askpass_helper
      return cached if cached

      # A fresh, unpredictable, owner-only (0700) directory created with
      # mkdir (which fails if the name exists): the helper receives the
      # connection password in its environment, so another local user must
      # not be able to pre-create the path (a predictable /tmp name that is
      # skipped when it already exists would let them run their own script
      # with the password) or swap the file.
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

    # Runs *block* (given the just-spawned *process*) on a separate fiber
    # and bounds it to *timeout_seconds* wall-clock time - both `exec`
    # and `exec_script` accepted a `timeout:` parameter that was never
    # actually enforced anywhere, leaving every blocking Process call
    # (`#wait`, and for exec_script, the write of a potentially large
    # script into the process's own stdin pipe) able to hang forever
    # with no escape hatch at all. `-o ServerAliveInterval=`/
    # `ServerAliveCountMax=` only bound an *established* SSH session
    # going idle - they do nothing for a local pipe write blocking
    # because nothing is reading the other end (the remote host went
    # unreachable mid-handshake, before ssh itself even started
    # forwarding stdin), which is a local blocking syscall the SSH
    # protocol's own keepalive machinery never sees. Found running
    # konstruktoid-hardening's newly-batched (0.9.155) 411-item "Find
    # possible suid binaries" step: the whole krikri-playbook process
    # sat silent, producing no further output and no error, until an
    # *external* `timeout` wrapper eventually killed it - a real host/
    # network hang, not a task bug, and previously nothing inside
    # krikri-playbook itself could ever recover from it.
    #
    # On timeout, SIGKILLs the process and gives it a further 5s to
    # actually exit and report a status before giving up entirely (a
    # hard bound of its own, in case even the kill signal doesn't
    # unblock the fiber - e.g. if it's wedged in kernel-level uninter-
    # ruptible I/O, vanishingly rare but not impossible).
    #
    # Fiber lifecycle on the timeout path (audited, not assumed): the
    # SIGKILL guarantees the child dies, which unblocks the spawned
    # fiber's `#wait` (or errors its stdin pipe write with EPIPE), so
    # the fiber completes and its result lands in the capacity-1
    # channel - either received within the 5s grace (the killed
    # process's real exit status is then returned, e.g. 137) or, if
    # even that doesn't arrive in time, discarded when this method
    # returns and the channel is garbage. Either way the fiber
    # terminates on its own; nothing leaks permanently.
    #
    # Public (not private) so the timeout semantics can be spec'd
    # directly against a real local process - see
    # test/unit/ssh_manager_timeout_test.cr.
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
    # process - the run_with_timeout SIGKILL path is exactly that case,
    # so a killed child used to blow up the result block instead of
    # reporting a status. Map a signal death to the conventional
    # 128+signal value; anything else passes through unchanged.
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
    # The rule is ansible's own, not a list of wordings: ssh(1) reserves
    # exit 255 for its own failures, and ansible's ssh connection plugin
    # books EVERY 255 as AnsibleConnectionFailure (UNREACHABLE) apart
    # from the NOT_SSH_ERROR_SIGNATURES above
    # (plugins/connection/ssh.py's _handle_error). Matching only the
    # ssh messages this engine had seen instead left every other
    # silent-or-differently-worded death - a different ssh build's
    # ProxyCommand failure, "Connection to <host> closed by remote
    # host.", a server that vanishes without printing anything - booked
    # as a generic FAILED task with exit 2. Issue #1663 is the third
    # report of exactly that (macOS arm64 ssh wording vs this list's
    # Linux-observed shapes: ansible-playbook said UNREACHABLE with
    # recap unreachable=1, exit 4, this engine FAILED with failed=1,
    # exit 2), so stop growing the wording list: a 255 exit that no
    # other program explains IS the transport failing.
    #
    # A remote plugin's own exit status arrives THROUGH sshd (a normal
    # nonzero exit, or 128+N for a signal death), never as ssh's 255 -
    # the same collision ansible documents and accepts.
    def self.connection_level_failure?(exit_code : Int32, stderr : String, stdout : String = "") : Bool
      return false if exit_code == 0
      if exit_code == 255
        # The SSM transport composes its typed failures with an "SSM "
        # prefix; they are transport failures even when the detail text
        # happens to contain a word from the ssh exclusion list. A
        # configuration or document error is a failed task, not an
        # unreachable host, even though the transport reports it at 255.
        return false if SsmUnreachableMsg.task_failure_text?(stderr)
        return true if SsmUnreachableMsg.unreachable_text?(stderr)
        return !NOT_SSH_ERROR_SIGNATURES.any? { |signature| stdout.includes?(signature) || stderr.includes?(signature) }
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
      return true if ex.is_a?(SshTransportFailureError)
      message = ex.message.to_s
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
      exit_code == 255 &&
        !NOT_SSH_ERROR_SIGNATURES.any? { |signature| stdout.includes?(signature) || stderr.includes?(signature) }
    end

    # WHY: ansible-core's ssh plugin decorates every exec and file transfer
    # with _ssh_retry (plugins/connection/ssh.py), so one operation makes
    # `reconnection_retries + 1` attempts at the transport. A failed attempt
    # that real would retry pauses 2**attempt - 1 seconds (capped at 30) and
    # narrates one `ssh_retry:` line at display.vv before dialling again.
    # Without that, a flapping endpoint real survives with
    # `ansible_ssh_retries: 3` went UNREACHABLE here on the first refused
    # dial (issue #2880). Exceptions are deliberately not retried: krikri
    # only raises them for a controller-side spawn failure, which cannot
    # recover within a run (real burns its remaining attempts on it and
    # reports the identical failure).
    private def self.with_ssh_retries(host : String, retries : Int32, ssh_cmd : Array(String), & : -> NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      total = retries < 0 ? 1 : retries + 1
      attempt = 1
      result = yield
      while attempt < total && retriable_connection_failure?(result[:exit_code], result[:stderr], result[:stdout])
        pause = ssh_retry_pause(attempt - 1)
        narrate_ssh_retry(host, attempt, ssh_cmd, pause)
        sleep(pause.seconds) if pause > 0
        result = yield
        attempt += 1
      end
      result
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

    # Reset statistics
    def self.reset_stats : Nil
      @@stats.each_key do |key|
        @@stats[key] = 0
      end
    end

    # Real's ActionBase wraps every low-level remote command as
    # `<executable> -c <shlex.quote(command)>` using the connection's shell
    # executable (C.DEFAULT_EXECUTABLE = /bin/sh unless
    # ansible_shell_executable overrides it). Using /bin/sh rather than
    # the old hardcoded /bin/bash keeps the shell family real runs and
    # honors ansible_shell_executable (issue #3048).
    def self.wrap_remote_command(command : String, shell_executable : String? = nil) : String
      executable = shell_executable || ShellTypeSetting.default_executable
      "#{executable} -c #{shell_quote(command)}"
    end

    private def self.resolved_shell_executable(connection : ConnectionSettings?, shell_executable : String?) : String
      shell_executable || connection.try(&.shell_executable) || ShellTypeSetting.default_executable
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
      control_path = fresh_connection ? "none" : get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection))

      # Pass the command through the configured shell executable so the
      # remote side interprets operators like ||, &&, |, > exactly as
      # real's `_low_level_execute_command` does; the default /bin/sh
      # (not /bin/bash) is ansible's own DEFAULT_EXECUTABLE (issue #3048).
      # raw passes executable=False to that helper, so it skips the wrap
      # and lets the remote login shell run the command (issue #3054); its
      # explicit `executable:` was already wrapped by execute_raw_direct.
      shell = resolved_shell_executable(connection, shell_executable)
      wrapped_command = wrap_command ? wrap_remote_command(command, shell) : command

      ssh_cmd = ssh_argv(control_path, identity_file, port, connection_option_user(user, connection), host, [wrapped_command], password, extra_options: extra_args, ssh_executable: ssh_executable, host_key_checking: host_key_checking_for(host, user, port, connection), caller_args: caller_args)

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
          # The ssh process itself failed to exec (the binary named by
          # ansible_ssh_executable is missing/unspawnable): ansible's ssh
          # plugin reports that a CONTROLLER error - AnsibleError chained on
          # the Popen OSError - and the task FAILS, it never books a 255
          # connection failure (issue #1683). Pipe-setup and other
          # non-File::Error spawn failures keep the old 255 synthesis.
          if !spawned && ex.is_a?(File::Error)
            raise SshCommandNotExecutableError.from_spawn_failure(ssh_cmd[0], ex)
          end
          if raise_spawn_errors && !spawned
            raise SpawnError.new("Failed to spawn process: #{ex.message}")
          end
          {
            exit_code: 255,
            stdout:    "",
            stderr:    "SSH execution failed: #{ex.message}",
          }
        ensure
          close_stdin_pty(stdin_pty)
        end
      }
      retries = retries_for(connection)
      TimingProfile.measure("transport.ssh_exec", "transport") do
        with_ssh_retries(host, retries, ssh_cmd, &run_once)
      end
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
      process = TimingProfile.measure("transport.ssh_spawn", "transport.spawn") do
        if pty = stdin_pty
          Process.new(
            ssh_cmd[0],
            ssh_cmd[1..],
            env: sshpass_env(password),
            input: pty[1],
            output: stdout,
            error: stderr
          )
        else
          Process.new(
            ssh_cmd[0],
            ssh_cmd[1..],
            env: sshpass_env(password),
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
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection))

      shell = resolved_shell_executable(connection, shell_executable)
      ssh_cmd = ssh_argv(control_path, identity_file, port, connection_option_user(user, connection), host, [shell, "-s"], password, extra_options: extra_args, ssh_executable: ssh_executable, host_key_checking: host_key_checking_for(host, user, port, connection))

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
          # Same controller-error classification as #exec's rescue: an
          # un-spawnable ssh command line is ansible's FAILED-task
          # AnsibleError, never a 255 connection failure (issue #1683).
          if !spawned && ex.is_a?(File::Error)
            raise SshCommandNotExecutableError.from_spawn_failure(ssh_cmd[0], ex)
          end
          if raise_spawn_errors && !spawned
            raise SpawnError.new("Failed to spawn process: #{ex.message}")
          end
          {
            exit_code: 255,
            stdout:    "",
            stderr:    "SSH script execution failed: #{ex.message}",
          }
        end
      }
      retries = retries_for(connection)
      TimingProfile.measure("transport.ssh_script", "transport") do
        with_ssh_retries(host, retries, ssh_cmd, &run_once)
      end
    end

    # Perf items 1-3 (formerly
    # SUGGESTED_PERFORMANCE_IMPROVEMENTS.md item #15, a doc since
    # deleted) - the persistent
    # remote executor's controller half. `exec`/`exec_script` above pay
    # a fresh local `ssh` fork + remote process spawn on EVERY call,
    # multiplexed over the same ControlMaster TCP session but never
    # reusing the actual spawned processes. This instead keeps ONE
    # `ssh ... -- <fat-plugin> --daemon` `Process` alive per (host,
    # user, port) and speaks the length-prefixed protocol
    # `plugin_daemon.cr` implements on the remote end directly over that
    # process's own stdin/stdout pipes - every subsequent call is a
    # plain write+read on an already-open pipe, no new process on
    # either side.
    #
    # Deliberately opt-in (only reached when `PluginManager.
    # daemon_enabled?` is true) and only used for the SOLO, non-become
    # remote-dispatch path - see `PluginManager.daemon_eligible?`'s own
    # comment for exactly what's excluded and why. Keyed identically to
    # `@@control_path_cache` above, same one-fiber-per-host safety
    # argument `executor.cr`'s own `run_task_for_hosts_in_parallel`
    # comment already documents - a given host's daemon connection is
    # never touched by two fibers at once, so no correlation ID or lock
    # is needed on top of this Hash.
    # Perf item 1: keyed on the become_user
    # too, not just (host, user, port). A daemon is one resident process
    # running as one fixed user, so `become: true` tasks cannot share
    # the unprivileged host connection's daemon - but they can have
    # their own, spawned as `sudo -H -n -u <become_user> -- <binary>
    # --daemon`. A play mixing privileged and unprivileged tasks holds
    # two resident daemons per host, which is fine. `nil` in the last
    # slot is the no-become daemon.
    alias DaemonKey = {String, String, Int32?, String?, String}

    @@daemon_processes = Hash(DaemonKey, Process).new

    # Consecutive daemon failures per key. A daemon that cannot be
    # started at all - `sudo -n` refused because this host wants a
    # password, `requiretty` in sudoers, a NOPASSWD rule that covers
    # the one-shot command but not this one - would otherwise cost a
    # wasted ssh spawn on EVERY task for the rest of the run before
    # falling back, turning item 1 into a net slowdown on exactly the
    # hosts where it doesn't apply. After MAX_DAEMON_FAILURES in a row
    # the key stops being tried and every task for it takes the
    # per-task path directly.
    #
    # Consecutive, not cumulative, and reset by any success: a daemon
    # dying once because `ansible.builtin.reboot` killed the SSH
    # session mid-play must still be lazily respawned afterwards (see
    # #daemon_send's own comment - that is the whole reconnect story),
    # and a threshold of 3 leaves ample room for that while still
    # bounding a hard failure to three wasted attempts.
    @@daemon_failures = Hash(DaemonKey, Int32).new(0)
    MAX_DAEMON_FAILURES = 3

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

    # Drop the failure stamps of EVERY daemon key on one connection (all
    # become_user variants share the underlying ssh session and the same
    # target-side plugin staging dir, so one stamp on any of them is the
    # same "this connection's daemon cannot start" belief). Used when
    # that belief turns out to be STALE: issue #1158, where a /var/tmp
    # sweep on the target removed the plugin binaries, the daemon spawn
    # handshake failed on the missing binary and #spawn_daemon stamped
    # the key permanently unavailable, and the whole run then paid the
    # per-task ssh path for every remaining task - about 2x slower on a
    # real host - even after the missing-binary recovery had re-uploaded
    # the binary and the daemon would have started fine. PluginManager's
    # #drop_stale_plugin_beliefs calls this alongside dropping the stale
    # "the binary is there" records the same wrong belief produced.
    # Deliberately NOT #clear_daemon_for_spec: no resident daemon exists
    # to kill (the handshake that stamped the failure never produced
    # one), and a daemon that IS running serves from its own already-
    # loaded binary and must keep running.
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

    # Sends one request and returns the plugin's own JSON result,
    # unwrapped - unlike `exec`/`exec_script`, there is no exit-code-vs-
    # stdout arbitration to do here (that was a one-shot-process
    # concept; `interpret_remote_result` doesn't apply to a persistent
    # pipe), the daemon's response IS the plugin's real output.
    #
    # Failure classification is deliberately split by HOW FAR the request
    # got, because the caller's fallback re-EXECUTES the module:
    #
    # - spawn/write failures mean the frame never went out in full, so
    #   nothing dispatched and a fresh run cannot double-execute. The
    #   exception propagates raw (this is also the entire reconnect
    #   story: a stale daemon - e.g. after `ansible.builtin.reboot`
    #   killed the SSH session mid-play - fails exactly once as a broken
    #   pipe on the write, falls back safely for that one task, and a
    #   fresh daemon gets lazily spawned next time). A daemon that never
    #   came up at all (refused connection, missing remote binary,
    #   failed sudo) raises out of #spawn_daemon's handshake check and
    #   lands in this same class.
    # - a lost/unusable RESPONSE after a successful write raises
    #   DaemonDispatchUnknownError, whichever call spawned the daemon:
    #   the handshake it passed and the accepted request both prove the
    #   remote process was alive at that moment, so "it ran and we can't
    #   tell" is real, and re-executing could double-apply the module.
    #   The caller fails the task instead.
    # *term* rides into the daemon spawn's own environment (see
    # #daemon_remote_command). It is a per-RUN value, not part of the
    # daemon key: ansible's pty TERM is constant for a given controller
    # session, so the first task to spawn a given (host, user,
    # become_user) daemon settles it for the rest.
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
        BigJson.parse(response)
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
      ex.is_a?(IO::Error) || ex.message.to_s.includes?("timed out")
    end

    # Perf item 3: send a whole batch of
    # steps as ONE daemon request. Same connection and same framing as
    # #daemon_send above, and the same failure split: a request that never
    # went out raises raw (the caller may safely re-send the group as a
    # script, since nothing ran), while a lost or unparseable RESPONSE after
    # a successful write raises DaemonDispatchUnknownError - the daemon
    # passed its handshake and accepted the request, so the steps may have
    # run and re-sending them as a script could double-apply a
    # non-idempotent module. Only the payload shape differs.
    #
    # Returns the plugin results keyed by the step's index in *steps*. An
    # index that is ABSENT never ran - the daemon stopped at an earlier
    # failing step, exactly as `BatchScript.parse` reports a script that
    # halted. Callers must honour that the same way they already do for
    # the script transport.
    #
    # Every step here must agree on become_user, because that is what
    # selects which resident daemon (and therefore which user) serves
    # them - see TaskExecutor#run_batch_steps, which does the
    # partitioning.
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
          kill_daemon(host, user, port, become_user, key[4])
          raise ex
        end

        begin
          run_io_with_timeout(timeout) { read_daemon_frame(process.output) }
        rescue ex
          @@daemon_failures[key] += 1
          kill_daemon(host, user, port, become_user, key[4])
          raise DaemonDispatchUnknownError.new("daemon batch request (#{steps.size} step(s)) was sent but its response was lost (#{ex.class.name}: #{ex.message})", ex,
            transport_lost: daemon_response_loss_is_transport?(ex))
        end
      end

      @@daemon_failures.delete(key)

      parsed = begin
        BigJson.parse(response)
      rescue ex
        @@daemon_failures[key] += 1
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
      @@daemon_failures[{host, user, port, become_user, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable)}] += 1
      kill_daemon(host, user, port, become_user, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable))
      raise ex
    end

    # *become_user* non-nil spawns the daemon under `sudo -H -n -u <user>
    # --` (the `-H` ansible's sudo become itself uses - issue #536), the
    # same wrapper `PluginManager.remote_plugin_target`
    # already builds for the one-shot path - deliberately the same
    # escalation, so a host where the one-shot become path works has a
    # daemon that works too, and one where it doesn't fails the same
    # way (loudly, at spawn, then falls back).
    #
    # With *become_password* set the one thing that must NOT change is
    # the framed stdin protocol: the password can only be prepended to
    # that stream when sudo will actually consume it (a `sudo -S` that
    # never prompts - NOOPASSWD - would leave the password line sitting
    # in front of the first frame and desynchronize every read). So the
    # decision is probed ONCE here, over a throwaway `sudo -n ... true`
    # round trip on the same connection (never with a wrong password -
    # that would feed PAM failure counters): `-n` succeeding means
    # NOOPASSWD and the daemon stays `sudo -n` with a clean stream;
    # otherwise it spawns `sudo -S -p ''` and the password line is
    # written into this process's stdin pipe BEFORE any frame, where
    # sudo reads it and nothing else ever sees it.

    # WHY: this dial is the persistent path's version of real ansible's
    # exec_command, so it makes the same 1 + reconnection_retries attempts
    # (ssh.py's _ssh_retry) before the host is booked UNREACHABLE. Its
    # narration comes from the same helper the one-shot path uses; a first
    # attempt that was refused (issue #2880's flapping endpoint) gets its
    # second dial here instead of failing the task.
    private def self.spawn_daemon(host : String, user : String, port : Int32?, remote_binary_path : String, identity_file : String?, become_user : String? = nil, become_password : String? = nil, extra_args : Array(String) = [] of String, sig : String = "", ssh_executable : String? = nil, term : String? = nil, connection : ConnectionSettings? = nil, shell_executable : String? = nil) : Process
      control_path = get_control_path(host, user, port, sig, connection_option_user(user, connection))
      password = password_for(host, user, port)
      shell = resolved_shell_executable(connection, shell_executable)

      sudo_needs_password = false
      if become_user && become_password
        probe = exec(
          host, user,
          "sudo -n -u #{shell_quote(become_user)} -- true",
          port,
          timeout: 60,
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
        host_key_checking: host_key_checking_for(host, user, port, connection))

      retries = retries_for(connection)
      total = retries < 0 ? 1 : retries + 1
      tries = 1
      loop do
        begin
          return spawn_daemon_process(host, user, port, ssh_cmd, password, control_path, become_user, become_password, sudo_needs_password, sig)
        rescue ex : SshTransportFailureError
          raise ex if tries >= total
          pause = ssh_retry_pause(tries - 1)
          narrate_ssh_retry(host, tries, ssh_cmd, pause)
          sleep(pause.seconds) if pause > 0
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
        # detail) and stop here. Falling through to the one-shot path
        # used to dial over the master socket the failed daemon left
        # behind and report "Shared connection ... closed." instead of
        # the real "Connection refused"/"Host key verification failed"
        # (issue #1697). Any other handshake failure (a missing plugin
        # binary, a failed sudo) keeps the old fallback.
        stderr_text = collected_daemon_stderr(daemon_stderr_drained, daemon_stderr)
        if !stderr_text.empty? && connection_level_exception?(IO::Error.new(stderr_text))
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

    # Same "bound a blocking local pipe op to a wall-clock timeout on a
    # separate fiber" shape as `run_with_timeout` above (see that
    # method's own comment for why `ServerAliveInterval`/
    # `ServerAliveCountMax` can't cover this - a local pipe read/write
    # with nothing on the other end is invisible to SSH's own keepalive
    # machinery), generalized over the return type since a daemon
    # request returns a plain `String`, not the `exec`/`exec_script`-
    # specific `NamedTuple`. No SIGKILL escalation here - unlike a
    # one-shot process, a daemon `Process` is meant to outlive this one
    # call, so a timeout just raises and lets the `rescue` in
    # `#daemon_send` tear the connection down through the normal
    # `#kill_daemon` path instead of a bespoke kill sequence here.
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
        raise "daemon request timed out after #{timeout_seconds}s (host likely unreachable)"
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
        host, user, port, _, sig = key
        control_path = get_control_path(host, user, port, sig)
        Process.run("ssh", ["-O", "exit", "-o", "ControlPath=#{control_path}", "#{user}@#{host}"],
          output: Process::Redirect::Close, error: Process::Redirect::Close)
      end
      # Every ControlMaster ever opened for this host - including the
      # one-shot (non-daemon) sockets, which no daemon key tracks. A
      # master established under one option set must not survive a
      # meta: reset_connection for tasks that connect differently.
      @@control_specs.select { |(key_host, _, _), _| key_host == host_name }.each do |(host, user, port), sigs|
        sigs.each do |sig|
          control_path = get_control_path(host, user, port, sig)
          Process.run("ssh", ["-O", "exit", "-o", "ControlPath=#{control_path}", "#{user}@#{host}"],
            output: Process::Redirect::Close, error: Process::Redirect::Close)
        end
      end
    end

    # Graceful shutdown for every still-open daemon connection, called
    # once at the end of a run. Closes every daemon's stdin first (each
    # one sees EOF and exits cleanly via `plugin_daemon.cr`'s own
    # `rescue IO::EOFError` - no explicit "goodbye" message needed) and
    # returns without waiting for the ssh clients to exit.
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
      # stdin and shuts itself down; the ssh client then exits once the
      # remote side closes the channel, which takes a network round trip
      # or two - and there is nothing left to read back. Waiting for it
      # (this used to poll up to a second, then SIGKILL) was a measured
      # ~0.15s of pure latency at the end of every run against a remote
      # host (the "unaccounted" row of --timing-profile). The clients do not
      # inherit our stdout (theirs is a pipe to us, stderr is closed), so
      # they cannot hold up a caller capturing our output, and
      # ServerAliveInterval bounds a wedged one.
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

      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable), connection_option_user(user, connection))
      password = password_for(host, user, port)

      # Use scp with ControlMaster to reuse SSH connection
      scp_cmd = scp_argv(control_path, identity_file, port, connection_option_user(user, connection), host,
        [local_path, "#{host}:#{remote_path}"], recursive: recursive, connect_timeout: true, password: password, extra_options: extra_args, ssh_executable: ssh_executable,
        host_key_checking: host_key_checking_for(host, user, port, connection))

      # Real's put_file rides the same _ssh_retry wrapper as its execs, so a
      # refused dial is retried here too (issue #2880).
      result = with_ssh_retries(host, retries_for(connection), scp_cmd) do
        run_scp_once(scp_cmd, password, "transport.scp_upload")
      end

      unless result[:exit_code] == 0
        detail = (result[:stderr] + result[:stdout]).strip
        detail = detail.empty? ? "no output" : detail
        # scp relays its child ssh's own exec failure ("<path>: <strerror>"
        # before any protocol runs) - the transfer can never succeed when
        # the ssh command line itself is un-spawnable, and ansible books
        # that a controller error (FAILED), not a connection failure
        # (issue #1683).
        if transfer_ssh_spawn_failure?(detail, ssh_executable)
          raise SshCommandNotExecutableError.from_transfer_report(ssh_executable || "ssh")
        end
        raise "Failed to upload #{local_path} to #{host}:#{remote_path}: #{detail}"
      end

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

      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable), connection_option_user(user, connection))
      password = password_for(host, user, port)

      # Use scp with ControlMaster to reuse SSH connection
      scp_cmd = scp_argv(control_path, identity_file, port, connection_option_user(user, connection), host,
        ["#{host}:#{remote_path}", local_path], recursive: false, connect_timeout: false, password: password, extra_options: extra_args, ssh_executable: ssh_executable,
        host_key_checking: host_key_checking_for(host, user, port, connection))

      # Same _ssh_retry wrapper real puts around fetch_file (issue #2880).
      result = with_ssh_retries(host, retries_for(connection), scp_cmd) do
        run_scp_once(scp_cmd, password, "transport.scp_download")
      end

      unless result[:exit_code] == 0
        detail = (result[:stderr] + result[:stdout]).strip
        detail = detail.empty? ? "no output" : detail
        if transfer_ssh_spawn_failure?(detail, ssh_executable)
          raise SshCommandNotExecutableError.from_transfer_report(ssh_executable || "ssh")
        end
        raise "Failed to download #{host}:#{remote_path} to #{local_path}: #{detail}"
      end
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
      {exit_code: status.exit_code? || 255, stdout: out_io.to_s, stderr: err_io.to_s}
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

    # Whether the `rsync` binary is available locally. Resolved once per
    # process (a `which rsync` spawn per call was pure overhead - rsync
    # availability doesn't change mid-run).
    @@rsync_available : Bool? = nil

    private def self.rsync_available? : Bool
      cached = @@rsync_available
      return cached unless cached.nil?

      result = Process.run("which", ["rsync"],
        output: Process::Redirect::Close,
        error: Process::Redirect::Close
      )
      @@rsync_available = result.exit_code? == 0
    end

    # Upload file using rsync (more efficient for incremental updates)
    # Returns true if successful, false if rsync not available or failed
    def self.rsync_upload(
      host : String,
      user : String,
      local_path : String,
      remote_path : String,
      port : Int32? = nil,
      mode : Int32 = 0o644,
      identity_file : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
    ) : Bool
      return false if connection.try(&.ssm?)

      init

      return false unless rsync_available?

      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable), connection_option_user(user, connection))
      password = password_for(host, user, port)

      # Use rsync with SSH control master
      rsync_cmd = [
        "rsync",
        "-az",                     # archive mode, compress
        "--chmod=#{mode.to_s(8)}", # set permissions
        "-e", rsync_ssh_command(control_path, identity_file, port, password, extra_args, ssh_executable, host_key_checking_for(host, user, port, connection)),
        local_path,
        "#{user}@#{host}:#{remote_path}",
      ]

      out_io = IO::Memory.new
      err_io = IO::Memory.new
      result = TimingProfile.measure("transport.rsync", "transport") do
        Process.run(
          rsync_cmd[0],
          rsync_cmd[1..],
          env: sshpass_env(password),
          output: out_io,
          error: err_io
        )
      end

      if result.exit_code? == 0
        @@stats["files_uploaded"] += 1
        true
      else
        false
      end
    end

    # The argv for a batched plugin upload. --no-o/--no-g countermand
    # -a's -o/-g: when the connecting user is root, rsync would otherwise
    # recreate the CONTROLLER's uid/gid on the target, and that pair
    # usually has no passwd/group entry there (issue #729:
    # guidugli.fspart's `find -nouser`/`-nogroup` scans then reported
    # krikri's own staged plugin binaries as unowned/ungrouped files,
    # where the same role run under ansible-playbook reported nothing -
    # ansible's module payloads go over SFTP, which can only ever be
    # owned by the connecting user). Kept separate from the Process.run
    # so command construction is testable without spawning rsync.
    def self.rsync_upload_argv(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      user : String,
      host : String,
      local_files : Array(String),
      remote_dir : String,
      password : String? = nil,
      extra_args : Array(String) = [] of String,
      mode : Int32 = 0o755,
      ssh_executable : String? = nil,
      host_key_checking : Bool? = nil,
    ) : Array(String)
      [
        "rsync",
        "-az",
        "--no-o",
        "--no-g",
        "--chmod=#{mode.to_s(8)}",
        "-e", rsync_ssh_command(control_path, identity_file, port, password, extra_args, ssh_executable, host_key_checking),
      ] + local_files + ["#{user}@#{host}:#{remote_dir}/"]
    end

    # Batch upload multiple files using rsync (most efficient)
    # Returns true if successful, false if rsync not available or failed
    def self.rsync_upload_batch(
      host : String,
      user : String,
      local_files : Array(String),
      remote_dir : String,
      port : Int32? = nil,
      mode : Int32 = 0o755,
      identity_file : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      connection : ConnectionSettings? = nil,
    ) : Bool
      return false if connection.try(&.ssm?)

      init

      return false if local_files.empty?
      return false unless rsync_available?

      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password_for(host, user, port), ssh_executable), connection_option_user(user, connection))
      password = password_for(host, user, port)

      # rsync accepts multiple sources for one destination directory
      # natively - one process spawn (and one SSH session) for the whole
      # batch instead of one per file.
      rsync_cmd = rsync_upload_argv(
        control_path, identity_file, port, user, host, local_files,
        remote_dir, password: password, extra_args: extra_args, mode: mode, ssh_executable: ssh_executable,
        host_key_checking: host_key_checking_for(host, user, port, connection)
      )

      result = TimingProfile.measure("transport.rsync", "transport") do
        Process.run(
          rsync_cmd[0],
          rsync_cmd[1..],
          env: sshpass_env(password),
          output: Process::Redirect::Close,
          error: Process::Redirect::Close
        )
      end

      if result.exit_code? == 0
        @@stats["files_uploaded"] += local_files.size
        true
      else
        false
      end
    end

    # Close specific connection
    def self.close_connection(host : String, user : String, port : Int32? = nil) : Nil
      SsmRegistry.close_connection(host, host)

      sigs = @@control_specs[{host, user, port}]?.try(&.to_a) || [""]
      sigs.each do |sig|
        control_path = get_control_path(host, user, port, sig)

        # Send exit command to close the master connection
        if File.exists?(control_path)
          Process.run(
            "ssh",
            ["-o", "ControlPath=#{control_path}", "-O", "exit", "#{user}@#{host}"],
            output: Process::Redirect::Close,
            error: Process::Redirect::Close
          )

          # Clean up socket file
          File.delete(control_path) if File.exists?(control_path)
        end
      end
    end

    # Close all connections
    def self.close_all : Nil
      SsmRegistry.close_all(bounded: 2.seconds)
      return unless Dir.exists?(@@control_path_dir)

      # Remove all control sockets
      Dir.glob("#{@@control_path_dir}/*").each do |socket_path|
        File.delete(socket_path) if File.exists?(socket_path)
      end
    end

    # Memoized per (host, user, port, options signature) - the
    # gsub-over-a-regex result never changes for the same key, and every
    # exec/upload/download/rsync call on a host recomputes it.
    @@control_path_cache = Hash({String, String, Int32?, String}, String).new

    # Every options signature ever opened per (host, user, port), so the
    # connection-teardown paths (reset_connection, close_connection) can
    # reach masters they have no daemon key for - a one-shot exec's
    # master would otherwise outlive its task and get silently reused
    # by a later task whose connection options differ.
    @@control_specs = Hash({String, String, Int32?}, Set(String)).new

    # The connection-options fingerprint a ControlMaster socket (and a
    # resident daemon, which owns one) is keyed on: identity file, ssh
    # extra args, whether a password is in play, the ssh binary itself
    # (ansible_ssh_executable: two differently-wrapped clients are two
    # different connection paths), and the transport options the
    # inventory cannot see - `[ssh_connection] ssh_args` (or
    # ANSIBLE_SSH_ARGS) and the CLI's --ssh-common-args/--ssh-extra-args.
    # Real ansible-playbook hashes its ssh connection options into its own
    # ControlPath for the same reason: two runs connecting to the same
    # (host, user, port) with different options must not silently share
    # one authenticated master - a task-level `-o BatchMode=yes`, a
    # different private key, or a whole-run `-o ProxyCommand=false`
    # (issue #1543) would otherwise be swallowed by a socket established
    # under other options, and the mux would answer for a transport that
    # was never dialed.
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
    # where a nil port/user formats as Python's "None". *user* stays the real
    # identity for this process's bookkeeping; *identity_user* is the
    # connection's remote_user option (nil when nothing set it) for the hash.
    private def self.get_control_path(host : String, user : String, port : Int32?, sig : String = "") : String
      get_control_path(host, user, port, sig, user)
    end

    private def self.get_control_path(host : String, user : String, port : Int32?, sig : String, identity_user : String?) : String
      @@control_path_cache.fetch({host, user, port, sig}) do
        pstring = "#{host}-#{port.nil? ? "None" : port.to_s}-#{identity_user.nil? ? "None" : identity_user}"
        digest = OpenSSL::Digest.new("SHA1")
        digest.update(pstring)
        (@@control_specs[{host, user, port}] ||= Set(String).new).add(sig)
        @@control_path_cache[{host, user, port, sig}] = "#{@@control_path_dir}/#{digest.final.hexstring[0, 10]}"
      end
    end

    # `-i <path>` args for ssh/scp when the inventory specifies
    # ansible_ssh_private_key_file - omitted entirely so ssh falls back to
    # its own default identities/agent, matching Ansible/OpenSSH
    # behavior when no key is given.
    # Also carries --ssh-common-args/--ssh-extra-args, because every ssh
    # (and scp) invocation in this file already routes through here -
    # making this the one place a CLI-supplied ssh argument has to be
    # added, rather than five.
    # StrictHostKeyChecking value for every ssh/rsync invocation in this
    # file - resolved per dial by #strict_host_key_checking below. The
    # variable layer of ansible's host_key_checking option (the ssh
    # plugin's vars entries ansible_host_key_checking /
    # ansible_ssh_host_key_checking, resolved by ConnectionSettings) is
    # registered here by every transport call that carries a resolved
    # ConnectionSettings - the same flow that registers connection
    # passwords - so connection-less later calls for the same triple (the
    # daemon spawner) reuse it. Missing entry = no variable set anywhere;
    # env, ansible.cfg and the True default then decide (issue #1682).
    @@host_key_checkings = Hash({String, String, Int32?}, Bool?).new

    def self.register_host_key_checking(host : String, user : String, port : Int32?, value : Bool?) : Nil
      return unless value
      @@host_key_checkings[{host, user, port}] = value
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
    # nothing to known_hosts. krikri used to always dial with accept-new
    # here, silently auto-trusting NEW keys where ansible refuses them
    # (issue #1682).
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

    private def self.effective_ssh_args : Array(String)
      if configured = AnsibleConfig.ssh_args
        ConnectionSettings.split_ssh_args(configured)
      else
        ["-C", "-o", "ControlMaster=auto", "-o", "ControlPersist=60s"]
      end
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

    @@pty_request_terms = {} of String => String?

    # The TERM real's `ssh -tt` puts into its pty request for this
    # connection, or nil when ssh would send its own TERM env (the
    # caller's fallback).
    #
    # ssh(1) fills the pty request's TERM from an effective
    # `SetEnv TERM=` when the ssh_config chain sets one - a controller
    # with a `Host *` block carrying `SetEnv TERM=xterm-256color`
    # presents that value to every session ssh opens, outranking the
    # client's own TERM - and from its TERM env otherwise (live-verified
    # against OpenSSH 9.6: `SetEnv TERM=xterm-probe-abc` reached a real
    # `ssh -tt` session as TERM=xterm-probe-abc while the client's env
    # said xterm-ghostty). Asking ssh itself is the only way to resolve
    # that precedence without re-implementing ssh_config, and -G never
    # connects, so the cost is one local process per connection.
    def self.pty_request_term(identity_file : String?, port : Int32?, user : String, host : String,
                              extra_args : Array(String) = [] of String,
                              ssh_executable : String? = nil) : String?
      key = {(ssh_executable || "ssh"), host, user, port, identity_file, extra_args.join("\u0000")}.to_s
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
    ) : Array(String)
      args = sshpass_prefix(password) + [ssh_executable || "ssh"]
      args += effective_ssh_args
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += user_option(user)
      args += ["-o", "ConnectTimeout=#{CliOptions.timeout}"]
      args += CliOptions.extra_ssh_args + extra_options
      args += persistence_control_args(args, control_path)
      args += askpass_args(password)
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
    ) : Array(String)
      args = sshpass_prefix(password) + ["scp"]
      args += (ssh_executable ? ["-S", ssh_executable] : [] of String)
      args += effective_ssh_args
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += user_option(user)
      args += ["-o", "ConnectTimeout=#{CliOptions.timeout}"] if connect_timeout
      args += CliOptions.extra_scp_args + extra_options
      args += persistence_control_args(args, control_path)
      args += askpass_args(password)
      args += ["-r"] if recursive
      args + local_args
    end

    # The `-e` value both rsync paths in this file build - shared so the
    # nil-port omission (no -p; ssh's own config resolution applies)
    # stays identical in both. With a password and sshpass installed the
    # ssh it names is itself wrapped in `sshpass -e` (rsync word-splits
    # this string into argv itself, so no shell quoting is involved and
    # the password still only ever travels in SSHPASS - which rsync
    # passes down to the sshpass child from the env this file's
    # Process.run spawned rsync with). Without sshpass the ssh stays
    # unwrapped and inherits the askpass overlay env from rsync, plus
    # the same single-prompt bound the other builders carry. The program
    # it names is *ssh_executable* when the connection sets one, else
    # plain `ssh`. Public as a spec seam.
    def self.rsync_ssh_command(control_path : String, identity_file : String?, port : Int32?, password : String? = nil, extra_args : Array(String) = [] of String, ssh_executable : String? = nil, host_key_checking : Bool? = nil) : String
      args = [] of String
      args += effective_ssh_args
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += ["-o", "ConnectTimeout=#{CliOptions.timeout}"]
      args += CliOptions.extra_ssh_args + extra_args
      args += persistence_control_args(args, control_path)
      args += askpass_args(password)
      command = [ssh_executable ? shell_quote(ssh_executable) : "ssh"] +
                args.map { |arg| Shell.quote_if_needed(arg) }
      command = ["sshpass", "-e"] + command if password && sshpass_available?
      command.join(' ')
    end

    # Properly quote a string for shell execution - shared implementation
    # in ./shell.cr (was its own copy, drift risk for a security-relevant
    # primitive).
    private def self.shell_quote(str : String) : String
      Shell.single_quote(str)
    end
  end
end
