require "../plugin_manager"

module Krikri
  class PluginManager
    # Whether the task actually configured become_flags; nil and a blank
    # string are both "unset", the way Ansible's own
    # `self.get_option('become_flags') or ''` reads them.
    def self.become_flags_set?(become_flags : String?) : Bool
      return false unless flags = become_flags
      !flags.strip.empty?
    end

    # Ansible's sudo become plugin uses a task's `become_flags` as its
    # WHOLE sudo option set: `build_become_command` joins the effective
    # flags where its own `-H -S -n` defaults would otherwise sit, so
    # `become_flags: '-E'` runs `sudo -E -u root ...` and the escalated
    # command keeps SSH_AUTH_SOCK (issue #1486: without it a `git clone`
    # of a `git@github.com:` URL as root loses the forwarded agent and
    # fails with "Permission denied (publickey)").
    #
    # krikri's own default stays `-H -n`, not Ansible's `-H -S -n`: an
    # unpaired -S would let sudo read the plugin's config payload off
    # stdin as its password. With *password_stdin* the wrapper IS feeding
    # sudo a password, so the default becomes `-H -S -p ''` and a
    # configured list loses -n/--non-interactive - Ansible strips those
    # too once it has a password to supply, since -n makes sudo fail
    # instead of read it.
    private def self.sudo_become_flags(become_flags : String?, password_stdin : Bool) : Array(String)
      unless flags = become_flags
        return password_stdin ? ["-H", "-S", "-p", ""] : ["-H", "-n"]
      end

      tokens = Shell.shlex_split(flags)
      return tokens unless password_stdin

      tokens = tokens.compact_map do |flag|
        if flag == "-n" || flag == "--non-interactive"
          nil
        elsif flag.starts_with?("-") && !flag.starts_with?("--")
          # Ansible also strips an `n` inside a combined short-flag
          # cluster (`-Hn` -> `-H`), not just a standalone `-n`.
          flag.sub(/^(-\w*)n(\w*.*)$/, "\\1\\2")
        else
          flag
        end
      end
      tokens += ["-p", ""] if sudo_flags_read_stdin?(tokens)
      tokens
    end

    # Whether *flags* make sudo read its password from stdin (`-S` or
    # `--stdin`, alone or inside a combined short-flag cluster). It is the
    # only way krikri's non-interactive wrappers can hand sudo a password:
    # without it a password-prefixed stdin stream would reach the plugin
    # as config bytes, so those wrappers fall back to the plain form and
    # let sudo fail the way Ansible's would.
    private def self.sudo_flags_read_stdin?(flags : Array(String)) : Bool
      flags.any? do |flag|
        flag == "--stdin" || (flag.starts_with?("-") && !flag.starts_with?("--") && flag.includes?('S'))
      end
    end

    # A sudo flag token list rejoined as one shell-embedded command
    # fragment (each token quoted on its own, so a value with spaces stays
    # a single argv element for sudo).
    private def self.sudo_flags_command(flags : Array(String)) : String
      flags.map { |flag| Shell.quote_arg(flag) }.join(' ')
    end

    # ---- become methods -------------------------------------------------
    #
    # Ansible resolves `become_method` to a become plugin that builds the
    # whole escalation command line, so `su` flags must never be handed
    # to sudo (or vice versa) — the constructors below branch on the
    # method first (issue #2509).
    DEFAULT_BECOME_METHOD = "sudo"

    private def self.become_method_name(become_method : String?) : String
      name = become_method.try(&.strip)
      return DEFAULT_BECOME_METHOD if name.nil? || name.empty?
      name
    end

    def self.sudo_become_method?(become_method : String?) : Bool
      become_method_name(become_method) == DEFAULT_BECOME_METHOD
    end

    private def self.su_become_method?(become_method : String?) : Bool
      become_method_name(become_method) == "su"
    end

    # Ansible's local connection waits this long for the become plugin's
    # BECOME-SUCCESS marker before calling the escalation failed - the
    # `become_success_timeout` connection option, default 10s.
    SU_BECOME_SUCCESS_TIMEOUT_SECONDS = 10

    # How long execute_local_su_plugin waits for both su streams to
    # reach EOF after the plugin exits, before giving up on a
    # grandchild that inherited the pipes (see the drain loop there).
    SU_STREAM_DRAIN_TIMEOUT         = 5.seconds
    SU_BECOME_SUCCESS_MARKER_LENGTH =   32
    SU_READ_CHUNK_BYTES             = 4096
    CHOWN_PROBE_TIMEOUT_SECONDS     =   60

    # ansible's BecomeBase#_build_success_command: every become plugin's
    # command is a `/bin/sh -c` that echoes a per-run marker first, and the
    # connection only starts feeding the module its stdin once that marker
    # shows up. `su` prompts for a password it was never given and never
    # gets there, which is what makes the wait observable - and is why both
    # engines must send the module's own stdin no earlier.
    private def self.su_become_success_wrapper(marker : String, plugin_path : String) : String
      "/bin/sh -c #{Shell.quote_arg("echo #{marker} ; exec #{Shell.quote_arg(plugin_path)}")}"
    end

    private def self.su_become_success_marker : String
      String.build do |marker|
        marker << "BECOME-SUCCESS-"
        first = 'a'.ord
        SU_BECOME_SUCCESS_MARKER_LENGTH.times { marker << (first + Random.rand(26)).chr }
      end
    end

    # The marker's line (echo adds one) and anything before it are the
    # become handshake, not module output: ansible's strip_become_success
    # removes everything up to the marker during the connection's own
    # preamble strip (`become_strip_preamble`, default true).
    private def self.strip_su_become_success(output : String, marker : String) : String
      output.sub(/\A.*?#{Regex.escape(marker)}\s*/m, "")
    end

    # The local (ansible_connection=local) `su` argv, ansible's su plugin
    # shape: `su <flags> <user> -c <success-wrapped command>`. The task's
    # become_flags sit between the executable and the user - they are su's
    # own options, never sudo's.
    private def self.local_su_argv(become_user : String, plugin_path : String, become_flags : String?, marker : String) : Array(String)
      flags = become_flags ? Shell.shlex_split(become_flags) : [] of String
      flags + [become_user, "-c", su_become_success_wrapper(marker, plugin_path)]
    end

    # The remote `su` escalation of an already-shell-quoted plugin path.
    # No BECOME-SUCCESS marker is embedded: krikri's ssh transport hands
    # back the whole stream after the process ends instead of watching it,
    # so the handshake would only have to be stripped again (and a su that
    # prompts would block the transport rather than time out in-band).
    private def self.remote_su_plugin_target(plugin_path : String, become_user : String, become_flags : String?, term : String?) : String
      "#{remote_term_prefix(term)}#{su_become_command(become_user, "/bin/sh -c #{Shell.quote_arg(plugin_path)}", become_flags)}"
    end

    # `su <flags> <user> -c <command>` with the flags inserted verbatim,
    # exactly as ansible's su plugin interpolates its own option string.
    private def self.su_become_command(become_user : String, command : String, become_flags : String?) : String
      flags = become_flags.try(&.strip)
      String.build do |parts|
        parts << "su"
        parts << ' ' << flags unless flags.nil? || flags.empty?
        parts << ' ' << Shell.quote_arg(become_user) << " -c " << Shell.quote_arg(command)
      end
    end

    # The prompts ansible's su plugin recognizes (its own
    # SU_PROMPT_LOCALIZATIONS list, each followed by a colon - ASCII or the
    # unicode fullwidth one).
    SU_BECOME_PROMPTS = %w[
      Password 암호 パスワード Adgangskode Contraseña Contrasenya Hasło Heslo
      Jelszó Lösenord Parola Parool Pasahitza Passord Passwort Salasana Sandi
      Senha Wachtwoord ססמה Лозинка Парола Пароль गुप्तशब्द शब्दकूट
      సంకేతపదము හස්පදය 密码 密碼 口令
    ] + ["Mật khẩu", "Mot de passe"]

    # The su password-prompt pattern, built once from SU_BECOME_PROMPTS:
    # execute_local_su_plugin polls it on the stderr buffer while su
    # runs, so recompiling the alternation per poll would be wasted
    # allocations on that hot loop.
    SU_BECOME_PROMPT_REGEX = Regex.new(
      "(?:#{SU_BECOME_PROMPTS.map { |prompt| Regex.escape(prompt) }.join('|')})\\s*[:：]",
      Regex::Options::IGNORE_CASE)

    # Whether *text* carries su's password prompt: the localized word,
    # optional whitespace, then ':' or the fullwidth '：' — the way
    # ansible's su plugin matches it (SU_BECOME_PROMPT_LOCALIZATIONS).
    private def self.su_become_password_prompt?(text : String) : Bool
      text.matches?(SU_BECOME_PROMPT_REGEX)
    end

    # ansible's local connection words both ends of the become handshake
    # through one builder (become_error_msg in plugins/connection/local.py):
    # the reason, the extra "or become password prompt" tail su adds when a
    # password was configured but never sent, then whichever streams the
    # handshake had already collected.
    private def self.su_become_error_message(reason : String, stdout : String, stderr : String, become_password : String?) : String
      body = String.build do |msg|
        msg << reason << " waiting for become success"
        msg << " or become password prompt" if become_password && !become_password.empty?
        msg << '.'
        msg << "\n>>> Standard Output\n" << stdout unless stdout.empty?
        msg << "\n>>> Standard Error\n" << stderr unless stderr.empty?
      end
      # ansible reports an AnsibleError through its `_original_message.strip()`
      # (ControllerEventFactory#_get_msg), so the trailing prompt space su
      # writes ("Password: ") is gone by the time the message is shown or
      # registered - on the [ERROR] block and the fatal JSON alike.
      "Task failed: #{body.strip}"
    end

    # The wait for su's success marker expiring IS ansible's "no privilege
    # escalation" verdict: the local connection raises
    # AnsibleConnectionFailure, which books the host UNREACHABLE (exit 4)
    # and prints the prompt it collected - never a module failure. `su` on
    # a controller that is not root simply sits at "Password:" for the
    # whole `become_success_timeout`, which is what the reported
    # aalaesar.backup_nextcloud task reproduces in-process (issue #2509).
    private def self.su_become_result(msg : String, extra : Hash(String, Bool)) : JSON::Any
      hash = {
        "changed" => false,
        "failed"  => true,
        "msg"     => msg,
      }
      extra.each { |k, v| hash[k] = v }
      hash["_ansible_raise_escape"] = true
      JSON.parse(hash.to_json)
    end

    private def self.su_become_timeout_result(stdout : String, stderr : String, become_password : String?) : JSON::Any
      su_become_result(su_become_error_message("Timed out", stdout, stderr, become_password),
        {"unreachable" => true, "_ansible_become_handshake" => true})
    end

    # The handshake ended without a marker: su exited first (unknown
    # become_user, a broken su), or it prompted for a second password after
    # the first was sent. ansible raises a plain AnsibleError for both, so
    # the task FAILS (exit 2) - unlike the timeout above, which the local
    # connection raises as a connection failure.
    private def self.su_become_failure_result(reason : String, stdout : String, stderr : String, become_password : String?) : JSON::Any
      su_become_result(su_become_error_message(reason, stdout, stderr, become_password),
        {"_connection_failure" => true})
    end

    BECOME_PREMATURE_END = BecomeMessages::PREMATURE_END

    # Issue #498: ansible validates a module's own arguments INSIDE the
    # module - after the become escalation - so on a controller whose
    # sudo needs a password (with no become password configured) a task
    # with an unsupported parameter fails as sudo's "Premature end of
    # stream waiting for become success", never reaching an
    # "Unsupported parameters" message. The executor consults this
    # predicate to skip its controller-side module-level argspec check
    # exactly when the local dispatch is about to fail that way, letting
    # the normal dispatch produce the real-shaped failure. Pure: the
    # caller passes the `sudo -n` probe's result in, so a local dispatch
    # that would succeed (or never touches sudo) still gets the argspec
    # check, and remote/controller-only tasks never pay for a probe.
    def self.local_become_would_fail?(local_dispatch : Bool, become : Bool, become_user : String?, become_password : String?, sudo_noninteractive : Bool) : Bool
      return false unless local_dispatch
      return false unless become
      return false unless become_needed?(become, become_user, local_username)
      return false unless become_password.nil?
      !sudo_noninteractive
    end

    # become_loader's ValueError for a become METHOD that resolved to
    # None/empty (become is enabled, the var is present, the template
    # rendered to nothing): the task executor books it as this fatal
    # before any module runs (issue #395).
    BECOME_METHOD_EMPTY = BecomeMessages::METHOD_EMPTY

    BECOME_CHOWN_FAILURE = BecomeMessages::CHOWN_FAILURE

    # sudo exits before the plugin ever runs (e.g. "sudo: a password is
    # required"): ansible-core 2.19.11 books this as the local connection's
    # become failure with the sudo stderr appended, not as unparseable
    # module output. `_connection_failure` stays so failed_when: cannot
    # reinterpret it; the display strips it.
    # `_ansible_raise_escape` marks the RAISE class: ansible raises this
    # out of handler.run() rather than returning it as a result, so an
    # until:/retries: task never retries it (see run_until_retries' own
    # escape). The key is dropped from displays and registered vars by the
    # blanket `_ansible_*` strip.
    def self.become_premature_end_result(output : String, stderr : String) : JSON::Any?
      return nil unless output.strip.empty? && !stderr.strip.empty?
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{BECOME_PREMATURE_END}\n>>> Standard Error\n#{stderr.strip}",
        "_connection_failure"   => true,
        "_ansible_raise_escape" => true,
      }.to_json)
    end

    # ansible-core, connection user an admin (root is in the default
    # admin_users) and become_user absent on the target: _fixup_perms2
    # (ansible/plugins/action/__init__.py:698-710) fails the task itself
    # ("Task failed: Failed to change ownership of the temporary files ...")
    # before the module ever runs, instead of letting sudo's own error
    # surface. Krikri reaches the same state as sudo printing
    # "sudo: unknown user <user>" and exiting nonzero, which
    # interpret_remote_result alone would word as a generic plugin failure.
    #
    # sudo spells that line differently across builds, and the wording is
    # the only thing this can key on: sudo 1.9.16 (Ubuntu 24.04) says
    # "sudo: unknown user vagrant", the 1.9.5 on the round's Rocky target
    # "sudo: unknown user: vagrant" (issue #1972), and sudo-rs
    # "sudo: user 'vagrant' not found".
    def self.become_chown_failure_result(exit_code : Int32, stderr : String, become_user : String?, remote_user : String?, admin_users : Array(String) = AdminUsers::DEFAULT) : JSON::Any?
      return nil if exit_code == 0
      return nil unless AdminUsers.admin?(admin_users, remote_user)
      return nil unless become_user && !become_user.empty?
      return nil unless unknown_become_user_stderr?(stderr, become_user)
      # ansible-core 2.19 attaches an ErrorSummary-derived `exception` to
      # every controller-fatal task result; with tracebacks disabled (the
      # default) it projects into registered vars/debug output as the
      # "(traceback unavailable)" placeholder, while the fatal dump strips
      # the key (live-verified vs 2.19.11 - issue #546's
      # laniakea.galaxy_tools debug-of-registered-result divergence).
      # `_ansible_raise_escape`: _fixup_perms2 RAISES this one too, so an
      # until:/retries: task is never retried (issue #986).
      become_chown_failure_json(false)
    end

    # The three spellings sudo builds use for a become_user that is not in
    # the target's user database (see become_chown_failure_result).
    private def self.unknown_become_user_stderr?(stderr : String, become_user : String) : Bool
      stderr.lines.any? do |line|
        text = line.strip
        text == "sudo: unknown user #{become_user}" ||
          text == "sudo: unknown user: #{become_user}" ||
          text == "sudo: user '#{become_user}' not found"
      end
    end

    @@chown_probe_cache = {} of String => Bool
    @@chown_probe_mutex = Mutex.new

    # Shell snippet for the probe: ansible's _fixup_perms2 chowns its temp
    # files to the become user as the (root) connection user and fails the
    # task when that is refused (e.g. a uid outside a rootless container's
    # user-namespace map). krikri never chowns, so it asks the same
    # question once per (host, become_user) instead.
    private def self.chown_probe_script(become_user : String) : String
      q = Shell.quote_arg(become_user)
      "t=$(mktemp 2>/dev/null || mktemp \"${TMPDIR:-/tmp}/krikri-chown.XXXXXX\") && chown #{q} \"$t\" 2>/dev/null; rc=$?; rm -f \"$t\"; exit $rc"
    end

    # chown's own refusal - a user that does not exist is refused exactly
    # like an ownership change it may not make, and _fixup_perms2 raises
    # for both, so the probe treats them alike. 255 is ssh's, not chown's.
    private def self.become_chown_refused?(exit_code : Int32) : Bool
      exit_code == 1
    end

    # nil when the escalation is fine (or the probe cannot run); the
    # ansible-worded failure when an admin connection user cannot chown to
    # the become_user. A user that does not EXIST is booked here too: chown
    # refuses it exactly like a refused ownership change, and _fixup_perms2
    # raises the same failure for both (issue #1972's round - the previous
    # "leave a nonexistent user to sudo's own error" split was invisible
    # until a target's sudo wording did not match, and it also let a whole
    # module run under an escalation ansible never starts).
    #
    # `refresh` re-asks despite a cached answer. The batch runner needs it:
    # it probes every step before ANY of the batch ran, while _fixup_perms2
    # asks when each task starts, after the tasks before it took effect (a
    # batched install creates the user that a later step becomes, #2129).
    def self.become_chown_probe_failure(conn : ConnectionSettings, become : Bool, become_user : String?, refresh : Bool = false) : JSON::Any?
      return nil unless become_user && !become_user.empty?
      return nil unless AdminUsers.admin?(conn.admin_users, conn.become_baseline_user) &&
                        become_needed?(become, become_user, conn.become_baseline_user)
      key = "#{conn.conn_host}|#{conn.port}|#{conn.user}|#{become_user}"
      ok = refresh ? nil : @@chown_probe_mutex.synchronize { @@chown_probe_cache[key]? }
      if ok.nil?
        ok = begin
          r = SSHManager.exec_script(conn.conn_host, conn.user, chown_probe_script(become_user), conn.port,
            timeout: CHOWN_PROBE_TIMEOUT_SECONDS, identity_file: conn.identity_file, extra_args: conn.ssh_extra_options, ssh_executable: conn.ssh_executable, connection: conn)
          !become_chown_refused?(r[:exit_code])
        rescue Exception
          # Bare on purpose: exec_script's own deadline (run_with_timeout in
          # ssh_manager.cr) raises a plain Exception, so the type cannot tell
          # a dead transport from a bug. Assuming chown works only defers to
          # the real dispatch, which reports the same failure loudly.
          true
        end
        @@chown_probe_mutex.synchronize { @@chown_probe_cache[key] = ok }
      end
      return nil if ok
      become_chown_failure_json(true)
    end

    # ansible raises this from _fixup_perms2 before the module runs, so
    # failed_when:/changed_when: never get to see it; the marker keeps them
    # from reinterpreting it (the display strips it). Same raise class as
    # become_premature_end_result, hence the same `_ansible_raise_escape`
    # (issue #986).
    private def self.become_chown_failure_json(connection_failure : Bool) : JSON::Any
      # Same 2.19 exception-key treatment as become_chown_failure_result
      # above - the probe-detected shape is the same _fixup_perms2 fatal.
      payload = {
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{BECOME_CHOWN_FAILURE}",
        "exception"             => "(traceback unavailable)",
        "_ansible_raise_escape" => true,
      }
      payload["_connection_failure"] = true if connection_failure
      JSON.parse(payload.to_json)
    end

    # ansible's _fixup_perms2 runs on a controller-local connection too: a
    # become to an unprivileged user makes it chown the module payload to
    # that user as the INVOKING user, so one that does not exist on the
    # controller fails the task before any module runs - with the
    # privileged-user wording whenever the invoking user is an admin user
    # (issue #1972's round: the role's `rust_user: vagrant` on a Rocky
    # target reached as root). Krikri's local leg instead spawned
    # `sudo -u vagrant` and reported sudo's own wording as a premature
    # become end.
    #
    # Only the missing-user case is booked: with the user present,
    # _fixup_perms2 may still succeed through its file-mode/ACL ladder
    # (setfacl, or the world-readable temp dir), so failing there would
    # claim a refusal ansible never makes.
    private def self.become_chown_failure_local(become : Bool, become_user : String?, admin_users : Array(String) = AdminUsers::DEFAULT) : JSON::Any?
      return nil unless become_user && !become_user.empty?
      return nil unless AdminUsers.admin?(admin_users, local_username)
      return nil unless become_needed?(become, become_user, local_username)
      return nil if local_user_exists?(become_user)
      become_chown_failure_json(true)
    end

    private def self.local_user_exists?(user : String) : Bool
      # System::User's id lookup reads a non-numeric string as uid 0, so a
      # name never reaches it as an id.
      if user.matches?(/\A\d+\z/)
        !System::User.find_by?(id: user).nil?
      else
        !System::User.find_by?(name: user).nil?
      end
    rescue RuntimeError | IO::Error
      # System::User raises RuntimeError when getpwnam_r fails; an unreadable
      # passwd database answers "no such user" conservatively.
      false
    end

    # The user this process is already running as - the local-connection
    # equivalent of `remote_user` for #become_needed?.
    #
    # Ansible's local connection sets it to `getpass.getuser()`, which reads
    # LOGNAME, USER, LNAME and USERNAME off the environment before it ever
    # consults the passwd entry for the uid. Resolving the uid first instead
    # disagreed with it wherever the process's own uid has a different passwd
    # name than the login the environment reports - an unprivileged container
    # or user namespace shows the uid as `root` while LOGNAME/USER still name
    # the invoking account. There krikri judged `become: true` a same-user
    # no-op and ran the task unescalated where real ansible wraps it in sudo
    # (issue #2331). The passwd lookup stays as the fallback, memoized; the
    # environment probe is re-read each call the way ansible builds a fresh
    # connection per task.
    @@local_username : String?

    def self.local_username : String?
      logged_in_username || (@@local_username ||= passwd_username)
    rescue RuntimeError | IO::Error
      # An unreadable passwd database (RuntimeError from getpwuid_r): the
      # environment is the only answer left.
      ENV["USER"]?
    end

    # getpass.getuser()'s order: the first of these that is set and non-empty.
    GETPASS_USER_VARS = %w[LOGNAME USER LNAME USERNAME]

    private def self.logged_in_username : String?
      GETPASS_USER_VARS.each do |name|
        value = ENV[name]?
        return value if value && !value.empty?
      end
      nil
    end

    private def self.passwd_username : String?
      System::User.find_by?(id: LibC.getuid.to_s).try(&.username)
    end

    # The environment a locally exec'd plugin starts with. Ansible runs a
    # local module through `sh -c`, and a shell always resets PWD to the
    # process's own working directory - krikri's direct exec would hand the
    # plugin whatever PWD the controller was started with, which is stale
    # as soon as that differs from the cwd (`Process.run(chdir:)` leaves
    # PWD untouched; juju4.lxdconfigure's env-fact dump printed the
    # controller's directory where real ansible printed the module's,
    # issue #1584).
    #
    # That same `sh -c` launch is what keeps PS1 out of ansible's module
    # process: a non-interactive bash removes PS1 from the environment it
    # hands on, and on macOS - where the issue was reported - /bin/sh IS
    # bash. krikri execs the plugin binary directly, so a `PS1=x> `
    # exported into the controller reached every local `command:` task's
    # environment and showed up in its `env` output, which is the same
    # leak #1747 closed for the ssh daemon (issue #1834). Crystal merges this
    # hash over the parent's environment, so only a nil value UNSETS a name -
    # deleting the key here would leave the inherited PS1 in place.
    def self.local_plugin_env : Hash(String, String?)
      ENV.to_h.merge({"PWD" => Dir.current, "PS1" => nil})
    end

    # The TERM value ansible's ssh connection hands a remote module
    # through its pty, or nil when krikri should leave the target's own
    # value alone. ansible wraps every module exec in `ssh -tt` (ssh's
    # `use_tty` default) unless the module payload rides exec_command's
    # in_data - i.e. pipelining is off, the default - so the module
    # process gets the TERM that ssh put in its pty request: the effective
    # `SetEnv TERM=` of the controller's ssh_config when one is set, else
    # the CONTROLLER's TERM env (see SSHManager.pty_request_term). That
    # decides any script gating its color output on TERM: docksal's `fin`
    # emits ESC codes only when `$TERM != "dumb"`, and a container whose
    # sshd started without a TERM exports TERM=dumb, so krikri printed
    # fin's notice as plain text where ansible's had colors (issue
    # #1564). With pipelining on ansible sends the module over stdin,
    # allocates no tty, and the target's own TERM stands - the split
    # #remote_plugin_target's *term* follows.
    #
    # *conn* is the connection the launch belongs to, needed for the
    # ssh_config answer: buluma.debug's fact dump printed real's
    # TERM=xterm-256color (the user's `Host * / SetEnv TERM=` block)
    # against krikri's own controller TERM (issue #2302).
    def self.remote_term_forwarding(vars : Hash(String, JSON::Any)? = nil, conn : ConnectionSettings? = nil) : String?
      return nil if SSHUnreachableMsg.pipelining_enabled?(vars)
      if conn
        configured = SSHManager.pty_request_term(conn.identity_file, conn.port, conn.user, conn.conn_host,
          conn.ssh_extra_options, conn.ssh_executable)
        return configured if configured
      end
      term = ENV["TERM"]?
      term.nil? || term.empty? ? nil : term
    end

    # The `TERM=<value> ` assignment that prefixes a remote plugin launch,
    # or "" when *term* is nil - one spelling for every launch shape (bare
    # plugin path, plain sudo, the become-password probe wrapper).
    private def self.remote_term_prefix(term : String?) : String
      term && !term.empty? ? "TERM=#{Shell.quote_arg(term)} " : ""
    end

    # Resolves a plugin's remote path (`remote_plugin_dir/<simple name>`)
    # and, if `become`, wraps it in `sudo -H -n -u <become_user> --`.
    # Shared by the one-task remote path above and TaskExecutor's batch
    # script generation, so both resolve the exact same target string.
    # `become_user` must already have passed `valid_become_user?` — this
    # only formats, it doesn't validate, because the result is
    # interpolated into a shell command on the SSH path.
    #
    # *term* (see #remote_term_forwarding) rides as an assignment prefix:
    # on the plugin path itself when no escalation is needed, otherwise on
    # the sudo invocation launching it - sudo carries TERM into the become
    # user's environment, the same assumption the become daemon's own
    # `TERM=... sudo` spawn already relies on (issue #606).
    def self.remote_plugin_target(plugin_name : String, become : Bool, become_user : String?, remote_user : String? = nil, become_password : String? = nil, become_flags : String? = nil, term : String? = nil, staging_user : String? = nil, become_method : String? = nil) : String
      simple_name = simple_plugin_name(plugin_name)
      remote_plugin_path = "#{remote_plugin_dir(staging_user || remote_user)}/#{simple_name}"
      term_prefix = remote_term_prefix(term)
      return "#{term_prefix}#{remote_plugin_path}" unless become_needed?(become, become_user, remote_user)
      # `su` is a different command line altogether (its own options sit
      # before the user, and sudo's `-u`/`--` grammar does not exist), so
      # the sudo builders below must never see a su task (issue #2509).
      if su_become_method?(become_method)
        return remote_su_plugin_target(remote_plugin_path, become_user.to_s, become_flags, term)
      end
      # -H matches ansible's sudo become plugin (sets HOME to the become
      # user's), so ~/.ansible/tmp resolves like ansible's and its
      # unusable-tempdir warning reproduces (issue #536; the daemon path
      # already did this in ssh_manager since issue #629). A task's own
      # become_flags replace that default set outright, as ansible's sudo
      # plugin does - the login profile of `--login` (issue #716), the env
      # preservation of `-E` (issue #1486), and any other sudo option the
      # task tuned.
      unless become_password
        return "#{term_prefix}sudo #{sudo_flags_command(sudo_become_flags(become_flags, false))} -u #{Shell.quote_arg(become_user.to_s)} -- #{remote_plugin_path}"
      end
      sudo_password_become_wrapper(remote_plugin_path, become_user.to_s, become_password, become_flags, term)
    end

    # The become-password variant of the `sudo -H -n -u <user> -- <path>`
    # wrapper, for when `ansible_become_password`/`ansible_become_pass`
    # is set (-K/--ask-become-pass, --become-password-file, or the
    # inventory var). It is ONE stdin-transparent command fragment, so
    # every caller keeps piping the plugin's config into it exactly as
    # before (`echo <b64> | base64 -d | <target>`, the batch script's
    # per-step line, async's `< <job>.config.json` redirect) with no structural
    # change anywhere.
    #
    # How the password reaches sudo without ever touching argv:
    #   - The `if` condition probes with `sudo -n ... true` (never with
    #     a wrong password - that would feed PAM/faillock counters).
    #     Exit 0 means sudo needs no password here (NOOPASSWD - the -K
    #     with passwordless-sudo case), and the then-branch runs plain
    #     `sudo -H -n` with stdin passed straight through, so the config
    #     payload is byte-identical to a run without -K.
    #   - Otherwise the else-branch runs `sudo -H -S -p ''` and prepends
    #     `<password>\n` to the same stdin stream: sudo reads exactly
    #     that one line as the password and hands the rest (the config)
    #     on to the plugin. The password text lives in the script over
    #     SSH's stdin - never in any local or remote argv (printf is a
    #     shell builtin, single-quoted so no metacharacter in the
    #     password can escape).
    # Known residual edge (accepted): if sudoers grants NOPASSWD only
    # for this exact plugin path while REQUIRING a password for
    # `true`, the probe answers "password needed", sudo then never
    # prompts, and the password line would reach the plugin instead of
    # the config - a contradictory sudoers setup, and it fails the task
    # rather than mis-executing anything.
    #
    # The feeder's stderr is suppressed (`2>/dev/null` on printf and cat):
    # when the consumer exits without reading its stdin - sudo failing to
    # exec the plugin (e.g. the plugin-upload race), or the plugin crashing
    # before its first `STDIN.gets_to_end` - the feeder subshell can run
    # after that exit and append bash's own "printf: write error: Broken
    # pipe" / "cat: write error: Broken pipe" to the captured stderr. Real
    # Ansible feeds the become password via run_command(data=...), where
    # CPython ignores EPIPE on the stdin write, so silencing the feeder
    # matches real output instead of masking a divergence (the same
    # rationale every stdin feeder uses). sudo's own stderr still flows.
    def self.sudo_password_become_wrapper(plugin_path : String, become_user : String, become_password : String, become_flags : String? = nil, term : String? = nil) : String
      q_user = Shell.quote_arg(become_user)
      # The TERM assignment goes on the sudo invocations, never in front of
      # the `if` probe below: `TERM=x if ...` is not valid shell, and sudo
      # is what puts the value into the plugin's environment anyway.
      term_prefix = remote_term_prefix(term)
      # -H (HOME = the become user's) matches ansible's sudo become
      # plugin, so ~/.ansible/tmp and its warning behave as ansible's
      # (issue #536) - same reason as ssh_manager's daemon command. A
      # task's become_flags replace that default set outright, exactly as
      # ansible's sudo plugin joins them: the login profile of `--login`
      # (issue #716), the env preservation of `-E` (issue #1486), and so
      # on.
      plain_flags = sudo_flags_command(sudo_become_flags(become_flags, false))
      password_flags = sudo_become_flags(become_flags, true)
      # Custom flags without -S give sudo no way to read the password, so
      # the password line must not claim a stdin slot it will never be
      # consumed from: sudo refuses and fails the task, as it does under
      # ansible-playbook with the same flags.
      unless sudo_flags_read_stdin?(password_flags)
        return "#{term_prefix}sudo #{plain_flags} -u #{q_user} -- #{plugin_path}"
      end
      "if sudo -n -u #{q_user} -- true 2>/dev/null; " \
      "then #{term_prefix}sudo #{plain_flags} -u #{q_user} -- #{plugin_path}; " \
      "else { printf '%s\\n' #{Shell.single_quote(become_password)} 2>/dev/null; cat 2>/dev/null; } | " \
      "#{term_prefix}sudo #{sudo_flags_command(password_flags)} -u #{q_user} -- #{plugin_path}; fi"
    end

    # The plain-command equivalent of the wrapper above (no staged plugin
    # binary is involved): Ansible's reboot action runs its shutdown/
    # boot-time/test commands through
    # `_low_level_execute_command(..., sudoable=True)`, so they carry the
    # task's become escalation just like a module does. krikri used to run
    # them as the login user, which on a passwordless-sudo target made
    # `systemctl reboot` fail before anything was rebooted (issue #1305).
    #
    # *via_stdin* true marks the become-password variant: its password
    # line has to reach sudo on the SSH process's own stdin, so the
    # caller must send the text with SSHManager.exec_script - never with
    # exec, whose command is argv, where a password must never sit.
    def self.become_shell_wrapper(command : String, become : Bool, become_user : String?, remote_user : String?,
                                  become_password : String? = nil, become_flags : String? = nil,
                                  become_method : String? = nil) : NamedTuple(command: String, via_stdin: Bool)
      return {command: command, via_stdin: false} unless become_needed?(become, become_user, remote_user)

      q_user = Shell.quote_arg(become_user.to_s)
      target = "/bin/sh -c #{Shell.quote_arg(command)}"
      # `su` escalates by its own command line: flags before the user, then
      # `-c <command>` - never sudo's `-u <user> --` shape (issue #2509).
      # It has no stdin password handshake here either; the su local
      # transport owns that.
      if su_become_method?(become_method)
        return {command: su_become_command(become_user.to_s, target, become_flags), via_stdin: false}
      end
      # The task's own become_flags replace sudo's default set the way
      # ansible's sudo plugin uses them (issue #1486: `-E` keeps
      # SSH_AUTH_SOCK; issue #716: `--login` sources the become user's
      # login profile).
      plain_flags = sudo_flags_command(sudo_become_flags(become_flags, false))
      return {command: "sudo #{plain_flags} -u #{q_user} -- #{target}", via_stdin: false} unless become_password

      # Same probe-then-fallback shape as sudo_password_become_wrapper,
      # but no `cat`: nothing downstream reads stdin, so the only bytes
      # that ever flow there are the password printf produces - and only
      # when the flags give sudo a way to read them (-S).
      password_flags = sudo_become_flags(become_flags, true)
      unless sudo_flags_read_stdin?(password_flags)
        return {command: "sudo #{plain_flags} -u #{q_user} -- #{target}", via_stdin: false}
      end
      wrapper = "if sudo -n -u #{q_user} -- true 2>/dev/null; " \
                "then sudo #{plain_flags} -u #{q_user} -- #{target}; " \
                "else printf '%s\\n' #{Shell.single_quote(become_password)} | " \
                "sudo #{sudo_flags_command(password_flags)} -u #{q_user} -- #{target}; fi"
      {command: wrapper, via_stdin: true}
    end

    # `ANSIBLE_BECOME_ALLOW_SAME_USER` - Ansible's own config knob,
    # default false, forcing the escalation even when it is a no-op.
    private def self.become_allow_same_user? : Bool
      value = ENV["ANSIBLE_BECOME_ALLOW_SAME_USER"]?
      return false unless value
      {"1", "true", "yes", "on"}.includes?(value.downcase)
    end

    # Whether a `become:` task actually needs an escalation command.
    #
    # Ansible does NOT wrap a command in sudo just because `become:
    # true` was given - `_low_level_execute_command` gates it on
    # `C.BECOME_ALLOW_SAME_USER or (buser != ruser or not any((ruser,
    # buser)))`, so escalating to the user you already are is skipped
    # entirely. Since `become_user` defaults to root and most inventories
    # connect as root, that means the overwhelmingly common `become:
    # true` task runs with NO sudo at all under Ansible.
    #
    # This engine wrapped every such task in `sudo -n -u root --`, which
    # works only if sudo happens to be installed: on a minimal image
    # without it (a container, a hardened or slimmed cloud image) EVERY
    # `become: true` task failed with "sudo: command not found" where
    # Ansible succeeded. Found while reproducing an unrelated recap
    # delta on a plain debian:trixie container, and confirmed with a
    # two-task minimal repro against ansible-core 2.19.
    def self.become_needed?(become : Bool, become_user : String?, remote_user : String?) : Bool
      return false unless become
      return true if become_allow_same_user?

      # `not any((ruser, buser))` - with neither side known, Ansible
      # escalates rather than guessing they match.
      return true if (remote_user.nil? || remote_user.empty?) && (become_user.nil? || become_user.empty?)

      become_user != remote_user
    end

    # Same become_user allow-list `resolve_become` already enforces,
    # exposed for TaskExecutor's batch path, which resolves
    # become/become_user per task itself (from Task#become/#become_user,
    # already substituted the same way the non-batched path does) rather
    # than going through the config-JSON-embedded fields resolve_become
    # reads. One shared regex, two call sites, no risk of the two
    # diverging.
    def self.valid_become_user?(user : String) : Bool
      # 32 chars total (1 + {0,31}): POSIX username length limit.
      !!user.match(/\A[a-zA-Z_][a-zA-Z0-9_.-]{0,31}\z/)
    end

    # Reads become:/become_user: back out of the config JSON (embedded by
    # TaskExecutor#build_plugin_config) and validates become_user, since
    # both execute_local_plugin and execute_remote_plugin need the same
    # become/become_user/error-or-nil triple. Defaults become_user to
    # "root" when become: is set but become_user: wasn't given, matching
    # Ansible's own default.
    #
    # No become password HERE - `ansible_become_password`/
    # `ansible_become_pass` are resolved from the dispatch site's vars by
    # Krikri::Passwords and handed to #remote_plugin_target (remote) or
    # #execute_local_plugin (local), which turn `sudo -n` into the
    # probe+`sudo -S -p ''` wrapper that feeds it on stdin. This method
    # still only answers become:/become_user:/validation.
    private def self.resolve_become(config : JSON::Any) : {Bool, String?, JSON::Any?}
      become = config["become"]?.try(&.as_s?) == "true"
      return {false, nil, nil} unless become

      become_user = config["become_user"]?.try(&.as_s?)
      become_user = "root" if become_user.nil? || become_user.empty?

      # Interpolated directly into a shell command on the remote/SSH path
      # (SSHManager always runs the whole command through `bash -c`, so
      # there's no args-array primitive to sidestep quoting with there) -
      # a strict allow-list is a real security boundary here, not just a
      # sanity check, so it's enforced for both paths uniformly rather
      # than only where it's strictly required.
      unless valid_become_user?(become_user)
        error = JSON.parse({
          "changed" => false,
          "failed"  => true,
          "msg"     => "become_user #{become_user.inspect} is not a valid username",
        }.to_json)
        return {true, nil, error}
      end

      {true, become_user, nil}
    end
  end
end
