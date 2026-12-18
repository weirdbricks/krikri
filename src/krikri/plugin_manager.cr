require "json"
require "base64"
require "digest"
require "digest/md5"
require "colorize"
require "file_utils"
require "./bigint_json"
require "./remote_staging"
require "./ssh_manager"
require "./local_plugin_daemon"
require "./local_executor"
require "./passwords"
require "./connection_settings"
require "./playbook_parser"
require "./runtime_plugin_registry"
require "./shell"
require "./inventory_parser"
require "./task_executor/output_routing"
require "./action_plugin_manager"
require "./connection_plugin_loader"
require "./connection_type_loader"
require "./run_options"
require "./timing_profile"
require "./become_messages"
require "./ssh_unreachable_msg"

module Krikri
  # A registered plugin has no binary this run can use - the common
  # ancestor of the two reasons why: the target's platform has no
  # per-platform build (PluginArchUnsupportedError), or the plugin's own
  # file is not there at all (PluginBinaryNotFoundError). Both mean "the
  # controller has nothing it can run here", never a reachability problem,
  # and both take the same clean failed-task path with a message naming
  # what is missing - so the rescue sites ask for this, not for either
  # subclass.
  class PluginUnavailableError < Exception
  end

  # Issue #1 (arch awareness) - raised when a remote target reports a
  # CPU architecture this controller's plugin binaries were not built for
  # and no binaries for that architecture exist next to the running
  # executable. Deliberately its own exception class rather than a plain
  # Exception (or a transport failure): the batch pre-upload pass and the
  # per-task paths both special-case it into one clean, actionable fatal
  # ("no aarch64 plugin binaries ...") instead of the exec-format
  # failure the uploaded binary would otherwise produce on the target,
  # and instead of being misbooked as UNREACHABLE (the host is reachable
  # - the controller just has nothing it can run on it).
  class PluginArchUnsupportedError < PluginUnavailableError
  end

  # An external plugin (issue #1755) is registered but the file the current
  # resolution needs (the flat controller-platform binary, or the target's
  # plugins-<key>/ one) does not exist. Unlike a built-in plugin, whose
  # binaries ./build.sh always produced, this can legitimately happen at run
  # time - a root may carry only some of a plugin's platform builds.
  class PluginBinaryNotFoundError < PluginUnavailableError
  end

  # Plugin Manager - Handles plugin execution locally or remotely
  # For remote hosts, uploads plugin binary and executes it there
  class PluginManager
    # Where plugin binaries live on the *remote* host. Deliberately
    # `/var/tmp`, not `/tmp`: several real hardening roles (konstruktoid-
    # hardening's "Start tmp.mount" task among them) mount a fresh, empty
    # systemd tmpfs over `/tmp` mid-play as part of hardening it - which
    # silently wipes out every plugin binary already uploaded there,
    # breaking every subsequent task and handler with "command not
    # found" even though `ensure_uploaded`'s cache still (correctly, as
    # far as it knows) believes they're present. Those same roles
    # generally redirect their own `$TMPDIR`/`$TMP` to `/var/tmp` for
    # exactly this reason (konstruktoid-hardening's tmp.mount task does),
    # which is survivable across a tmpfs remount the way `/tmp` isn't.
    #
    # The directory is PER-CONNECTING-USER (`.krikri-playbook-<user>-<hash>`),
    # not one shared world-traversable path: /var/tmp is sticky-world, so
    # without the per-user component any local user could pre-create the
    # (entirely predictable) directory before krikri's first run and plant
    # binaries later executed via `sudo -n` - the CVE-2014-3498 class that
    # pushed Ansible to per-user temp dirs. The bootstrap in
    # #upload_plugins_to_host additionally VERIFIES ownership (and
    # symlink-freedom) of every component before use and fails the run
    # loudly on a mismatch, and the directories themselves are mode 0711:
    # traversable (a `become_user:` exec needs to reach the binary through
    # them) but never listable or writable by anyone else.
    def self.remote_plugin_dir(remote_user : String?) : String
      RemoteStaging.plugin_dir(remote_user)
    end

    # Stable, collision-proof directory-name tag for a connecting user:
    # the sanitized name stays human-readable, the hash suffix guarantees
    # two distinct users never map to one directory (and that a hostile
    # username can't alias an existing path). Shared with BatchScript's
    # per-user batch parent, so the two remote staging trees always agree
    # on one user -> one directory.
    def self.staging_dir_tag(user : String) : String
      RemoteStaging.dir_tag(user)
    end

    # Issue #1 (arch awareness) - krikri's modules are COMPILED BINARIES
    # uploaded to the target and exec'd there, unlike Ansible's Python
    # modules which run under whatever interpreter the target already
    # has; so an x86_64 controller managing an aarch64 target (a
    # Raspberry Pi) uploads a binary the target kernel refuses with
    # exec-format error. The fix shape is per-arch plugin binaries:
    #
    #   - Every remote host's architecture is probed over its OWN SSH
    #     channel (`uname -m`, folded into upload round trip 1's script -
    #     no extra round trip) and remembered per host (and in the
    #     host-state cache as "_arch", so warm runs never re-probe).
    #   - When the target arch matches this build's arch, the default
    #     plugins/ lookup is used and EVERYTHING behaves exactly as
    #     before - the same-arch path is byte-for-byte unchanged.
    #   - When it differs, binaries are looked up in a plugins-<arch>/
    #     directory next to the krikri-playbook executable (or
    #     bin/plugins-<arch>/ in the checkout). build.sh's fat-plugin
    #     model means ONE binary per arch serves every module name, so
    #     any executable file in the dir works (the same per-name
    #     hardlinks are materialized remotely as usual).
    #   - When no such binaries exist, PluginArchUnsupportedError fails
    #     EARLY with the remedy spelled out, instead of a confusing
    #     exec-format failure after a multi-MB upload.
    #
    # build_arch is the CONTROLLER's own `uname -m` (what build.sh built
    # the running binary for - the controller kernel runs krikri itself,
    # so this is the arch of the binaries in plugins/), memoized for the
    # process. Overridable as a spec seam.
    @@build_arch : String? = nil

    def self.build_arch : String
      @@build_arch ||= begin
        raw = begin
          io = IO::Memory.new
          ok = Process.run("uname", ["-m"], output: io, error: Process::Redirect::Close).success?
          ok ? io.to_s : ""
        rescue
          ""
        end
        normalize_arch(raw)
      end
    end

    def self.build_arch=(value : String)
      @@build_arch = normalize_arch(value)
    end

    # Canonical architecture names: uname -m spellings folded onto one
    # form each (Debian-style amd64/arm64 and the kernel's x86_64/aarch64
    # name the same machines). Anything else passes through lowercased -
    # armv7l etc. stay their own arch names, matching uname.
    def self.normalize_arch(raw : String) : String
      case arch = raw.strip.downcase
      when "amd64" then "x86_64"
      when "arm64" then "aarch64"
      else              arch
      end
    end

    # The controller's own OS ("darwin"/"linux"), fixed at compile time.
    # A target running a DIFFERENT OS needs that OS's plugin binaries even
    # when the CPU arch matches (an arm64 Mac controller and an aarch64
    # Linux target: the Mach-O plugins would die with exec-format error),
    # so such a target's lookup key is "<os>-<arch>" (-> plugins-linux-aarch64/)
    # instead of the bare arch. Overridable as a spec seam.
    @@controller_os : String? = nil

    def self.controller_os : String
      @@controller_os ||= {% if flag?(:darwin) %} "darwin" {% else %} "linux" {% end %}
    end

    def self.controller_os=(value : String)
      @@controller_os = value.strip.downcase
    end

    # The per-arch lookup key for a target: the bare normalized arch when
    # the target runs the controller's OS (or its OS is unknown), else
    # "<os>-<arch>".
    def self.platform_key(arch : String, os : String) : String
      target_os = os.strip.downcase
      return arch if target_os.empty? || target_os == controller_os
      "#{target_os}-#{arch}"
    end

    # "linux-arm64" style label of the release tarball carrying the
    # binaries for a lookup key (bare arch keys are same-OS: Linux).
    private def self.release_label(key : String) : String
      os, sep, arch = key.partition('-')
      os, arch = "linux", key if sep.empty?
      "#{os}-#{arch == "aarch64" ? "arm64" : arch}"
    end

    # A macOS controller managing Linux targets is the one case where the
    # generic remedy (install the "<os>-<arch>" release's plugins/ next to
    # the controller) means fetching a LINUX release tarball and guessing
    # which piece of it to keep - the darwin-with-linux-multiarch bundle
    # exists precisely for that and is installable via brew (issue #680),
    # so darwin controllers get it named directly. Linux controllers get
    # no extra line: their missing key is always the other CPU's own
    # release, whose plugins/ dir is the whole answer.
    private def self.multiarch_remedy(arch : String) : String
      return "" unless controller_os == "darwin" && arch.starts_with?("linux-")
      " On a macOS controller, the krikri-<version>-darwin-with-linux-multiarch.tar.gz bundle " \
      "(https://github.com/weirdbricks/krikri/releases, or `brew install weirdbricks/krikri/krikri-multiarch`) " \
      "already includes the Linux plugin sets for both architectures."
    end

    # Target arch as last probed per host_key - probed fresh in
    # upload_plugins_to_host's round trip 1, remembered across that
    # process's calls here, and persisted in the host-state cache's
    # "_arch" key so a warm run (which skips round trip 1 entirely) still
    # knows it. nil means "not yet probed" and falls back to the
    # same-arch default path - a host whose arch was never probed behaves
    # exactly as before.
    @@host_arch = Hash(String, String).new

    private def self.effective_target_arch(host_key : String) : String?
      @@host_arch[host_key]? || host_state[host_key]?.try(&.["_arch"]?)
    end

    # Cache of plugins already uploaded to remote hosts
    @@uploaded_plugins = Hash(String, Set(String)).new

    # Perf item 6a - the safe half of "an
    # agent that outlives the run".
    #
    # A warm run's bootstrap is two round trips before any real work:
    # one `exec_script` listing the remote `.md5` files to decide what
    # needs uploading, and one fact gather. Measured with item 0's
    # profile across ten real roles, that bootstrap is 4.9% of a
    # 15-second run but **59-74% of a sub-second one** - it dominates
    # exactly the small roles that items 1-3 cannot help, because they
    # have too few tasks to batch.
    #
    # This removes the first of those two. The remote binaries already
    # persist between runs (the staging dirs are under /var/tmp), so the
    # listing round trip is pure re-verification of something that was
    # true when we last looked. Recording the verified md5 set on the
    # CONTROLLER lets a later run skip it.
    #
    # Deliberately NOT the systemd unit the plan describes: that would
    # install a persistent service on every managed host, which is a
    # real operational and security imposition that no amount of speed
    # justifies doing by default. Fact caching, the other half of the
    # plan's item 6, is not here either - see #facts_cacheable? for the
    # measurement showing it cannot be made airtight.
    #
    # Safety rests entirely on the recovery path: if the remote binary
    # turns out to be missing after all (a /var/tmp sweep, a rebuilt
    # host, a `tmp.mount` remount), #recover_missing_plugin! invalidates
    # this state and re-uploads. Without that this would be a
    # correctness bug, not an optimization - see its own comment.
    HOST_STATE_TTL = 24.hours

    @@host_state : Hash(String, Hash(String, String))? = nil
    @@host_state_dirty = false
    @@host_state_cache_enabled = true

    def self.host_state_cache_enabled=(value : Bool)
      @@host_state_cache_enabled = value
    end

    def self.host_state_path : String
      base = ENV["XDG_CACHE_HOME"]? || File.join(ENV["HOME"]? || Path.home.to_s, ".cache")
      File.join(base, "krikri-playbook", "plugin-state.json")
    end

    # {host_key => {plugin_name => md5}}, plus a "_verified_at" key per
    # host carrying the epoch seconds of the last real verification.
    private def self.host_state : Hash(String, Hash(String, String))
      cached = @@host_state
      return cached if cached

      loaded = begin
        path = host_state_path
        if File.exists?(path)
          parsed = Hash(String, Hash(String, String)).from_json(File.read(path))
          parsed
        else
          Hash(String, Hash(String, String)).new
        end
      rescue
        # A corrupt or unreadable cache is never fatal - it only ever
        # means "verify the slow way this time".
        Hash(String, Hash(String, String)).new
      end

      @@host_state = loaded
    end

    # True when every *plugin_names* entry was verified present on this
    # host with exactly the md5 the local binary has now, recently
    # enough to trust. Any doubt at all returns false and the caller
    # does the full listing round trip.
    #
    # The md5s are compared against the binaries for the arch recorded
    # for this host (its "_arch" host-state entry, or what was probed
    # in-process already) - an aarch64 host's cached entries must match
    # the aarch64 binaries, not the controller-arch ones. A host with no
    # recorded arch (every pre-arch-awareness cache entry) compares
    # against the default binaries, exactly as before. A recorded arch
    # whose binaries no longer exist locally resolves no md5 at all, so
    # this returns false and the real verification (which reports the
    # actionable arch error) takes over.
    private def self.host_state_satisfies?(host_key : String, plugin_names : Array(String)) : Bool
      return false unless @@host_state_cache_enabled

      entry = host_state[host_key]?
      return false unless entry

      verified_at = entry["_verified_at"]?.try(&.to_i64?)
      return false unless verified_at
      return false if Time.utc.to_unix - verified_at > HOST_STATE_TTL.total_seconds.to_i64

      arch = effective_target_arch(host_key)
      plugin_names.all? do |name|
        recorded = entry[name]?
        next false unless recorded
        begin
          recorded == cached_md5(get_local_plugin_path(name, arch))
        rescue PluginUnavailableError
          false
        end
      end
    end

    private def self.record_host_state(host_key : String, md5s : Hash(String, String), arch : String? = nil) : Nil
      entry = host_state[host_key]? || Hash(String, String).new
      md5s.each { |name, md5| entry[name] = md5 }
      # The target arch the recorded md5s were verified against, so a
      # warm run (which skips the probing round trip) still resolves the
      # right binaries - see effective_target_arch.
      entry["_arch"] = arch if arch && !arch.empty?
      entry["_verified_at"] = Time.utc.to_unix.to_s
      host_state[host_key] = entry
      @@host_state_dirty = true
    end

    # Drops everything known about a host, so the next check verifies
    # the slow way. Called from the missing-binary recovery path.
    def self.invalidate_host_state(host_key : String) : Nil
      return unless host_state.has_key?(host_key)
      host_state.delete(host_key)
      @@host_state_dirty = true
      flush_host_state
    end

    # Written once at the end of a run (krikri-playbook.cr), not on every
    # mutation - this is a cache, and losing the last run's entry only
    # costs one round trip next time.
    def self.flush_host_state : Nil
      return unless @@host_state_dirty
      state = @@host_state
      return unless state

      path = host_state_path
      Dir.mkdir_p(File.dirname(path))
      File.write(path, state.to_json)
      @@host_state_dirty = false
    rescue
      # Never let a cache write failure affect the run.
    end

    # Plugins already staged to the staging dir for a *local*-connection
    # become_user execution this process - see #staged_local_plugin_path.
    @@staged_local_plugins = Set(String).new

    # Digest of each *local* plugin binary, keyed by resolved local path.
    # The local file cannot change mid-run, so this is computed once per
    # binary per process instead of once per binary per host - with 44
    # plugins totalling ~100 MB, re-digesting them for every host in a
    # large inventory was the dominant cost of an otherwise no-op warm run.
    @@local_md5_cache = Hash(String, String).new

    # One entry per *distinct underlying file* seen so far (path => md5) -
    # see cached_md5's own comment for why this is separate from
    # @@local_md5_cache above, not a duplicate of it.
    @@local_md5_representatives = Hash(String, String).new

    # Verbose mode flag
    @@verbose = false

    # Resolved path of the running binary - see get_local_plugin_path.
    @@executable_path : String?

    # Perf items 1-3 - opt-in only, set
    # by `--persistent-daemon` on the CLI (krikri-playbook.cr). Default
    # `false` means #execute_remote_plugin's behavior is byte-for-byte
    # unchanged from before this item landed - nothing here is reached
    # unless a user explicitly asks for it.
    @@daemon_enabled = false

    # Set verbose mode
    def self.verbose=(value : Bool)
      @@verbose = value
    end

    def self.daemon_enabled=(value : Bool)
      @@daemon_enabled = value
    end

    def self.daemon_enabled? : Bool
      @@daemon_enabled
    end

    # Empty, and deliberately kept rather than deleted: it is the one
    # place a module can be pulled back off the daemon path if one ever
    # needs to be.
    #
    # `facts` (gather_facts) used to be the sole entry, because it was
    # the one real remote module missing from the fat plugin binary's
    # dispatch table - a daemon request for it would only have hit the
    # generated dispatcher's "unknown plugin" fallback. That exclusion
    # cost a fresh ssh fork and remote process spawn for the one task
    # that runs on every host in every play, so
    # Perf item 2 put `facts` INTO the fat
    # binary (`build.sh`'s FAT_EXTRA_MODULES) and removed it from here.
    # `debug`/`assert`/`fail`/`set_fact`/`pause` need no entry here
    # at all: `ActionPluginManager.skips_module_dispatch?` already keeps
    # every one of them from ever reaching #execute_remote_plugin in the
    # first place (verified directly - they're controller-side action
    # plugins, no target-side module dispatch ever happens for them,
    # remote or local).
    #
    # `become:` used to be excluded here unconditionally - the original
    # landing's documented scope cut. Perf
    # item 1 closed it: nearly every real Galaxy role runs `become:
    # true`, so excluding it meant the single biggest measured
    # optimization in the project was switched off for the
    # overwhelming majority of tasks in the overwhelming majority of
    # real playbooks. A daemon is still one resident process running as
    # one fixed user - that part was never the problem - so a `become:`
    # task simply gets its OWN daemon, spawned through the same `sudo
    # -n -u <become_user> --` wrapper #remote_plugin_target already
    # builds for the one-shot path, keyed on become_user in
    # SSHManager's own daemon table.
    DAEMON_INELIGIBLE_PLUGINS = Set(String).new

    def self.daemon_eligible?(plugin_name : String, become : Bool, become_flags : String? = nil, become_method : String? = nil) : Bool
      _ = become
      # The daemon is spawned once under sudo's fixed wrapper
      # (#remote_plugin_target's `sudo -H -n -u <user> -- ... --daemon`),
      # so a task escalated by another become plugin would silently run
      # under the wrong one.
      return false unless sudo_become_method?(become_method)
      # A daemon spawns ONCE under fixed sudo flags and never sees a task's
      # become_flags, so any configured flag list has to take the one-shot
      # path whose per-step wrapper carries it - a login profile for
      # `become_flags: --login` (issue #716), env preservation for `-E`
      # (issue #1486: an escalated command only keeps SSH_AUTH_SOCK when
      # sudo was told to preserve the environment), or whatever else the
      # task tuned.
      return false if become_flags_set?(become_flags)
      simplified = simple_plugin_name(plugin_name)
      # An external plugin (issue #1755) is a normal executable whose only
      # transport is the one-shot path: the daemon's dispatch table is
      # compiled into the fat binary, so a daemon request for an external
      # name could only ever hit its "unknown plugin" fallback. Provenance
      # is checked here rather than through DAEMON_INELIGIBLE_PLUGINS
      # because the registry is run-scoped, not a compile-time list.
      return false if RuntimePluginRegistry.registered?(simplified)
      !DAEMON_INELIGIBLE_PLUGINS.includes?(simplified)
    end

    # Whether *plugin_name* is an externally supplied module plugin (issue
    # #1755) rather than one of krikri's own compiled binaries.
    def self.runtime_plugin?(plugin_name : String) : Bool
      RuntimePluginRegistry.registered?(simple_plugin_name(plugin_name))
    end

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
    def self.sudo_become_flags(become_flags : String?, password_stdin : Bool) : Array(String)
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
    def self.sudo_flags_read_stdin?(flags : Array(String)) : Bool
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
    # Ansible resolves `become_method` to a become PLUGIN, and that plugin
    # builds the ENTIRE escalation command line. krikri only ever built the
    # sudo plugin's, so a task written for `su` had its su flags handed to
    # sudo: aalaesar.backup_nextcloud's `become_flags: -s /bin/sh` became
    # `sudo -s /bin/sh -u www-data -- <plugin>`, which sudo reads as "run
    # the shell /bin/sh with the arguments -u www-data" - the task died in
    # the transport with "/bin/sh: 0: cannot open www-data" where ansible
    # ran the module as www-data and only that module's own `php` lookup
    # failed (issue #2509).
    DEFAULT_BECOME_METHOD = "sudo"

    def self.become_method_name(become_method : String?) : String
      name = become_method.try(&.strip)
      return DEFAULT_BECOME_METHOD if name.nil? || name.empty?
      name
    end

    def self.sudo_become_method?(become_method : String?) : Bool
      become_method_name(become_method) == DEFAULT_BECOME_METHOD
    end

    def self.su_become_method?(become_method : String?) : Bool
      become_method_name(become_method) == "su"
    end

    # Ansible's local connection waits this long for the become plugin's
    # BECOME-SUCCESS marker before calling the escalation failed - the
    # `become_success_timeout` connection option, default 10s.
    SU_BECOME_SUCCESS_TIMEOUT_SECONDS = 10

    # ansible's BecomeBase#_build_success_command: every become plugin's
    # command is a `/bin/sh -c` that echoes a per-run marker first, and the
    # connection only starts feeding the module its stdin once that marker
    # shows up. `su` prompts for a password it was never given and never
    # gets there, which is what makes the wait observable - and is why both
    # engines must send the module's own stdin no earlier.
    def self.su_become_success_wrapper(marker : String, plugin_path : String) : String
      "/bin/sh -c #{Shell.quote_arg("echo #{marker} ; exec #{Shell.quote_arg(plugin_path)}")}"
    end

    def self.su_become_success_marker : String
      String.build do |marker|
        marker << "BECOME-SUCCESS-"
        32.times { marker << ('a'.ord + Random.rand(26)).chr }
      end
    end

    # The marker's line (echo adds one) and anything before it are the
    # become handshake, not module output: ansible's strip_become_success
    # removes everything up to the marker during the connection's own
    # preamble strip (`become_strip_preamble`, default true).
    def self.strip_su_become_success(output : String, marker : String) : String
      output.sub(/\A.*?#{Regex.escape(marker)}\s*/m, "")
    end

    # The local (ansible_connection=local) `su` argv, ansible's su plugin
    # shape: `su <flags> <user> -c <success-wrapped command>`. The task's
    # become_flags sit between the executable and the user - they are su's
    # own options, never sudo's. Public as a spec seam.
    def self.local_su_argv(become_user : String, plugin_path : String, become_flags : String?, marker : String) : Array(String)
      flags = become_flags ? Shell.shlex_split(become_flags) : [] of String
      flags + [become_user, "-c", su_become_success_wrapper(marker, plugin_path)]
    end

    # The remote `su` escalation of an already-shell-quoted plugin path.
    # No BECOME-SUCCESS marker is embedded: krikri's ssh transport hands
    # back the whole stream after the process ends instead of watching it,
    # so the handshake would only have to be stripped again (and a su that
    # prompts would block the transport rather than time out in-band).
    def self.remote_su_plugin_target(plugin_path : String, become_user : String, become_flags : String?, term : String?) : String
      "#{remote_term_prefix(term)}#{su_become_command(become_user, "/bin/sh -c #{Shell.quote_arg(plugin_path)}", become_flags)}"
    end

    # `su <flags> <user> -c <command>` with the flags inserted verbatim,
    # exactly as ansible's su plugin interpolates its own option string.
    def self.su_become_command(become_user : String, command : String, become_flags : String?) : String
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

    # Whether *text* carries su's password prompt. The prompt is matched the
    # way ansible's su plugin does it: the localized word, optional
    # whitespace, then ':' or the fullwidth '：'.
    def self.su_become_password_prompt?(text : String) : Bool
      prompts = SU_BECOME_PROMPTS.map { |prompt| Regex.escape(prompt) }.join('|')
      text.matches?(/(?:#{prompts})\s*[:：]/i)
    end

    # ansible's local connection words both ends of the become handshake
    # through one builder (become_error_msg in plugins/connection/local.py):
    # the reason, the extra "or become password prompt" tail su adds when a
    # password was configured but never sent, then whichever streams the
    # handshake had already collected.
    def self.su_become_error_message(reason : String, stdout : String, stderr : String, become_password : String?) : String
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
    def self.su_become_timeout_result(stdout : String, stderr : String, become_password : String?) : JSON::Any
      JSON.parse({
        "changed"                   => false,
        "failed"                    => true,
        "msg"                       => su_become_error_message("Timed out", stdout, stderr, become_password),
        "unreachable"               => true,
        "_ansible_become_handshake" => true,
        "_ansible_raise_escape"     => true,
      }.to_json)
    end

    # The handshake ended without a marker: su exited first (unknown
    # become_user, a broken su), or it prompted for a second password after
    # the first was sent. ansible raises a plain AnsibleError for both, so
    # the task FAILS (exit 2) - unlike the timeout above, which the local
    # connection raises as a connection failure.
    def self.su_become_failure_result(reason : String, stdout : String, stderr : String, become_password : String?) : JSON::Any
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => su_become_error_message(reason, stdout, stderr, become_password),
        "_connection_failure"   => true,
        "_ansible_raise_escape" => true,
      }.to_json)
    end

    # Whether any task of *play* (play-level inheritance already folded
    # into each Task) carries a `port:` keyword. See the skip site in
    # batch_upload_plugins_for_playbook.
    private def self.play_uses_port_keyword?(play : Play) : Bool
      port_keyword_in_tasks?(play.tasks)
    end

    private def self.port_keyword_in_tasks?(tasks : Array(Task)) : Bool
      tasks.any? do |task|
        !task.port.nil? || !task.port_expr.nil? || !task.port_invalid.nil? ||
          port_keyword_in_tasks?(task.block_tasks || [] of Task) ||
          port_keyword_in_tasks?(task.rescue_tasks || [] of Task) ||
          port_keyword_in_tasks?(task.always_tasks || [] of Task)
      end
    end

    # Pre-upload all plugins needed for a playbook to all remote hosts
    # This is called once before task execution begins
    # Much more efficient than uploading plugins one at a time during execution
    #
    # Returns host name -> the SSH transport's own error detail for every
    # host the pass could not reach. It deliberately does NOT print the
    # UNREACHABLE! fatal line itself: ansible-playbook reports an
    # unreachable host only at the task that fails (the implicit Gathering
    # Facts task, or the play's first task when the play doesn't gather),
    # under that task's banner - a fatal printed here came out BEFORE the
    # `PLAY [` banner and a second time at the task (live-verified vs
    # ansible-core 2.19.11). The task-level reporting paths consume the
    # returned details via TaskExecutor's `unreachable_ssh_errors` so the
    # fatal line carries the real ssh error instead of a bare connection
    # host.
    def self.batch_upload_plugins_for_playbook(
      playbook : Playbook,
      inventory : Inventory,
      forks : Int32 = 5,
      limit : String? = nil,
    ) : Hash(String, String)
      # One module-name set PER PLAY, not one for the whole playbook: a
      # host only ever runs the tasks of the plays that include it, so
      # staging another play's modules on it was wasted work at best. At
      # worst - an external plugin with no binary for that host's platform
      # - it reported a `fatal:` FAILED for a host that never ran the
      # plugin at all (issue #1756).
      play_plugins = playbook.plays.map do |play|
        plugins = Set(String).new
        collect_required_plugins(play.tasks, plugins)

        # Handlers are deliberately NOT collected here, unlike tasks:.
        # They run at the end of the play (or at a `meta: flush_handlers`),
        # and every remote dispatch uploads its own binary lazily through
        # ensure_uploaded, so eager collection buys at most one round trip
        # per module that ONLY a handler uses. What it costs is a real
        # divergence: a handler using a remote-only module (ping:) made
        # this pass ssh to a play host whose every task delegates away,
        # book that host UNREACHABLE before any task ran, and swallow the
        # delegated task ansible-playbook runs happily - ansible only
        # dials the host at the handler, and fails the handler there
        # (issue #1687). The handler's own dispatch now does exactly
        # that: an unreachable host fails the handler, with the handler's
        # banner and the handler's Origin block. It also keeps a handler's
        # pseudo-modules (`include_tasks:`, `block:`, ...) out of
        # get_local_plugin_path entirely - walking them is what crashed
        # outright for geerlingguy.jenkins's own include_tasks: handler.

        # Facts are gathered at the start of THIS play, so only its hosts
        # need the facts plugin.
        plugins.add("facts") if play.gather_facts?
        plugins
      end

      return {} of String => String if play_plugins.all?(&.empty?)

      # Collect one upload target per EFFECTIVE CONNECTION SPEC, not per
      # host: a play's own vars: can move the connection away from the
      # inventory's settings (ansible_user/ansible_port/... - play vars
      # outrank inventory host vars, live-verified), and the staging dir
      # is per-user, so plugins must be staged where the tasks will
      # actually execute and under the user they will run as.
      remote_hosts = [] of {host: Host, conn: ConnectionSettings}
      host_keys_seen = Set(String).new
      # Per-spec: the settings to upload under, and every (host, play)
      # that contributed it - with whether THAT play contains any task
      # carrying its own connection vars. A failed eager upload marks a
      # host unreachable only when no contributing play could route
      # around it through a task-level override; the per-task dispatch
      # then reports the real failure shape itself.
      spec_conns = Hash(String, ConnectionSettings).new
      spec_contributions = Hash(String, Array({String, Bool})).new
      # The module names each spec will actually be asked to run: the union
      # of the plugin sets of the plays that contributed it.
      spec_plugins = Hash(String, Set(String)).new

      # --limit restricts every play's hosts to the intersection with the
      # subset (ansible-playbook only ever connects to the limited hosts),
      # so this eager pass must not reach past it either: uploading to an
      # out-of-limit host contacted it, stalled the run on a blackhole
      # address and pre-marked it unreachable so the recap listed it
      # (live-verified vs ansible-core 2.21.6, issue #1411).
      limit_names = limit.try { |pattern| inventory.get_hosts(pattern).map(&.name).to_set }

      # The playbook-adjacent `connection_plugins/` Ansible's loader
      # registers for the run's basedir - the same magic var the
      # per-task connection decisions carry.
      playbook_dir = File.dirname(File.expand_path(playbook.path))

      playbook.plays.each_with_index do |play, play_index|
        hosts = inventory.get_hosts(play.hosts.to_s)
        if names = limit_names
          hosts = hosts.select { |host| names.includes?(host.name) }
        end

        # A `port:` keyword (play/block/task scope) makes the play's
        # connection per-TASK: real's connection plugin resolves the port
        # from each task's own inherited field, and its transfer of the
        # module happens over that same connection. This pass stages the
        # whole play's modules over ONE connection before any task runs, so
        # it would dial the inventory/default port and pre-mark a reachable
        # host unreachable - the exact mismatch the per-task dispatch avoids
        # through ConnectionSettings::KEYWORD_PORT_VAR. Skip the eager pass
        # for such a play and let every task's lazy upload carry the port.
        next if play_uses_port_keyword?(play)

        hosts.each do |host|
          role_default_conn = play.all_role_defaults["ansible_connection"]?.try(&.as_s?)
          # Skip localhost. Checked against the HOST's own inventory
          # vars only, not any individual task's connection: override -
          # this pass runs once per play, before any task is even
          # looked at, aggregating every module the whole play might
          # need against every host. A play whose ONLY use of some
          # module is via a task-level `connection: local` override
          # (see Task#connection / TaskExecutor#build_vars_context)
          # still eagerly uploads that module to the real remote host
          # here, unnecessarily - harmless when the host is actually
          # reachable (the per-task dispatch still correctly runs
          # locally once execution reaches that task), but means a
          # genuinely unreachable host can hang HERE, before ever
          # reaching the task that would've run locally instead. Real-
          # world impact is low (a play targeting an unreachable host
          # generally has other, non-overridden tasks that would fail
          # identically anyway) - documented rather than fixed, since
          # correctly scoping this pass to "does EVERY use of this
          # module for this host happen under a local override" needs
          # a full pass over every play's tasks up front, not just
          # their hosts:.
          # The PLAY's effective connection spec, including -e extra vars
          # (resolve_play reads RunOptions.extra_vars). Resolved before the
          # local/not-found skips so `-e ansible_connection=local` and
          # `-e ansible_connection=amazon.aws.aws_ssm` take effect here,
          # where no TaskExecutor vars context exists yet.
          conn = ConnectionSettings.resolve_play(host, play.vars)
          next if conn.connection_type.try { |name| ConnectionTypes.local?(name) }
          next if local_connection?(host, host.vars, playbook_dir)
          # The play's own `connection: local` keyword routes every task
          # (and the fact gather) through the controller, so an eager SSH
          # upload here would try to reach a host the play never needs to
          # reach - an ssh-unreachable target hung the whole play here,
          # before the local task that would have succeeded. Only fills
          # where no ansible_connection var does: inventory/play vars
          # outrank the play keyword in Ansible's vars-vs-keyword rule.
          # A custom connection plugin whose class derives from Ansible's
          # local connection counts here too (issue #1457).
          next if play.connection.try { |conn_type| connection_plugin_transport(conn_type, playbook_dir) == "local" } &&
                  !host.vars.has_key?("ansible_connection") &&
                  !play.vars.has_key?("ansible_connection")

          # Role defaults are visible play-wide in Ansible (compiled
          # before any task runs) and sit below the host's own inventory
          # vars, so a leaked `ansible_connection: local` routes the
          # whole play - the implicit gather included - through the
          # controller exactly like the play keyword above. Without this
          # the eager upload still ssh'd out for such a host and could
          # pre-mark it unreachable before the (local) gather ever ran -
          # found as the resolvable twin of issue #811's network_cli
          # case while testing that fix.
          next if !host.vars.has_key?("ansible_connection") &&
                  role_default_conn.try { |conn_type| connection_plugin_transport(conn_type, playbook_dir) == "local" }

          # A host whose ansible_connection resolves to no connection
          # plugin (Ansible would fail every task with "the
          # connection plugin 'X' was not found") must NOT enter this
          # pre-upload pass: attempting the eager SSH upload reported a
          # bogus pre-run UNREACHABLE ("Failed to upload ... ssh:
          # connect refused") that marked the host unreachable before a
          # single task ran, swallowing the per-task connection failure
          # entirely. Skipped here, so execution reaches the per-task
          # check (execute_task_once) and fails tasks the way
          # Ansible does.
          #
          # Role defaults are visible play-wide in Ansible (compiled
          # before any task runs, the implicit gather included) and sit
          # below the host's own inventory vars but above the play's
          # `connection:` keyword - the same layered effective
          # connection the implicit gather resolves (see
          # TaskExecutor#gather_facts_for_host_measured). Without the
          # middle layer here, vinealvees.general_configs (issue #811,
          # defaults set ansible_connection: network_cli) had its eager
          # upload ssh out as the controller's own user (no askpass
          # helper) and pre-mark the host unreachable before the gather
          # could fail with the connection-resolution error. A plugin this
          # engine CANNOT execute (a Python connection plugin, see
          # connection_plugin_unsupported?) takes the same skip: the eager
          # upload would reach the host over SSH - the transport the
          # failing task must not use - and could pre-mark it UNREACHABLE
          # before the per-task check reported the real failure.
          #
          # `conn.connection_type` is the PLAY's effective value (extra
          # vars > play vars > inventory host vars), so a connection name
          # set in the play's own `vars:` - a play-var ansible_connection
          # is the ordinary way to pin a Windows play to winrm - takes
          # the skip too. Without it that name was not in this list, the
          # eager upload dialled ssh anyway and pre-marked the host
          # UNREACHABLE before the gather could report the refusal
          # (issue #2881).
          next if [conn.connection_type,
                   host.vars["ansible_connection"]?.try(&.as_s?),
                   role_default_conn,
                   play.connection,
                   RunOptions.extra_vars["ansible_connection"]?.try(&.as_s?)].compact.any? { |conn_type| connection_plugin_not_found?(conn_type, playbook_dir) || connection_plugin_unsupported?(conn_type, playbook_dir) }

          # Deduplicate by connection details - the PLAY's effective
          # spec (extra vars > play vars > inventory host vars for the
          # connection keys, matching the executor's own precedence), so
          # a play-level `vars: {ansible_port: ...}` stages the plugins
          # where its tasks will really connect.
          host_key = conn.spec_key

          unless host_keys_seen.includes?(host_key)
            remote_hosts << {host: host, conn: conn}
            host_keys_seen.add(host_key)
            spec_conns[host_key] = conn
            spec_contributions[host_key] = [] of {String, Bool}
          end
          spec_contributions[host_key] << {host.name,
                                           play_tasks_have_connection_override?(play.tasks) || play_tasks_have_connection_override?(play.handlers)}
          (spec_plugins[host_key] ||= Set(String).new).concat(play_plugins[play_index])
        end
      end

      return {} of String => String if remote_hosts.empty?

      puts "Preparing plugins for remote execution...".colorize(:cyan) if @@verbose

      # Every spec's own set, unioned: used only to pre-warm the local
      # digest cache below.
      all_plugins = Set(String).new
      spec_plugins.each_value { |plugins| all_plugins.concat(plugins) }

      # Pre-seed every host's uploaded-plugin set and the local digest
      # cache *before* spawning anything, so each fiber below only reads
      # shared structures or writes its own disjoint key - the same
      # pre-seeding TaskExecutor#initialize does for @results/@facts.
      # Nothing here can race under cooperative scheduling anyway, but
      # pre-seeding removes the question entirely.
      spec_conns.each_value do |conn|
        @@uploaded_plugins[conn.spec_key] ||= Set(String).new
        # The pre-pass runs before any per-task dispatch, so nothing has
        # registered this spec's connection password yet - without it the
        # upload's ssh would hit a password prompt with no askpass helper
        # configured and die with "exec(/usr/bin/ssh-askpass)". The same
        # registration ensure_uploaded performs per task.
        if conn_password = conn.password
          SSHManager.register_connection_password(conn.conn_host, conn.user, conn.port, conn_password)
        end
      end
      all_plugins.each do |plugin_name|
        # An external plugin (issue #1755) may exist ONLY as a per-platform
        # build (plugins-<key>/), and which binary this is cannot be known
        # until each host's own upload probes its platform. Resolving one
        # here without that platform would raise a false not-found for a
        # perfectly good arch-specific plugin; upload_plugins_to_host
        # resolves and digests it per host instead.
        next if runtime_plugin?(plugin_name)
        cached_md5(get_local_plugin_path(plugin_name))
      end
      # Each host's uploads are entirely disjoint and order-independent,
      # so they run concurrently through the same bounded-fiber Channel
      # gate gather_facts_for_all_hosts and the --forks per-task fan-out
      # use. This loop runs before both of them and is the first thing a
      # user waits on: serially it cost one SSH round trip per host even
      # on a fully warm run.
      max_parallel = Math.min(remote_hosts.size, forks)
      max_parallel = 1 if max_parallel < 1
      gate = Channel(Nil).new(max_parallel)
      max_parallel.times { gate.send(nil) }
      done = Channel(Nil).new
      buffers = Hash(String, IO::Memory).new
      failures = Hash(String, Exception).new

      remote_hosts.each do |entry|
        spawn do
          gate.receive
          buffer = IO::Memory.new
          OutputRouting.redirect_current_fiber_to(buffer)
          begin
            upload_plugins_to_host(entry[:host], spec_plugins[entry[:conn].spec_key].to_a, entry[:conn])
          rescue ex
            # Captured rather than left to propagate: an exception
            # escaping a spawned fiber takes the whole process down with
            # an "Unhandled exception in spawn" trace, and *which* host
            # reported first would depend on scheduling. Re-raised below
            # in deterministic order instead, so this still fails the run
            # exactly as the old serial loop did.
            failures[entry[:conn].spec_key] = ex
          ensure
            OutputRouting.clear_current_fiber_redirect
          end
          buffers[entry[:conn].spec_key] = buffer
        ensure
          gate.send(nil)
          done.send(nil)
        end
      end

      remote_hosts.size.times { done.receive }

      # Flushed in remote_hosts order only after every fiber has finished,
      # so concurrent hosts' progress lines never interleave.
      remote_hosts.each do |entry|
        if buffer = buffers[entry[:conn].spec_key]?
          print buffer.to_s
        end
      end

      # An upload failure means the host could not be reached at all
      # ON THAT SPEC. Previously this re-raised, and nothing up the call
      # chain caught it - so ONE unreachable host in an inventory killed
      # the whole process with a raw Crystal stack trace, no recap at
      # all, and the results of every reachable host were lost.
      # ansible-playbook reports the host UNREACHABLE!, keeps going for
      # the others, and exits 4. Returning the names lets the caller do
      # the same.
      #
      # The UNREACHABLE! fatal line itself is NOT printed here: it used
      # to come out before the first `PLAY [` banner (this pass runs
      # before any play executes) and then again from the task-level
      # unreachable report - ansible-playbook prints it exactly once,
      # under the failing task's banner, with the ssh transport's own
      # error text in the msg. The extracted detail (the `ssh: ...`
      # portion of the upload error; the raw message leads with this
      # pass's own "Failed to upload <local> to <remote>: " prefix) is
      # returned per host so the task-level paths can embed it.
      #
      # One spec backs every host that resolved to it, so a failed
      # upload is fanned out over the spec's contributing hosts -
      # EXCEPT for hosts contributed by a play whose tasks carry their
      # own connection vars: the override task may connect through a
      # completely different spec, so pre-marking the host unreachable
      # here would swallow a task real ansible-playbook runs
      # successfully (a task-level ansible_port to a reachable port
      # while the inventory port is dead). Those hosts stay in and let
      # the per-task dispatch produce the real failure shape.
      unreachable = {} of String => String
      remote_hosts.each do |entry|
        next unless ex = failures[entry[:conn].spec_key]?
        spec_contributions[entry[:conn].spec_key].each do |(host_name, has_override)|
          next if has_override
          if ex.is_a?(PluginUnavailableError)
            # NOT a reachability problem - the host answered, the controller
            # just has no binaries it can run on it. Booking it as
            # UNREACHABLE would send someone debugging ssh AND mask the real
            # reason on every later task (the facts pass reports excluded
            # hosts with a generic "Failed to connect" line). It is not
            # printed either: ansible has no eager pass, so a host that
            # never runs the plugin (a different play, a skipped task, a
            # deferred when:) printed nothing - this pass used to emit a
            # task-style `fatal:` line before the first PLAY banner for
            # that host while the recap still said failed=0 (issue #1756).
            # The host stays IN the play, and the dispatch that really needs
            # the binary fails its own task with the same message via the
            # typed rescues on every dispatch path - the only case ansible
            # itself reports.
            next
          end
          if ex.is_a?(SshCommandNotExecutableError)
            # Same leave-the-host-in model: the ssh command line cannot be
            # executed on the controller, which ansible books a per-task
            # FAILED (exit 2), not an UNREACHABLE (issue #1683) - skipping
            # the unreachable booking lets the first task's dispatch hit
            # the same upload failure and produce that shape.
            next
          end
          next if unreachable.has_key?(host_name)
          message = ex.message.to_s
          # The FULL transport error, not its first line: ansible's
          # unreachable msg embeds the ssh client's whole stderr block
          # (issue #1683) - the report layer's ssh_transport_detail strips
          # this pass's own "Failed to upload <local> to <remote>: "
          # framing and the scp session-close tail from it.
          detail = message.strip
          unreachable[host_name] = detail
        end
      end

      puts "" if @@verbose
      unreachable
    end

    # Walks *tasks*, adding every real plugin module name to *required*,
    # recursing into block:/rescue:/always: nested lists so plugins used
    # only inside a block still get pre-uploaded. block?/include_tasks?/
    # include_role? tasks are pseudo-modules ("_block"/"_include_tasks"/
    # "_include_role") with no corresponding plugin binary - previously
    # added to the required set unconditionally, which crashed
    # get_local_plugin_path outright for any playbook with a block: task
    # targeting a real remote host (never caught before: every existing
    # block: fixture in this repo happens to run against a local
    # connection, which never reaches this code path at all).
    # include_tasks:/include_role: are deliberately not recursed into -
    # their contents are only known at runtime (the file/role may be
    # templated), so plugins used exclusively inside one aren't
    # pre-uploaded; a known, narrower limitation, not a regression from
    # this fix.
    # Does any task in this list (recursing through block/rescue/always,
    # the same shape collect_required_plugins walks) carry its own SSH
    # connection variables in task.vars? Block vars are merged into
    # member tasks' task.vars by the parser, so a block-level
    # `vars: {ansible_user: ...}` reads as a task-level one here too.
    private def self.play_tasks_have_connection_override?(tasks : Array(Task)) : Bool
      tasks.each do |task|
        return true if ConnectionSettings::CONNECTION_VAR_KEYS.any? { |key| task.vars.has_key?(key) }
        return true if (bt = task.block_tasks) && play_tasks_have_connection_override?(bt)
        return true if (rt = task.rescue_tasks) && play_tasks_have_connection_override?(rt)
        return true if (at = task.always_tasks) && play_tasks_have_connection_override?(at)
      end
      false
    end

    # Returns true once *tasks* (in document order) reaches a task that
    # waits for the connection, so the caller must stop collecting for
    # the rest of that play.
    #
    # Ansible transfers each module lazily, at the task that runs it, so
    # a `wait_for_connection:` (the "just booted a fresh server" idiom)
    # gets to retry an unreachable host. This eager pass runs before ANY
    # task, so collecting a module that appears AFTER the wait uploaded
    # it up front and connected to the not-yet-reachable host, booking it
    # UNREACHABLE before the wait could run - krikri failed in 0s where
    # ansible-core 2.21.6 waited out `timeout:` and failed with "timed
    # out waiting for ping module test" (issue #2794). Skip everything
    # after the barrier (nested blocks and later tasks alike); those
    # modules upload lazily on first dispatch (ensure_uploaded), exactly
    # as ansible does. `reboot:` is the same barrier: it deliberately
    # takes the connection down for the tasks that follow.
    private def self.collect_required_plugins(tasks : Array(Task), required : Set(String)) : Bool
      tasks.each do |task|
        if task.block?
          return true if collect_required_plugins(task.block_tasks || [] of Task, required)
          return true if (rt = task.rescue_tasks) && collect_required_plugins(rt, required)
          return true if (at = task.always_tasks) && collect_required_plugins(at, required)
          next
        end

        return true if connection_wait_barrier?(task)

        # meta: (task.meta?) is another pseudo-module ("_meta", no
        # corresponding plugin binary) alongside the others already
        # excluded here - real crash found benchmarking robertdebock's
        # own roles over a genuine remote SSH host (round 18): every
        # prior use of `meta: clear_facts` in this engine's own specs
        # ran against `localhost`, which skips this whole pre-upload
        # path entirely (remote_hosts stays empty), so "_meta" being
        # added to required_plugins here never actually got looked up
        # as a real plugin binary until a real remote host exercised it -
        # `get_local_plugin_path("_meta")` then raised outright, crashing
        # the whole run before a single task executed.
        next if task.include_tasks? || task.include_role? || task.include_vars? || task.validate_argument_spec? || task.meta?

        # raw: runs over the connection itself (TaskExecutor's
        # execute_raw_direct), so it needs no plugin binary on the target
        # - and uploading one is exactly what breaks its purpose: a host
        # that cannot run modules yet must still accept
        # `raw: apt-get install -y python3` (issue #2795). The alias
        # resolution would otherwise collect the shell binary here and
        # fail the whole pre-upload pass before any task ran.
        next if PlaybookParser::RAW_ACTION_MODULES.includes?(task.action_name || task.module_name)

        # unavailable_module (see Task's own doc) has no plugin binary by
        # definition - it's unconditionally skipped at run time via
        # when_passes?, so pre-uploading it would crash the same way the
        # pseudo-modules above used to: get_local_plugin_path would raise
        # "Plugin binary not found" for a module this engine never built
        # (found live benchmarking round171's robertdebock.php - apache2_
        # module - right after unavailable_module started keeping these
        # tasks instead of dropping them at parse time).
        next if task.unavailable_module

        # templated_action (Task's own doc; set when a dict-form
        # `action: {module: "{{ ansible_pkg_mgr }}"}` - or an equivalent
        # bare-string form - templates the MODULE NAME itself, not just
        # its params) has no real name to look up a plugin binary for
        # until TaskExecutor#resolve_templated_action renders it against
        # a specific host's own gathered facts at run time - task.
        # module_name here is still the literal unrendered "{{ ... }}"
        # text. Same crash shape as unavailable_module above:
        # get_local_plugin_path("{{ ansible_pkg_mgr }}") raised outright
        # ("Plugin binary not found: {{ ansible_pkg_mgr }}"), crashing
        # the whole run before a single task executed - found live via
        # cchurch.admin-users (round 811129), whose "ensure sudo package
        # is installed" task dispatches to whichever of apt:/dnf:/yum:
        # ansible_pkg_mgr resolves to per host.
        next if task.templated_action

        # ansible.builtin.reboot has no plugin binary at all (see
        # TaskExecutor#execute_reboot's own comment - it can't run ON
        # the target, since the target is about to reboot). Same crash
        # shape as the "_meta"/"_include_tasks" pseudo-modules above if
        # left in required_plugins: get_local_plugin_path("reboot") would
        # raise outright the first time a real remote host used it.
        next if task.module_name == "ansible.builtin.reboot"

        # group_by:/set_stats: have no plugin binary at all - both are
        # handled entirely controller-side (group_by: mutates the shared
        # Inventory, set_stats: writes the final-recap accumulator), the
        # same category as reboot: above. Same crash shape if left in
        # required_plugins: get_local_plugin_path would raise "Plugin
        # binary not found" the first time a non-local host used either.
        next if task.module_name == "ansible.builtin.group_by" ||
                task.module_name == "ansible.builtin.set_stats"

        # debug:/assert:/fail:/set_fact:/pause:/synchronize: - now controller-side
        # action plugins that always produce the whole result themselves
        # (see ActionPluginManager::CONTROLLER_ONLY_MODULES) - no module
        # ever runs, local or remote, so pre-uploading their binaries to
        # a remote host was pure waste. Their binaries stay built for
        # `--async`/manual invocation, just never added to a remote
        # host's required-plugins set.
        next if ActionPluginManager.skips_module_dispatch?(task.module_name)

        # A controller-only plugin (fetch, wait_for_connection - see
        # CONTROLLER_ONLY_PLUGINS' own comment) never runs on the
        # remote host at all, so pre-uploading its binary there was
        # pure waste for fetch and actively WRONG for
        # wait_for_connection specifically: this whole batch-upload
        # pass runs once, up front, before any task executes - forcing
        # an SSH connection+upload attempt against a host
        # wait_for_connection: exists specifically to handle being
        # temporarily UNREACHABLE (the "just triggered a reboot" idiom)
        # defeats its entire purpose, failing the play outright with
        # "Failed to upload ... Connection reset by peer" the instant
        # the connection is actually down, before the task that would
        # have waited for it patiently ever got a chance to run.
        next if controller_only?(task.module_name)

        # delegate_to: - a delegated task's module never dispatches through
        # the ORIGIN host's connection (Ansible transfers a module to
        # wherever it actually executes, lazily, and a delegate never
        # borrows the origin's connection plugin), so pre-uploading its
        # binary to the origin was not just waste: an origin that is
        # unreachable got marked UNREACHABLE here before any task ran,
        # and every task then reported unreachable WITHOUT its own
        # `when:` ever being evaluated - where Ansible happily skips the
        # when:-false delegated tasks and runs the when:-true ones on the
        # delegate (guidugli.firewall's detect_sshd_port prologue, issue
        # #352: `wait_for ... delegate_to: localhost` guarded by
        # `when: ansible_connection | default('ssh') in [...]` on a play
        # whose origin host is down, which is exactly the situation that
        # prologue exists to detect). A remote delegate's own upload
        # happens lazily at its first dispatch (ensure_uploaded), where a
        # transport failure fails that one task the way Ansible does
        # instead of poisoning the whole host up front.
        next if task.delegate_to

        required.add(simple_plugin_name(task.module_name))
      end
      false
    end

    # The modules that deliberately break the current connection (see
    # collect_required_plugins' own comment): everything after one must
    # upload lazily at its task, as ansible does.
    private def self.connection_wait_barrier?(task : Task) : Bool
      task.module_name.in?("wait_for_connection", "ansible.builtin.wait_for_connection",
        "reboot", "ansible.builtin.reboot")
    end

    # Strips the FQCN collection prefix a module name may carry
    # (`ansible.builtin.debug` -> `debug`) down to the bare name used to
    # look up both the plugin binary and the upload/full-vars predicates
    # below. Shared rather than inlined per call site (was duplicated
    # once already, in collect_required_plugins, before this extraction).
    def self.simple_plugin_name(module_name : String) : String
      # The pattern lives in RuntimePluginRegistry so the external-plugin
      # namespace ban (issue #1755) cannot drift from what is stripped
      # here. Its dots are escaped now: the unescaped `community.` used to
      # also match `communityXgeneral.`.
      module_name.sub(RuntimePluginRegistry::STRIPPED_NAMESPACE, "")
    end

    # Plugins that actually read the "vars" field of their config JSON -
    # everything else only ever reads the connection keys BasePlugin
    # itself pulls out (WIRE_VAR_KEYS below: ansible_connection/
    # ansible_host/ansible_ssh_private_key_file/ansible_private_key_file/
    # ansible_ssh_*_args),
    # confirmed by
    # `grep -l '@vars\[' plugins/*.cr` -> debug.cr and assert.cr only
    # (debug: `msg: "{{ var }}"` needs live lookup against the full vars
    # context; assert: `that:` conditions evaluate against it the same
    # way `when:` does) - plus the dnf-family wrappers, which get just the
    # single pkg_mgr fact they need through build_plugin_config's own
    # carve-out, not the full context (see RpmPackage's backend resolution).
    # Everyone else gets a pruned config instead of
    # the full vars_context - see build_plugin_config's use of this.
    # Unreachable on the normal execution path, and kept only as the
    # explicit statement of the rule: `debug`/`assert` are the only
    # modules that read the vars context inside the plugin process, and
    # both are controller-side action plugins
    # (`ActionPluginManager::CONTROLLER_ONLY_MODULES`), so neither ever
    # reaches a module dispatch. Removing this would make
    # `build_plugin_config`'s pruning look unconditional and invite
    # someone to "simplify" it into always sending the full context.
    NEEDS_FULL_VARS = Set{"debug", "assert"}

    def self.needs_full_vars?(module_name : String) : Bool
      NEEDS_FULL_VARS.includes?(simple_plugin_name(module_name))
    end

    # The `vars` payload of every pruned (non-full-vars) plugin config -
    # what build_plugin_config sends over the wire instead of the whole
    # vars context.
    #
    # It must be enough, together with the config's own `host` entry, for
    # the plugin PROCESS to resolve the same ConnectionSettings its own
    # SSH calls dial with: the ansible_ssh_* args are the load-bearing
    # half of issue #2 - a controller-only plugin (fetch's remote read,
    # wait_for_connection's connection probe) runs as its own process and
    # dials back out over ssh itself, so without ansible_ssh_common_args/
    # ansible_ssh_extra_args in here its transport resolved an empty
    # args list and ssh walked every agent identity instead of honoring
    # `-o IdentitiesOnly=yes` ("Too many authentication failures").
    # ansible_user/ansible_port/ansible_host do NOT need to repeat here:
    # build_plugin_config writes their resolved values into the `host`
    # entry ConnectionSettings falls back to.
    #
    # Deliberately NOT the password keys (ansible_password/
    # ansible_ssh_pass/...): this JSON is also what crosses the wire to
    # the REMOTE plugin binary, and a controller credential must not be
    # shipped to the target - remote dispatch never dials out, so it has
    # no use for one anyway. A controller-only plugin with PASSWORD auth
    # therefore still cannot resolve a password in-process; that gap is
    # outside issue #2's key/agent-auth scope.
    WIRE_VAR_KEYS = [
      "ansible_connection", "ansible_host",
      "ansible_ssh_private_key_file", "ansible_private_key_file",
      "ansible_ssh_common_args", "ansible_ssh_extra_args",
      # A controller-only plugin's dial-out must spawn the same ssh binary
      # the controller itself would (issue #1483); a path carries no
      # secret, so shipping it to the remote binary is harmless.
      "ansible_ssh_executable",
      # Controller-only plugins rebuild their own SSH connection and run
      # remote commands through the same shell executable (issue #3048).
      "ansible_shell_executable",
      "playbook_dir", "ansible_pkg_mgr",
      # The interpreter keys the mysql_* plugins' driver gate probes with
      # (mysql_connection.cr): a task pinning ansible_python_interpreter
      # decides which Python's driver set the gate must ask, the way real
      # ansible runs the module payload under exactly that interpreter -
      # and discovered_interpreter_python is the discovery fact the gate
      # falls back to. pip.cr documents wanting both of these from its
      # vars too (its candidate order starts with them), so forwarding
      # them here serves it the same way.
      "ansible_python_interpreter", "discovered_interpreter_python",
      # fetch's flat: false layout names the PLAY host's inventory name in
      # the destination path, and under `delegate_to:` that is not the
      # host entry's name (which carries the delegate) - see
      # FetchPlugin#dest_host_name / issue #1502.
      "inventory_hostname",
    ]

    # The aws_ssm connection options a controller-only plugin's own
    # dial-out needs to resolve the same SsmSettings the executor used.
    # fetch: runs on the controller and opens its own SSM session for the
    # remote read/checksum, so without these it fell back to the public
    # AWS endpoint with no region/endpoint override and its existence
    # check failed with a misleading "remote file does not exist".
    # Non-secret values only: this JSON also crosses the session to every
    # REMOTE plugin binary (which sees ansible_connection=local and never
    # dials out, so it has no use for them either).
    SSM_WIRE_VAR_KEYS = [
      "ansible_aws_ssm_instance_id",
      "ansible_aws_ssm_region",
      "ansible_aws_ssm_profile",
      "ansible_aws_ssm_document",
      "ansible_aws_ssm_timeout",
      "ansible_aws_ssm_retries",
      "ansible_aws_ssm_endpoint_url",
      "ansible_shell_type",
    ]

    # Static credentials from the connection options. Added ONLY for a
    # CONTROLLER-ONLY plugin: that config is handed to a local plugin
    # process on stdin. A remote plugin's config crosses the session, and
    # a controller credential must never be shipped there - the same rule
    # that keeps the SSH password keys out of WIRE_VAR_KEYS.
    SSM_CREDENTIAL_WIRE_VAR_KEYS = [
      "ansible_aws_ssm_access_key_id",
      "ansible_aws_ssm_secret_access_key",
      "ansible_aws_ssm_session_token",
      "aws_access_key_id",
      "aws_secret_access_key",
    ]

    # Same @@local_md5_cache contract (computed once per distinct local
    # file per process), but aware that build.sh's fat plugin binary
    # means many DIFFERENT plugin names now resolve to the SAME
    # underlying file (hardlinked, see build_fat_plugin's own comment in
    # build.sh) - a naive per-path cache still re-hashes that one file
    # once per name (measured: 81 `md5sum` calls against the same ~15 MB
    # fat binary took ~1.6s real time - real, avoidable cost before any
    # SSH round trip even starts). `File.same?` (a cheap stat-based
    # device+inode comparison, no file content read) checks the small
    # set of already-seen DISTINCT files first; only a genuinely new file
    # pays the real `Digest::MD5` read.
    private def self.cached_md5(path : String) : String
      if md5 = @@local_md5_cache[path]?
        return md5
      end

      @@local_md5_representatives.each do |repr_path, repr_md5|
        if File.same?(path, repr_path)
          @@local_md5_cache[path] = repr_md5
          return repr_md5
        end
      end

      md5 = Digest::MD5.new.file(path).hexfinal
      @@local_md5_cache[path] = md5
      @@local_md5_representatives[path] = md5
      md5
    end

    # Upload a set of plugins to a specific host.
    #
    # Collapsed to 3 SSH round trips total (was 2N+1): one to mkdir +
    # dump every existing remote .md5 in one pass, one rsync/scp transfer
    # for whatever needs uploading, one to write all the new .md5 files.
    private def self.upload_plugins_to_host(host : Host, plugin_names : Array(String), conn : ConnectionSettings? = nil) : Nil
      # Connection settings default to the HOST's own inventory-level
      # view (the pre-upload pass has no per-task vars); a per-task
      # caller (ensure_uploaded/recover_*) hands in the task's effective
      # settings so an upload for a task-level ansible_user/port lands
      # on that connection and is cached under ITS spec key.
      conn ||= ConnectionSettings.resolve(host, host.vars)
      connection_host = conn.conn_host
      host_key = conn.spec_key
      user = conn.user
      staging_user = conn.staging_user
      identity_file = conn.identity_file
      extra_args = conn.ssh_extra_options

      # Initialize plugin cache for this host
      @@uploaded_plugins[host_key] ||= Set(String).new

      staging_dir = remote_plugin_dir(staging_user)

      candidates = plugin_names.reject { |name| @@uploaded_plugins[host_key].includes?(name) }
      return if candidates.empty?

      # Item 6a: a previous run already verified these exact binaries on
      # this host, so skip the listing round trip entirely. If that
      # belief turns out to be wrong, #recover_missing_plugin! catches
      # it at dispatch time and re-uploads - which is what makes this an
      # optimization rather than a correctness bug.
      if host_state_satisfies?(host_key, candidates)
        candidates.each { |name| @@uploaded_plugins[host_key].add(name) }
        return
      end

      # Round trip 1: create the staging hierarchy and dump every existing
      # remote .md5 in one pass, so we don't need one `cat` per plugin to
      # check it. The creation is HARDENED, not a bare mkdir: /var/tmp is
      # sticky-world, so a pre-existing foreign-owned or symlinked
      # component means a local user planted (or could plant) binaries
      # here - fail the run loudly rather than execute anything from it.
      # On a clean host the checks are two stat calls; mode 0711 keeps the
      # dir traversable for a `become_user:` exec but never listable or
      # writable by anyone but the connecting user.
      staging_base = File.dirname(staging_dir)
      q_dir = shell_single_quote(staging_dir)
      q_base = shell_single_quote(staging_base)
      list_script = <<-SCRIPT
        for D in #{q_base} #{q_dir}; do
          if [ -L "$D" ] || { [ -e "$D" ] && [ "$(stat -c %u "$D")" != "$(id -u)" ]; }; then
            echo "KRIKRI-STAGING-UNSAFE: #{q_base} is foreign-owned (owner uid $(stat -c %u "$D" 2>/dev/null), connecting user uid $(id -u)) or a symlink on this host" >&2
            exit 75
          fi
        done
        mkdir -p #{q_dir}
        for D in #{q_base} #{q_dir}; do
          if [ "$(stat -c %u "$D")" != "$(id -u)" ]; then
            echo "KRIKRI-STAGING-UNSAFE: #{q_base} changed owner mid-setup (now owner uid $(stat -c %u "$D" 2>/dev/null), connecting user uid $(id -u))" >&2
            exit 75
          fi
          chmod 711 "$D"
        done
        for f in #{q_dir}/*.md5; do
          [ -f "$f" ] && echo "$(basename "$f" .md5) $(cat "$f")"
        done
        # Issue #1 (arch awareness): probe the target's CPU architecture
        # on the SSH channel this round trip already opened - the marker
        # prefix can't collide with a "<plugin> <md5>" line above.
        echo "KRIKRI-ARCH $(uname -m 2>/dev/null)"
        echo "KRIKRI-OS $(uname -s 2>/dev/null)"
        true
        SCRIPT
      remote_md5s = Hash(String, String).new
      list_result = SSHManager.exec_script(connection_host, user, list_script, conn.port, identity_file: identity_file, extra_args: extra_args, ssh_executable: conn.ssh_executable, connection: conn)
      if list_result[:exit_code] == 75
        # Ownership alone cannot tell a planted tree from a benign
        # leftover: a krikri run under ANOTHER local user (a sudo'd
        # benchmark or test suite leaves its own root-tagged tree behind)
        # creates exactly the same shape. Both are refused - that is
        # CVE-2014-3498's pre-creation attack and the check must not be
        # weakened - so the message has to carry enough (who owns it,
        # what to do) for an operator to clear a stale tree themselves
        # (issue #2849: a foreign `.krikri-playbook-root-<hash>` wedged
        # every test connecting as root).
        reason = list_result[:stderr].strip
        reason = reason.sub("KRIKRI-STAGING-UNSAFE: ", "")
        reason = "a foreign-owned or symlinked staging dir" if reason.empty?
        raise "Refusing to use plugin staging dir #{staging_base} on #{connection_host}: " \
              "#{reason}. #{staging_refusal_remedy(staging_base)}"
      end
      # This listing is the task's FIRST remote operation (Ansible's
      # equivalent is the tmpdir creation exec), so a transport failure
      # here is the connection error Ansible reports - its unreachable
      # msg embeds this dial's own stderr (issue #1697). Carrying on to
      # rsync/scp instead lost it: those dials race the dead master's
      # control socket and answer "Shared connection ... closed.".
      if SSHManager.connection_level_failure?(list_result[:exit_code], list_result[:stderr], list_result[:stdout])
        # No local placeholder when both streams are empty: ansible's
        # unreachable msg carries only what ssh itself printed, so a
        # silent death leaves the "... over ssh:" tail empty (issue
        # #2106).
        detail = {list_result[:stderr], list_result[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
        raise SSHManager::SshTransportFailureError.new(detail)
      end
      target_arch : String? = nil
      target_os = ""
      list_result[:stdout]
        .each_line do |line|
          if line.starts_with?("KRIKRI-ARCH ")
            probed = normalize_arch(line.byte_slice("KRIKRI-ARCH ".size))
            target_arch = probed unless probed.empty?
          elsif line.starts_with?("KRIKRI-OS ")
            target_os = line.byte_slice("KRIKRI-OS ".size).strip
          else
            name, _, md5 = line.strip.partition(' ')
            remote_md5s[name] = md5 unless name.empty?
          end
        end
      # A target on another OS than the controller gets an "<os>-<arch>" key.
      if arch = target_arch
        target_arch = platform_key(arch, target_os)
      end
      # Remember the probe for every later call this process makes for
      # this host (and let record_host_state persist it for warm runs).
      @@host_arch[host_key] = target_arch if target_arch

      # Local digest computed exactly once per plugin *per run* (streamed,
      # not loaded fully into memory), memoized in @@local_md5_cache so a
      # second host reuses it, and reused for both the compare and the
      # eventual .md5 write.
      local_paths = Hash(String, String).new
      local_md5s = Hash(String, String).new
      candidates.each do |plugin_name|
        # The arch probed above decides WHICH local binaries get
        # compared and uploaded - a different-arch target needs the
        # plugins-<arch>/ build (or fails here with the actionable
        # PluginArchUnsupportedError, before any multi-MB upload of a
        # binary the target could never execute).
        path = get_local_plugin_path(plugin_name, target_arch)
        local_paths[plugin_name] = path
        local_md5s[plugin_name] = cached_md5(path)
      end

      plugins_to_upload = candidates.select do |plugin_name|
        remote_md5s[plugin_name]? != local_md5s[plugin_name]
      end
      (candidates - plugins_to_upload).each { |name| @@uploaded_plugins[host_key].add(name) }

      # Everything we just confirmed present is worth remembering for
      # the next run, whether or not anything needed uploading.
      verified = Hash(String, String).new
      (candidates - plugins_to_upload).each { |name| verified[name] = local_md5s[name] }
      record_host_state(host_key, verified, target_arch) unless verified.empty?

      return if plugins_to_upload.empty?

      # Most of plugins_to_upload are typically hardlinks to the same
      # local fat-plugin binary (build.sh's build_fat_plugin - see
      # get_local_plugin_path, which returns whatever real path is on
      # disk for that name, hardlink or not) and therefore share an
      # identical md5. Uploading "N module names" used to mean "N
      # transfers of that same multi-MB payload" - group by md5 first so
      # only one representative name per unique md5 actually crosses the
      # wire; every other name sharing that md5 is materialized on the
      # remote side afterward (round trip 3) via a cheap same-filesystem
      # `ln`, not a second transfer.
      #
      # That alone isn't enough for a role using include_tasks:/
      # import_role: (their contents - and therefore the modules inside
      # them - are only discovered at runtime, so PluginManager.
      # ensure_uploaded gets called separately, once per newly-discovered
      # name, each its own upload_plugins_to_host call with a single-name
      # candidate list). A grouping that only looks at THIS call's own
      # candidates never learns that an earlier, separate call already
      # uploaded byte-identical content under a different name - real bug
      # found live-benchmarking willshersystems.sshd (round-independent
      # of a correctness round, found chasing a perf number): 5 separate
      # ensure_uploaded calls for one play, each re-transferring the same
      # ~9 MB fat binary under its own new name, 8 physically distinct
      # remote copies of identical content confirmed via `ls -i` (same
      # size, different inodes) - worse than the pre-fat-binary baseline
      # for exactly this role shape. Fixed by checking round trip 1's
      # FULL remote `.md5` listing (already dumps every existing name,
      # not just this call's candidates) for a content match first - a
      # name whose md5 already exists remotely under ANY name needs no
      # transfer at all, this call or any prior one.
      remote_name_by_md5 = Hash(String, String).new
      remote_md5s.each { |name, md5| remote_name_by_md5[md5] ||= name }

      by_md5 = Hash(String, Array(String)).new { |hash, key| hash[key] = [] of String }
      plugins_to_upload.each { |name| by_md5[local_md5s[name]] << name }

      # Groups whose content has no remote match anywhere yet - these are
      # the only ones that need a real transfer; their first name becomes
      # the source every other name (in this group, or a same-md5 group
      # with no remote match) links from.
      needs_transfer = by_md5.reject { |md5, _| remote_name_by_md5.has_key?(md5) }
      representatives = needs_transfer.map { |_, names| names.first }

      if representatives.empty?
        puts "   → All #{plugins_to_upload.size} module name(s) already present remotely under a different name - linking only, no transfer".colorize(:cyan) if @@verbose
        rsync_ok = true
      else
        # Round trip 2: transfer only the representatives that genuinely
        # need it.
        puts "   → Uploading #{representatives.size} distinct plugin binar#{representatives.size == 1 ? "y" : "ies"} (#{plugins_to_upload.size} names) to #{connection_host} via rsync".colorize(:cyan) if @@verbose

        local_plugin_paths = representatives.map { |name| local_paths[name] }
        rsync_ok = SSHManager.rsync_upload_batch(
          connection_host,
          user,
          local_plugin_paths,
          staging_dir,
          conn.port,
          mode: 0o755,
          identity_file: identity_file,
          extra_args: extra_args,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )

        unless rsync_ok
          puts "   → Rsync unavailable, using scp for #{representatives.size} plugin binaries".colorize(:yellow) if @@verbose
          representatives.each do |plugin_name|
            # mode: nil - the per-file `chmod 755` this used to do was a
            # whole extra SSH round trip *per plugin* (88 of them for a
            # 44-plugin cold upload). One `chmod` for the batch is folded
            # into round trip 3 below instead.
            SSHManager.upload(
              connection_host,
              user,
              local_paths[plugin_name],
              "#{staging_dir}/#{plugin_name}",
              conn.port,
              mode: nil,
              identity_file: identity_file,
              extra_args: extra_args,
              ssh_executable: conn.ssh_executable,
              connection: conn
            )
          end
        end
      end

      # Round trip 3: materialize every non-source name from its group's
      # source - either a pre-existing remote name found above (no
      # transfer needed at all) or the freshly-uploaded representative
      # (`ln` first, since the staging dir is one directory so a
      # hardlink always applies; `cp -p` only as a fallback for whatever
      # non-POSIX-hardlink edge case might exist on an unusual remote
      # filesystem) - write every name's own .md5 (so a later run's
      # remote_md5s lookup - round trip 1 above - still matches per name,
      # not just per source), plus, on the scp path, the single chmod
      # that covers everything scp just wrote (rsync already applied
      # mode 0o755 during the transfer).
      write_script = String.build do |str|
        if !rsync_ok && !representatives.empty?
          representatives.each do |plugin_name|
            str << "chmod 755 " << Shell.single_quote("#{staging_dir}/#{plugin_name}") << "\n"
          end
        end
        by_md5.each do |md5, names|
          source = remote_name_by_md5[md5]? || names.first
          names.each do |name|
            next if name == source
            str << "ln -f " << Shell.single_quote("#{staging_dir}/#{source}") << " " << Shell.single_quote("#{staging_dir}/#{name}") << " 2>/dev/null || cp -p " << Shell.single_quote("#{staging_dir}/#{source}") << " " << Shell.single_quote("#{staging_dir}/#{name}") << "\n"
          end
        end
        plugins_to_upload.each do |plugin_name|
          str << "echo " << Shell.single_quote(local_md5s[plugin_name].to_s) << " > " << Shell.single_quote("#{staging_dir}/#{plugin_name}.md5") << "\n"
        end
      end
      SSHManager.exec_script(connection_host, user, write_script, conn.port, identity_file: identity_file, extra_args: extra_args, ssh_executable: conn.ssh_executable, connection: conn)

      plugins_to_upload.each { |name| @@uploaded_plugins[host_key].add(name) }

      # Item 6a: freshly uploaded binaries are verified-by-construction,
      # so record them too - otherwise the run after a version bump
      # would still pay the listing round trip.
      just_uploaded = Hash(String, String).new
      plugins_to_upload.each { |name| just_uploaded[name] = local_md5s[name] }
      record_host_state(host_key, just_uploaded, target_arch)

      verb = rsync_ok ? "Successfully uploaded" : "Uploaded"
      via = rsync_ok ? "" : " via scp"
      puts "   ✓ #{verb} #{representatives.size} plugin binar#{representatives.size == 1 ? "y" : "ies"} covering #{plugins_to_upload.size} module names#{via}".colorize(:green) if @@verbose
    end

    # fetch: pulls a file FROM the target TO the controller - the reverse
    # direction of every other plugin, which read/write whichever
    # filesystem they end up running on. The normal local/remote dispatch
    # below uploads a plugin binary and executes it directly ON a remote
    # target (forcing ansible_connection=local into its config so its own
    # internal filesystem calls correctly mean "the target's filesystem");
    # that's exactly backwards for fetch, which needs to run on the
    # controller and pull via BasePlugin#remote_download (SSHManager, using
    # the *original*, non-overridden host/vars) instead.
    # wait_for_connection: Ansible's own module retries the actual
    # CONNECTION ATTEMPT from the controller until it succeeds or
    # timeout: is exceeded - it exists specifically for the "just
    # rebooted the target" idiom, where the connection is DOWN when the
    # task starts. Dispatched the normal remote way (upload the plugin
    # binary, then SSH-exec it ON the target), this whole module can
    # never do its actual job: by the time its own process is running
    # at all, the very connection it's supposed to be waiting for has
    # already succeeded (needed just to get the binary there) - GROG.
    # reboot's own "Reboot host" -> "Wait for host" sequence hit exactly
    # this, failing with a generic "Plugin execution failed on remote"
    # the instant the reboot actually took the SSH connection down.
    # Controller-only (like fetch above) so it can retry the connection
    # itself via BasePlugin#remote_exec/SSHManager, the same mechanism
    # Ansible's own connection plugin retry uses.
    CONTROLLER_ONLY_PLUGINS = {"fetch", "ansible.builtin.fetch", "wait_for_connection", "ansible.builtin.wait_for_connection"}

    # Whether *plugin_name* must run on the controller regardless of the
    # target host. Exposed so callers building a config String up front
    # (see the String entry point below) can make the same local/remote
    # decision this class makes internally, and therefore know whether
    # the payload needs `ansible_connection=local` injected.
    def self.controller_only?(plugin_name : String) : Bool
      CONTROLLER_ONLY_PLUGINS.includes?(plugin_name)
    end

    # Whether a plugin invocation actually goes over SSH: everything that
    # isn't controller-only and isn't a local connection. *context_first* is
    # #local_connection?'s own flag - see its comment.
    def self.remote_execution?(plugin_name : String, host : Host, vars : Hash(String, JSON::Any),
                               context_first : Bool = false) : Bool
      !controller_only?(plugin_name) && !local_connection?(host, vars, context_first: context_first)
    end

    # String-config entry point - the one the hot paths use.
    #
    # *config* must already be the exact JSON the plugin will receive on
    # stdin, including `ansible_connection=local` inside "vars" when
    # `remote_execution?` is true (TaskExecutor builds it that way, the
    # same way #prepare_batch_step already did for the batch path).
    # *become*/*become_user* must already be resolved and validated by
    # the caller via `valid_become_user?`.
    #
    # The point of taking a String: the whole variable context used to
    # make three full passes on this path - serialize in
    # build_plugin_config, parse in execute_task_once, then dup and
    # re-serialize here - purely so one key could be injected after the
    # fact. The batch path never did that; now neither does this one.
    def self.execute_plugin(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      task_timeout : Int64? = nil,
      become_flags : String? = nil,
      daemon_scope : String? = nil,
      context_first : Bool = false,
      become_method : String? = nil,
    ) : JSON::Any
      if remote_execution?(plugin_name, host, vars, context_first)
        apply_task_end_remote_cleanup(
          execute_remote_plugin(plugin_name, config, host, vars, become, become_user, task_timeout, become_flags, daemon_scope, become_method),
          host, vars
        )
      elsif controller_only?(plugin_name)
        # A controller-only plugin (fetch, see CONTROLLER_ONLY_PLUGINS'
        # own comment) always runs unprivileged on the controller itself,
        # regardless of the task's own become: - Ansible's fetch
        # never needs local privilege escalation to write its own
        # download to disk; only the REMOTE read of a privileged source
        # file would need become, which fetch.cr's own remote_exec/
        # remote_download already handle by connecting as the inventory
        # user over SSH, entirely independent of this local process spawn.
        # Found live benchmarking round172's buluma.sosreport (connecting
        # as root already, so no become was even needed for the read, yet
        # the LOCAL fetch process spawn was still wrapped in `sudo -n -u
        # root --`, which fails outright with "sudo: a password is
        # required" on any controller account without passwordless sudo
        # configured for itself - unrelated to the actual remote target).
        execute_local_plugin(plugin_name, config, host, false, nil, nil, task_timeout, nil, daemon_scope)
      else
        execute_local_plugin(plugin_name, config, host, become, become_user, Passwords.become(vars, host), task_timeout, become_flags, daemon_scope,
          AdminUsers.resolve(vars, host.vars), become_method: become_method)
      end
    end

    # JSON::Any entry point: resolves become:/become_user: back out of the
    # config itself and injects `ansible_connection` for the remote case.
    # Retained for `__async_run`, which reads an already-serialized config
    # back from a job file and has no separate become context to pass.
    #
    # *stderr_capture* asks for the plugin process's own stderr as well:
    # Ansible's async_wrapper folds it into the job file as the result's
    # `stderr` (`if stderr: result['stderr'] = stderr`), so the only caller
    # that passes one is `__async_run` (issue #2122).
    def self.execute_plugin(
      plugin_name : String,
      config : JSON::Any,
      host : Host,
      vars : Hash(String, JSON::Any),
      *,
      stderr_capture : IO? = nil,
    ) : JSON::Any
      become, become_user, become_error = resolve_become(config)
      return become_error if become_error
      become_flags = config["become_flags"]?.try(&.as_s?)
      become_method = config["become_method"]?.try(&.as_s?)

      if remote_execution?(plugin_name, host, vars)
        execute_remote_plugin(plugin_name, with_local_connection(config), host, vars, become, become_user, nil, become_flags, nil, become_method)
      elsif controller_only?(plugin_name)
        # See the other execute_plugin overload's own comment.
        execute_local_plugin(plugin_name, Krikri.unquote_key_marker_json(config.to_json), host, false, nil, stderr_capture: stderr_capture)
      else
        execute_local_plugin(plugin_name, Krikri.unquote_key_marker_json(config.to_json), host, become, become_user, Passwords.become(vars, host), nil, become_flags, nil,
          AdminUsers.resolve(vars, host.vars), stderr_capture: stderr_capture, become_method: become_method)
      end
    end

    # Serializes *config* with `ansible_connection=local` forced into its
    # "vars" - once a plugin is actually running on the remote, its own
    # internal local-vs-remote logic needs to see itself as local.
    private def self.with_local_connection(config : JSON::Any) : String
      config_hash = config.as_h.dup
      if config_hash["vars"]?
        config_hash["vars"].as_h["ansible_connection"] = JSON::Any.new("local")
      else
        config_hash["vars"] = JSON::Any.new({"ansible_connection" => JSON::Any.new("local")})
      end
      Krikri.unquote_key_marker_json(JSON::Any.new(config_hash).to_json)
    end

    # Execute plugin locally
    private def self.execute_local_plugin(plugin_name : String, config : String, host : Host, become : Bool, become_user : String?, become_password : String? = nil, task_timeout : Int64? = nil, become_flags : String? = nil, daemon_scope : String? = nil, admin_users : Array(String) = AdminUsers::DEFAULT, *, stderr_capture : IO? = nil, become_method : String? = nil) : JSON::Any
      # ansible fails the task inside its action plugin, before the module
      # payload is even copied, when the escalation it would need cannot be
      # set up (see become_chown_failure_local); nothing may be dispatched
      # to the local daemon for such a task either, or the daemon would
      # report the plugin's own failure instead.
      if failure = become_chown_failure_local(become, become_user, admin_users)
        return failure
      end
      # The local persistent daemon (the ansible_connection=local analogue
      # of the ssh daemon - see LocalPluginDaemon's own header) is tried
      # first when enabled and eligible; on any failure that means the
      # request never went out this falls through to the one-fork-per-task
      # path below for THIS task, byte-for-byte unchanged. A dispatched
      # request whose response was lost is turned into a failed task
      # instead of a re-execution, exactly like the ssh daemon path.
      # Outside the transport.local_exec measure below deliberately: a
      # nested measure in the same "transport" group is not recorded at
      # all (see TimingProfile.measure's group rule), and the daemon round
      # trip is its own transport bucket the way the ssh daemon's is.
      #
      # A caller asking for the plugin's stderr takes the one-shot path: the
      # daemon's response is the plugin's JSON and nothing else, so a
      # daemon-served run would silently lose the stream async's job file
      # needs (issue #2122).
      if stderr_capture.nil?
        if result = try_local_daemon(plugin_name, config, host, become, become_user, become_password, task_timeout, become_flags, daemon_scope, become_method)
          return result
        end
      end
      TimingProfile.measure("transport.local_exec", "transport") do
        execute_local_plugin_impl(plugin_name, config, become, become_user, become_password, task_timeout, become_flags, become_method, stderr_capture: stderr_capture)
      end
    rescue ex : PluginUnavailableError
      # Same clean failed task the remote dispatch paths produce (see
      # PluginUnavailableError's own comment). The local path had no such
      # rescue because a built-in plugin's binary is always there while an
      # external one (issue #1755) may be a per-platform build only, and
      # then a local run has nothing to exec.
      JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
    end

    # Returns nil when the local daemon must not be used for this task, so
    # the caller falls through to the one-shot local exec. Mirrors
    # #execute_remote_plugin_transport's daemon gate: same
    # daemon_eligible?/daemon_enabled? switch (the --persistent-daemon
    # flag's semantic covers BOTH transports), same per-key
    # daemon_unavailable? circuit breaker, and the same
    # DaemonDispatchUnknownError -> failed-task / other-failure ->
    # fallback split. One additional local-only gate: the daemon binary
    # must be the fat plugin (one binary serves every module by name),
    # because the standalone builds (debug/assert/fail/set_fact/pause -
    # reachable here only via async:/manual invocation) have no --daemon
    # mode; a daemon attempt on one would fail three times, trip the
    # breaker and never fall back transparently, so it is skipped up front
    # instead.
    private def self.try_local_daemon(plugin_name : String, config : String, host : Host, become : Bool, become_user : String?, become_password : String?, task_timeout : Int64? = nil, become_flags : String? = nil, daemon_scope : String? = nil, become_method : String? = nil) : JSON::Any?
      return nil unless @@daemon_enabled
      # A `timeout:` task's deadline kill needs a process it owns - a
      # plugin running INSIDE the resident daemon process cannot be
      # killed without killing the daemon itself (and its in-flight
      # request classification - dispatched-or-not - would be lost).
      # Such a task takes the one-shot path below, whose deadline kill
      # SIGKILLs a process group of exactly one plugin run. Same
      # treatment as the ssh daemon's gate in
      # #execute_remote_plugin_transport.
      return nil if task_timeout && task_timeout > 0
      return nil unless daemon_eligible?(plugin_name, become, become_flags, become_method)

      plugin_path = get_local_plugin_path(plugin_name)
      return nil unless local_daemon_capable?(plugin_path)

      # The exact same escalation decision the one-shot path below makes:
      # a become_user equal to the invoking user (or become not needed at
      # all) runs the daemon unprivileged, everything else spawns it under
      # the same sudo wrapper - and the staged binary copy the one-shot
      # path uses for become execs is what the become daemon launches
      # from, so a krikri-playbook install dir the become_user cannot
      # traverse is handled identically on both paths.
      sudo_user = become_needed?(become, become_user, local_username) ? become_user : nil
      # Same per-key circuit breaker the ssh daemon path checks before
      # building a request: after MAX_DAEMON_FAILURES consecutive failures
      # a key stops being attempted at all, so a host where the daemon can
      # never come up doesn't pay a wasted spawn attempt on every
      # remaining task.
      return nil if LocalPluginDaemon.daemon_unavailable?(host.name, sudo_user, daemon_scope)
      plugin_path = staged_local_plugin_path(plugin_name, plugin_path) if sudo_user

      result = begin
        LocalPluginDaemon.send(
          host.name,
          simple_plugin_name(plugin_name),
          JSON.parse(config),
          plugin_path,
          become_user: sudo_user,
          become_password: become_password,
          daemon_scope: daemon_scope,
        )
      rescue ex : SSHManager::DaemonDispatchUnknownError
        # The request reached the daemon but its response did not come
        # back intact - the module may have executed, and its result is
        # unknown. Silently re-running it over the one-shot path below
        # would double-apply a possibly non-idempotent action, so fail
        # the task instead. Same result shape the ssh daemon path returns
        # (see daemon_dispatch_unknown_result).
        return daemon_dispatch_unknown_result(ex)
      rescue
        # Spawn/write/read failure - the request never went out in full
        # (or the daemon never came up). Fall through to the one-shot
        # local path below, unchanged, for this one task.
        return nil
      end

      # Same failed/changed backfill + warnings/deprecations reordering
      # every OTHER module-wire parse goes through (the one-shot local
      # spawn, the remote one-shot/batch interpretation, and the ssh
      # daemon's response via execute_remote_plugin's transport wrap) -
      # the daemon response is the plugin's raw wire JSON, which omits
      # both keys on success, exactly like every other transport's.
      normalize_module_result(result)
    end

    # Whether *plugin_path* is (a hardlink of) the fat plugin binary - the
    # only local build shape that implements `--daemon`. Detected by inode
    # identity with the build's .fat-plugin artifact (hardlinks share one
    # inode, so every per-module name matches without caring which name
    # launched the daemon - the dispatch table is compiled in, same
    # reasoning as the ssh daemon's remote path), and by path when the
    # resolved plugin IS the fat binary itself.
    private def self.local_daemon_capable?(plugin_path : String) : Bool
      fat_path = fat_plugin_path || return false
      begin
        File.same?(plugin_path, fat_path)
      rescue
        false
      end
    end

    private def self.fat_plugin_path : String?
      if executable = (@@executable_path ||= Process.executable_path)
        compiled = File.join(File.dirname(executable), "plugins", ".fat-plugin")
        return compiled if File.exists?(compiled)
      end

      cwd_fat = "./bin/plugins/.fat-plugin"
      return cwd_fat if File.exists?(cwd_fat)

      nil
    end

    # `sudo` argv for the local (ansible_connection=local) become path.
    # *interactive* is the probe result (a password is set AND sudo says
    # one is required): `sudo -S -p ''` reads it off the very stdin pipe
    # that carries the plugin's config, prefixed by
    # #local_plugin_stdin - the password itself never appears in this
    # argv. NOOPASSWD keeps the historical `sudo -n` with an untouched
    # stdin, so -K with passwordless sudo behaves exactly as before.
    # Public as a spec seam: pinned directly in the unit tests.
    # *become_flags* is the task's resolved `become_flags:` keyword (or
    # `ansible_become_flags` var). Ansible's sudo plugin hands the list to
    # sudo as-is in place of its own defaults, so krikri does the same:
    # `--login`/`-i` sources the become user's login profile (issue #716:
    # a PATH built there is where `shell: nautobot-server migrate` found a
    # venv-installed command, rc 127 without it), and `-E` preserves the
    # environment (issue #1486: SSH_AUTH_SOCK for an agent-authenticated
    # `git clone` as root).
    # Public as a spec seam: pinned directly in the unit tests.
    def self.local_sudo_argv(sudo_user : String, plugin_path : String, interactive : Bool, become_flags : String? = nil) : Array(String)
      sudo_become_flags(become_flags, interactive) + ["-u", sudo_user, "--", plugin_path]
    end

    # What goes into the local plugin process's stdin: the config, or
    # `<password>\n<config>` when sudo will actually consume that first
    # line. Public as a spec seam.
    def self.local_plugin_stdin(config : String, become_password : String?, interactive : Bool) : String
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
    rescue
      false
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
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{BECOME_CHOWN_FAILURE}",
        "exception"             => "(traceback unavailable)",
        "_ansible_raise_escape" => true,
      }.to_json)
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
    def self.chown_probe_script(become_user : String) : String
      q = Shell.quote_arg(become_user)
      "t=$(mktemp) && chown #{q} \"$t\" 2>/dev/null; rc=$?; rm -f \"$t\"; exit $rc"
    end

    # chown's own refusal - a user that does not exist is refused exactly
    # like an ownership change it may not make, and _fixup_perms2 raises
    # for both, so the probe treats them alike. 255 is ssh's, not chown's.
    def self.become_chown_refused?(exit_code : Int32) : Bool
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
            timeout: 60, identity_file: conn.identity_file, extra_args: conn.ssh_extra_options, ssh_executable: conn.ssh_executable, connection: conn)
          !become_chown_refused?(r[:exit_code])
        rescue
          true
        end
        @@chown_probe_mutex.synchronize { @@chown_probe_cache[key] = ok }
      end
      return nil if ok
      become_chown_failure_json
    end

    # ansible raises this from _fixup_perms2 before the module runs, so
    # failed_when:/changed_when: never get to see it; the marker keeps them
    # from reinterpreting it (the display strips it). Same raise class as
    # become_premature_end_result, hence the same `_ansible_raise_escape`
    # (issue #986).
    private def self.become_chown_failure_json : JSON::Any
      # Same 2.19 exception-key treatment as become_chown_failure_result
      # above - the probe-detected shape is the same _fixup_perms2 fatal.
      JSON.parse({
        "changed"               => false,
        "failed"                => true,
        "msg"                   => "Task failed: #{BECOME_CHOWN_FAILURE}",
        "exception"             => "(traceback unavailable)",
        "_ansible_raise_escape" => true,
        "_connection_failure"   => true,
      }.to_json)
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
    def self.become_chown_failure_local(become : Bool, become_user : String?, admin_users : Array(String) = AdminUsers::DEFAULT) : JSON::Any?
      return nil unless become_user && !become_user.empty?
      return nil unless AdminUsers.admin?(admin_users, local_username)
      return nil unless become_needed?(become, become_user, local_username)
      return nil if local_user_exists?(become_user)
      become_chown_failure_json
    end

    private def self.local_user_exists?(user : String) : Bool
      # System::User's id lookup reads a non-numeric string as uid 0, so a
      # name never reaches it as an id.
      if user.matches?(/\A\d+\z/)
        !System::User.find_by?(id: user).nil?
      else
        !System::User.find_by?(name: user).nil?
      end
    rescue
      false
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
        process = if sudo_user
                    if task_timeout && task_timeout > 0
                      # The deadline kill must take the plugin's WHOLE
                      # process tree down (the shell module runs its
                      # command as the plugin's own child - a bare SIGKILL
                      # to the plugin binary would orphan the `sh -c` and
                      # everything under it). Only the timeout path pays
                      # for the `setsid` wrapper: the spawn gets its own
                      # session/process group, so the kill targets the
                      # group. The normal path keeps the exact spawn shape
                      # it always had.
                      Process.new(
                        "setsid",
                        ["--", "sudo"] + local_sudo_argv(sudo_user, plugin_path, interactive, become_flags),
                        input: Process::Redirect::Pipe,
                        output: stdout,
                        error: stderr,
                        env: local_plugin_env
                      )
                    else
                      # No shell involved (args passed as a real argv array,
                      # not interpolated into a command string), so
                      # become_user doesn't need shell-escaping here - unlike
                      # the remote/SSH path below, where it does.
                      Process.new(
                        "sudo",
                        local_sudo_argv(sudo_user, plugin_path, interactive, become_flags),
                        input: Process::Redirect::Pipe,
                        output: stdout,
                        error: stderr,
                        env: local_plugin_env
                      )
                    end
                  elsif task_timeout && task_timeout > 0
                    Process.new(
                      "setsid",
                      ["--", plugin_path],
                      input: Process::Redirect::Pipe,
                      output: stdout,
                      error: stderr,
                      env: local_plugin_env
                    )
                  else
                    Process.new(
                      plugin_path,
                      input: Process::Redirect::Pipe,
                      output: stdout,
                      error: stderr,
                      env: local_plugin_env
                    )
                  end

        stdin_data = local_plugin_stdin(config, become_password, interactive)

        if task_timeout && task_timeout > 0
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
            rescue
            end
            completed.send(nil)
          end
          timed_out = false
          select
          when completed.receive
          when timeout(task_timeout.seconds)
            timed_out = true
          end
          if timed_out
            kill_plugin_process_group(process)
            return JSON.parse({
              "changed"       => false,
              "failed"        => true,
              "_task_timeout" => task_timeout,
            }.to_json)
          end
          output = stdout.to_s
        else
          # Write config to stdin (password line first when sudo -S will
          # read it - see #local_plugin_stdin)
          #
          # sudo can be gone before the write lands: a local become with no
          # password available ("sudo: a password is required") prints its
          # error and exits immediately, closing its stdin, and whether the
          # write has landed or hits EPIPE at that moment is pure
          # scheduling. Ansible books the outcome as the become failure
          # ("Task failed: Premature end of stream waiting for become
          # success." with sudo's stderr appended), never as a write error,
          # so the exception is swallowed here and #wait plus the parse
          # below produce that via #become_premature_end_result; a non-sudo
          # plugin that died before reading its config flows into the same
          # parse and its pre-existing "Failed to parse plugin output"
          # result. The close still runs after a failed write (leaving the
          # fd open would leak it) and its own error is ignored: the read
          # end is already gone, there is nothing left to signal.
          begin
            process.input.print(stdin_data)
          rescue IO::Error
          ensure
            begin
              process.input.close
            rescue
            end
          end

          process.wait
          output = stdout.to_s
        end

        # Everything the plugin process wrote to its own stderr, handed to a
        # caller that has to reproduce async_wrapper's job file - which
        # merges the module's stderr whether or not the module died (its
        # `except` branches carry `stderr` too), so the copy happens before
        # the parse below.
        finish_local_plugin_output(output, stderr.to_s, become: !sudo_user.nil?, stderr_capture: stderr_capture)
      rescue ex
        # Execution failed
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
        normalize_module_result(BigJson.parse(output))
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
      chunk = Bytes.new(4096)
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
      # its deadline kill must take the whole process group down.
      process = if task_timeout && task_timeout > 0
                  Process.new("setsid", ["--", "su"] + argv,
                    input: Process::Redirect::Pipe,
                    output: Process::Redirect::Pipe,
                    error: Process::Redirect::Pipe,
                    env: local_plugin_env
                  )
                else
                  Process.new("su", argv,
                    input: Process::Redirect::Pipe,
                    output: Process::Redirect::Pipe,
                    error: Process::Redirect::Pipe,
                    env: local_plugin_env
                  )
                end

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
          return JSON.parse({
            "changed"       => false,
            "failed"        => true,
            "_task_timeout" => task_timeout,
          }.to_json)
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

      begin
        process.input.print(config)
      rescue IO::Error
      ensure
        begin
          process.input.close
        rescue
        end
      end

      wait_done = Channel(Nil).new(1)
      spawn do
        begin
          process.wait
        rescue
        end
        wait_done.send(nil)
      end
      timed_out = false
      if task_timeout && task_timeout > 0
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
        return JSON.parse({
          "changed"       => false,
          "failed"        => true,
          "_task_timeout" => task_timeout,
        }.to_json)
      end
      # Both readers reach EOF once the process is reaped; bound the wait in
      # case a grandchild inherited the pipes and outlives the plugin.
      drain_deadline = Time.instant + 5.seconds
      until (stdout_closed && stderr_closed) || Time.instant > drain_deadline
        sleep 1.millisecond
      end
      finish_local_plugin_output(strip_su_become_success(stdout_buf.to_s, marker), stderr_buf.to_s, become: false, stderr_capture: stderr_capture)
    end

    # The task's own `timeout:` budget, or nil when it set none.
    private def self.task_timeout_seconds(task_timeout : Int64?) : Time::Span?
      return nil unless task_timeout && task_timeout > 0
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
      rescue
      end
    end

    # Execute plugin remotely (uploads if needed, then runs).
    # *config* is already the exact payload to send - see the String
    # entry point above for who is responsible for injecting
    # `ansible_connection=local` into it.
    #
    # Transport failures never propagate as process-killing exceptions.
    # The lazy-upload path below (and its missing-binary retry) shells
    # out to scp/rsync, which raises when the host cannot be reached -
    # previously that exception escaped uncaught and killed the whole
    # run with a stack trace. A host that goes unreachable MID-play
    # (network drops between tasks) now yields a per-task UNREACHABLE
    # result - the same shape the pre-run batch-upload pass produces -
    # exactly like Ansible, which never ends a run for one bad
    # host. Non-transport exceptions (a missing local binary, a
    # staging-dir safety refusal, anything else) still propagate: those
    # are engine bugs, not unreachability, and must stay loud.
    def self.execute_remote_plugin(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      task_timeout : Int64? = nil,
      become_flags : String? = nil,
      daemon_scope : String? = nil,
      become_method : String? = nil,
    ) : JSON::Any
      normalize_module_result(execute_remote_plugin_transport(plugin_name, config, host, vars, become, become_user, task_timeout, become_flags, daemon_scope, become_method))
    rescue ex : PluginUnavailableError
      # One clean failed task carrying the actionable message (see
      # PluginUnavailableError's own comment) - not an unreachable,
      # not an unhandled crash. Reached when a module only discovered at
      # runtime (include_tasks:/include_role:) needs an upload the
      # pre-run pass never made.
      JSON.parse({"changed" => false, "failed" => true, "msg" => ex.message.to_s}.to_json)
    rescue ex : SshCommandNotExecutableError
      # Ansible books an un-spawnable ssh command line (the
      # ansible_ssh_executable binary is missing or not executable) as a
      # controller error: the task FAILS with the AnsibleError the ssh
      # plugin raised over its Popen OSError, and the run exits 2 - never
      # UNREACHABLE/exit 4 (live-verified vs 2.21.6, issue #1683). The
      # "Task failed: " wrap and the errno cause in the msg mirror the
      # chain real's callback renders. No module ever ran (the ssh command
      # line never spawned), so the interpreter-discovery stamp must skip
      # this result: real emits neither the discovery fact nor the warning
      # on a controller-side failure (live-verified vs 2.21.6, issue
      # #2689). `_ansible_`-prefixed so display/register strips it like the
      # other internal markers.
      JSON.parse({
        "changed"                     => false,
        "failed"                      => true,
        "msg"                         => ex.task_failure_msg,
        "_ansible_no_module_executed" => true,
      }.to_json)
    rescue ex
      raise ex unless SSHManager.connection_level_exception?(ex)
      # The FULL transport error, not just its first line: ansible's
      # unreachable msg embeds the ssh client's whole stderr block (the
      # known-hosts warning line AND the `user@host: Permission denied`
      # line, live-verified vs 2.19.11 - the issue-#887 role's rejected
      # ansible_ssh_user shows exactly that shape), and the report layer
      # strips this engine's own "Failed to upload ...: " framing from it.
      detail = ex.message.to_s.strip
      JSON.parse({
        "changed"     => false,
        "msg"         => SSHUnreachableMsg.unreachable_msg(detail, vars, host),
        "stderr"      => detail,
        "unreachable" => true,
      }.to_json)
    end

    # Ansible's task executor ends EVERY non-async remote module task with a
    # remote tmpdir cleanup (ActionBase.cleanup -> _remove_tmp_path, out of
    # the attempt loop's `finally`) - over the default pipelining=off ssh
    # transport that is one more `rm -f -r <tmpdir>` exec, made right after
    # the module's result came back. An exception raised out of that cleanup
    # is NOT swallowed: coming from a `finally` it REPLACES whatever the
    # module produced, and a connection-level failure books the task
    # UNREACHABLE ("Failed to connect to the host via ssh: <ssh stderr>" -
    # the host is dropped from the rest of the play, the run exits 4). That
    # second exec is real's second net for a host that goes down while a
    # task runs: aguamala.reboot-and-wait-for's `command: shutdown -r now`
    # idiom (issue #400) takes its own ssh session down, and real's
    # task-end cleanup - one more exec over that same connection, which
    # with the master's session gone ssh can only serve by dialing fresh -
    # is what turned that task into UNREACHABLE carrying the ssh error,
    # where this engine's module result (rc 0, `changed`) stood alone and
    # the play ran on into the role's wait_for task (exit 2).
    #
    # krikri creates no per-task remote tmpdir (its plugin binaries are
    # pre-uploaded; batch dirs are swept by their own script), so the exec
    # removes an Ansible-shaped never-existing path under ~/.ansible/tmp:
    # against a live host it succeeds silently (rc 0, no output - no
    # observable difference anywhere), and its ONLY observable behavior is
    # the transport-failure case this exists to replicate. Batched task
    # groups don't get the per-step exec (their steps share one round trip;
    # the batch script's own tail sweep stands in) - this issue's task is
    # always a size-1 solo dispatch (fact gathering runs off-batch, and a
    # become: task follows it), so the solo paths are the ones that matter
    # here. The async re-dispatch entry point below never reaches this hook,
    # matching Ansible's own `not self._task.async_val` cleanup guard.
    private def self.apply_task_end_remote_cleanup(result : JSON::Any, host : Host, vars : Hash(String, JSON::Any)) : JSON::Any
      # An ALREADY-unreachable module result is the transport dying while
      # the module ran: Ansible's action plugin never reaches its cleanup
      # line there (_execute_module raises straight through it, the raised
      # exception IS the booking) - re-running the cleanup exec over the
      # same dead transport would only rewrite the reported ssh detail, and
      # swapping this engine's own unreachable shape for a second one
      # dropped the `failed: true` flag the transport shape carries, which
      # the facts booking path reads (an unreachable Gathering Facts came
      # back out as `ok:`, halting nothing).
      return result if result["unreachable"]?.try(&.as_bool?) == true
      conn = ConnectionSettings.resolve(host, vars)
      begin
        task_end_cleanup_failure_result(result, task_end_remote_cleanup(conn))
      rescue ex : SshCommandNotExecutableError
        # The cleanup exec spawns the same ssh command line the task's
        # dispatch did: an un-spawnable ssh executable fails here exactly
        # like it failed the dispatch, and ansible's finally-raised
        # exception is the same controller error (FAILED with the same
        # msg), not a connection failure (issue #1683). No module ever
        # ran, so the interpreter-discovery stamp must skip it too (issue
        # #2689).
        JSON.parse({
          "changed"                     => false,
          "failed"                      => true,
          "msg"                         => ex.task_failure_msg,
          "_ansible_no_module_executed" => true,
        }.to_json)
      end
    end

    # The one ssh exec Ansible's task-end tmpdir cleanup becomes here
    # (see #apply_task_end_remote_cleanup for why it exists at all).
    # Public as a spec seam: the connection it rides is the part that has
    # to stay pinned, and no spec can dial a host.
    #
    # It rides the task's own pooled ControlMaster, never a forced fresh
    # dial: real's `_remove_tmp_path` reuses the connection its module just
    # used, so it never authenticates a second time. `ControlPath=none`
    # re-dials instead, which turns a module that merely closed the host to
    # NEW logins into an UNREACHABLE the module never produced - live
    # benchmark round 29905183, SoInteractive.sshd (#1086): its
    # `PermitRootLogin no` sshd_config + `restart sshd` handler leaves the
    # established session perfectly usable (real runs the whole role to
    # rc 0), while the forced re-dial got `root@host: Permission denied`.
    # A host that really does die during the module still books
    # UNREACHABLE here - with the master's session gone, ssh's
    # `ControlMaster=auto` falls back to a fresh dial by itself, and that
    # dial's failure is what the cleanup reports (issue #400).
    def self.task_end_remote_cleanup(conn : ConnectionSettings) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      # Ansible's own tmpdir shape (ansible-tmp-<epoch>-<pid>-<rand> under
      # the connection user's ~/.ansible/tmp, ~ expanded remote-side). The
      # random tail keeps a hostile pre-creation impractical, and `rm -f -r`
      # on a never-existing path is a silent rc 0 - the transport failure is
      # the only signal this exec can produce, which is the point.
      path = "~/.ansible/tmp/ansible-tmp-#{Time.utc.to_unix}-#{Process.pid}-#{Random::Secure.hex(12)}"
      SSHManager.exec(
        conn.conn_host,
        conn.user,
        "rm -f -r #{path}/ > /dev/null 2>&1",
        conn.port,
        identity_file: conn.identity_file,
        extra_args: conn.ssh_extra_options,
        fresh_connection: false,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )
    end

    # The task-end cleanup's verdict, kept pure so the replacement decision
    # is testable without SSH: a transport-level failure of the cleanup exec
    # replaces the module's own result with Ansible's unreachable shape (the
    # `finally`-raised exception wins over a successful AND a failed module
    # result alike), while every other cleanup outcome - success, or a
    # nonzero exit that isn't the transport (Ansible only warns on those) -
    # keeps the module's result untouched. `failed: true` rides along
    # because this is the same wire shape interpret_remote_result stamps
    # for a transport that died mid-module: the unreachable flag decides
    # the task's booking and display, but result_failed_flag readers (the
    # Gathering Facts booking, notably) must still see a failure.
    def self.task_end_cleanup_failure_result(module_result : JSON::Any, cleanup : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : JSON::Any
      return module_result unless SSHManager.connection_level_failure?(cleanup[:exit_code], cleanup[:stderr], cleanup[:stdout])
      # A silent death keeps the empty tail ansible shows after its
      # "Failed to connect to the host via ssh:" lead - never a local
      # placeholder (issue #2106).
      detail = {cleanup[:stderr], cleanup[:stdout]}.map(&.strip).find { |text| !text.empty? } || ""
      # The plain lead even under pipelining (SSHUnreachableMsg's other
      # shape): real's cleanup exec is an in_data-less exec_command, so its
      # 255 exits through _handle_error, never the pipelined "Data could not
      # be sent" wrap. The msg's trailing whitespace is trimmed the way
      # ansible's task error does it (`str(value).rstrip`), so an empty
      # detail leaves it ending at the colon.
      JSON.parse({
        "changed"     => false,
        "failed"      => true,
        "msg"         => "Failed to connect to the host via ssh: #{detail}".rstrip,
        "stderr"      => detail,
        "unreachable" => true,
      }.to_json)
    end

    # The result the solo daemon path returns when a request was
    # dispatched but its response was lost or unparseable. Public
    # (spec seam) because the SHAPE is the contract, and the shape splits
    # by HOW the response was lost, mirroring Ansible:
    #
    # - the pipe/transport itself died or timed out on a cached daemon
    #   (ex.transport_lost?) - Ansible books a connection that dies while
    #   its module runs as UNREACHABLE: the host is dropped from the rest
    #   of the play and the run exits 4. Verified live against 2.19.11
    #   (probe role kop_sshd_solo, Atlantic.net, 2026-10-08): real
    #   printed `fatal: [host]: UNREACHABLE!` with rc=4 and recap
    #   `ok=2 unreachable=1`, this engine printed a FAILED task with
    #   `_connection_failure: true` that `ignore_errors: true` then
    #   reduced to `ignored=1`, kept running every later task on the
    #   host, and exited 0. The task is still never re-executed (the
    #   unreachable result replaces it outright; nothing falls through to
    #   the one-shot path), so the double-apply guard holds.
    # - a live daemon answered with unusable bytes - `failed: true` plus
    #   `_connection_failure` (the latter keeps failed_when:/changed_when:
    #   from reinterpreting a result no module produced), and the msg
    #   says explicitly why the task was not retried. `ignore_errors:`
    #   applies to this shape exactly as Ansible's own module-produced-
    #   garbage failure would.
    # *pipelining*/*connection_host* carry the ssh dispatch's pipelining
    # setting and connection host so the transport-lost msg can take
    # ansible's pipelined lead (SSHUnreachableMsg); the local daemon's
    # caller and the pure seam keep the plain lead defaults.
    def self.daemon_dispatch_unknown_result(ex : SSHManager::DaemonDispatchUnknownError, pipelining : Bool = false, connection_host : String = "") : JSON::Any
      if ex.transport_lost?
        detail = ex.message.to_s.lines.first?.to_s
        return JSON.parse({
          "changed"     => false,
          "msg"         => SSHUnreachableMsg.unreachable_msg(detail, pipelining, connection_host),
          "stderr"      => detail,
          "unreachable" => true,
        }.to_json)
      end
      JSON.parse({
        "changed"             => false,
        "failed"              => true,
        "msg"                 => "Daemon lost the module's result after dispatch (#{ex.message}); the module may already have run, so the task was NOT re-executed to avoid double-applying a possibly non-idempotent action",
        "_connection_failure" => true,
      }.to_json)
    end

    private def self.execute_remote_plugin_transport(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      task_timeout : Int64? = nil,
      become_flags : String? = nil,
      daemon_scope : String? = nil,
      become_method : String? = nil,
    ) : JSON::Any
      # The task's EFFECTIVE connection settings: a task-level (or block/
      # play-level) connection var changes the actual ssh target/user/
      # port/key/password/args for this dispatch, exactly like real's
      # connection plugin. The upload below is also keyed/cached under
      # this spec.
      conn = ConnectionSettings.resolve(host, vars)
      connection_host = conn.conn_host
      extra_args = conn.ssh_extra_options

      ensure_uploaded(host, plugin_name, vars)

      if failure = become_chown_probe_failure(conn, become, become_user)
        return failure
      end

      # The task's `timeout:` budget starts AFTER the plugin-binary
      # upload: real's alarm covers its module transfer, but that module
      # is ~180 KB while krikri's plugin is ~15 MB (cached on the host
      # after the first upload), so counting krikri's one-time upload
      # fails a cold first task real passes on a slow link (live-
      # verified 2026-10-07: 200 KB/s link, `timeout: 2` on
      # `command: echo hi` - real 0.9 s ok, krikri "Timed out after 2
      # second(s)" after 37 s). The exec itself is still bounded.
      started = task_timeout ? Time.instant : nil

      # Perf items 1-3: the daemon leg first - see #try_daemon_dispatch
      # for the full reasoning (fallback contract, spawn path, keying).
      # daemon_scope rides along so a delegate is reached through one
      # daemon per DELEGATING host: without it every delegating fiber
      # would share the delegate's single-request-at-a-time daemon and
      # its tasks would run one after another, where ansible runs them
      # in parallel.
      if daemon_result = try_daemon_dispatch(plugin_name, config, host, vars, become, become_user, become_flags, task_timeout, conn, daemon_scope, become_method)
        return daemon_result
      end

      target = remote_plugin_target(plugin_name, become, become_user, conn.become_baseline_user, Passwords.become(vars, host), become_flags, remote_term_forwarding(vars, conn), conn.staging_user, become_method)

      # Execute plugin remotely with config via stdin.
      #
      # HISTORICAL, and worth stating precisely because it misled a later
      # performance plan: *config* USED to embed the task's whole
      # vars_context - ansible_facts, every registered var accumulated so
      # far in the play, gathered package facts - and could reach
      # hundreds of KB deep into a long role. It no longer does.
      # `TaskExecutor#build_plugin_config` prunes the wire vars to
      # WIRE_VAR_KEYS for every module except `debug`/`assert`, and
      # those two are in `ActionPluginManager::CONTROLLER_ONLY_MODULES`,
      # so they never reach a module dispatch at all - which makes
      # `PluginManager::NEEDS_FULL_VARS` unreachable on the normal path.
      # Measured on a play including `package_facts:`, every task's
      # config is 215-242 bytes and stays flat as the context grows
      # (62 -> 65 vars, payload unchanged). Perf
      # item 4 was written against this stale comment and closed
      # as already-satisfied.
      #
      # The execve() reasoning below is still live and still the reason
      # this path uses exec_script rather than exec - a task's PARAMS can
      # legitimately be large (copy:/template: inline their content), and
      # that has nothing to do with the vars context.
      #
      # `SSHManager.exec` builds a single `/bin/bash -c <string>` argv
      # element, so embedding config directly in that string (as this used
      # to) makes *that one argument* grow with it - and eventually blows
      # the local `ssh` process's own execve() argument-length limit
      # ("Argument list too long"), independent of anything on the remote
      # side. Found running konstruktoid-hardening's handlers late in the
      # play, after 80+ prior tasks had accumulated enough vars context to
      # cross that limit.
      #
      # `SSHManager.exec_script` (already used by the batching path -
      # BatchScript - for exactly this reason, see its own base64 + `|
      # base64 -d |` pattern) sends the script over the *SSH process's own
      # stdin* instead, which has no such limit - config size no longer
      # matters. Base64-encoded (not just single-quoted) so a `'` or
      # newline inside the JSON can't break the remote `echo` line either.
      encoded = Base64.strict_encode(config)
      script = "echo #{shell_single_quote(encoded)} | base64 -d | #{target}\n"
      # The exec gets whatever of the budget the upload did not spend
      # (`started` was set after the upload above); the killed-exec
      # classification below then turns the SIGKILLed transport result
      # into the task-timeout marker instead of a bogus unreachable.
      result = SSHManager.exec_script(
        connection_host,
        conn.user,
        script,
        conn.port,
        timeout: remaining_exec_timeout(started, task_timeout),
        identity_file: conn.identity_file,
        extra_args: extra_args,
        ssh_executable: conn.ssh_executable,
        connection: conn
      )

      return task_timeout_marker(task_timeout) if task_timeout_kill?(started, task_timeout, result)

      # ansible fails the task itself when the connection user is root and
      # the become_user does not exist (see become_chown_failure_result);
      # mirror that wording before the generic parse gets a look in.
      if become_needed?(become, become_user, conn.become_baseline_user) &&
         (failure = become_chown_failure_result(result[:exit_code], result[:stderr], become_user, conn.become_baseline_user, conn.admin_users))
        return failure
      end

      interpreted = interpret_remote_result(result[:exit_code], result[:stdout], result[:stderr])

      # Item 6a's safety net. Skipping the verification round trip means
      # trusting that a binary recorded as present still IS present. It
      # might not be: /var/tmp gets swept, a host gets rebuilt behind
      # the same address, or a hardening role remounts /tmp mid-play
      # (the reason the staging dir lives under /var/tmp at all).
      #
      # Rather than let that surface as an inscrutable task failure -
      # which is what happened BEFORE this item too, since nothing
      # re-uploaded mid-run either - detect it, drop the stale belief,
      # upload for real, and retry once. Bounded to a single retry so a
      # genuinely broken target still fails instead of looping.
      if missing_remote_binary?(interpreted, target, remote_plugin_dir(conn.staging_user))
        recover_missing_plugin!(host, plugin_name, vars)
        # The binary is back, so continue on the daemon path (issue
        # #1158) rather than proving it with one more per-task ssh exec:
        # the recovery also dropped the stale circuit-breaker stamp the
        # failed daemon handshake left (see drop_stale_plugin_beliefs),
        # so this attempt gets a fresh spawn and - once that daemon is
        # up - every later dispatch rides the pipe exactly like a warm
        # run. Re-running is safe: the exec above failed with the binary
        # MISSING, so the module never ran. The one-shot retry below
        # stays as the fallback with the same single-retry bound.
        if daemon_result = try_daemon_dispatch(plugin_name, config, host, vars, become, become_user, become_flags, task_timeout, conn, daemon_scope, become_method)
          return daemon_result
        end
        # The re-upload is krikri-only transfer time too (see above): the
        # retry exec gets a fresh `timeout:` budget, not the first one's
        # leftover.
        started = task_timeout ? Time.instant : nil
        retry_result = SSHManager.exec_script(
          connection_host,
          conn.user,
          script,
          conn.port,
          timeout: remaining_exec_timeout(started, task_timeout),
          identity_file: conn.identity_file,
          extra_args: extra_args,
          ssh_executable: conn.ssh_executable,
          connection: conn
        )
        return task_timeout_marker(task_timeout) if task_timeout_kill?(started, task_timeout, retry_result)
        if become_needed?(become, become_user, conn.become_baseline_user) &&
           (failure = become_chown_failure_result(retry_result[:exit_code], retry_result[:stderr], become_user, conn.become_baseline_user, conn.admin_users))
          return failure
        end
        return interpret_remote_result(retry_result[:exit_code], retry_result[:stdout], retry_result[:stderr])
      end

      interpreted
    end

    # Perf items 1-3: the persistent daemon connection's own dispatch leg
    # of #execute_remote_plugin_transport, extracted so the post-recovery
    # retry (issue #1158) can take the exact same leg after a missing
    # plugin binary has been re-uploaded. Returns the module's own JSON
    # result, the DaemonDispatchUnknownError verdict (a result the
    # caller must return as-is and never retry anywhere), or nil when the
    # caller should fall through to the one-shot/script path.
    #
    # On a failure that means the request never went out (never
    # established, broken pipe on the write, target rebooted mid-play
    # and the old pipe is stale) this rescues and returns nil, letting
    # the proven per-task path handle THIS one call - see
    # SSHManager.daemon_send's own comment for why that's the entire
    # reconnect story, not just a stopgap. The one failure that must
    # NOT fall through is a request that WAS sent but whose response
    # was lost or unparseable (DaemonDispatchUnknownError): the module
    # may already have run inside the daemon, and the one-shot path
    # would execute it a SECOND time - fatal for a non-idempotent task -
    # so that case becomes a failed (or unreachable) task instead.
    #
    # The path handed to `daemon_send` as "where to start the daemon
    # FROM" is deliberately THIS plugin's own already-uploaded hardlink
    # (the caller's `ensure_uploaded` just guaranteed it exists), not a
    # separate literal `.fat-plugin` name - that name is a LOCAL build
    # artifact only (`build.sh`'s own canonical filename before
    # per-module hardlinks get materialized); nothing ever uploads or
    # names a remote file that literally - confirmed live, not assumed,
    # chasing a real regression this exact mistake caused (every daemon
    # start failed against a nonexistent remote path, paying a wasted
    # SSH attempt on top of the normal per-task fallback on EVERY call).
    # Once started, the SAME daemon process can dispatch ANY of the 81
    # fat-plugin modules regardless of which hardlink name launched it -
    # the dispatch table is compiled into the binary itself, not read
    # off the filesystem - so this path only matters the very first time
    # a host needs a daemon; every later call for a DIFFERENT module on
    # the same host reuses the cached process without re-touching this
    # argument at all.
    #
    # Perf item 1: a `become:` task uses a daemon of its own, spawned as
    # become_user - so the daemon_user here is the become_user for a
    # privileged task and nil for an unprivileged one, which is exactly
    # SSHManager's daemon key. `become_user` has already been validated
    # against `valid_become_user?` by whoever resolved become for this
    # task (see #resolve_become and #remote_plugin_target's own note) -
    # required, because it is interpolated into the daemon's own ssh
    # command line the same way the one-shot target string is.
    #
    # A `timeout:` task bypasses the daemon (its in-flight module cannot
    # be killed without killing the daemon, and a dispatched-or-not
    # classification would be lost) - same gate as the local daemon's.
    # Public as a spec seam.
    def self.try_daemon_dispatch(
      plugin_name : String,
      config : String,
      host : Host,
      vars : Hash(String, JSON::Any),
      become : Bool,
      become_user : String?,
      become_flags : String?,
      task_timeout : Int64?,
      conn : ConnectionSettings,
      daemon_scope : String? = nil,
      become_method : String? = nil,
    ) : JSON::Any?
      return nil unless @@daemon_enabled && task_timeout.nil? && daemon_eligible?(plugin_name, become, become_flags, become_method)
      # SSM has no resident SSH daemon: the transport is one Session per
      # host, never a per-task ssh process.
      return nil if conn.ssm?

      extra_args = conn.ssh_extra_options
      daemon_user = become_needed?(become, become_user || "root", conn.become_baseline_user) ? (become_user || "root") : nil
      return nil if SSHManager.daemon_unavailable?(conn.conn_host, conn.user, conn.port, daemon_user,
                      SSHManager.connection_sig(conn.identity_file, extra_args, SSHManager.password_for(conn.conn_host, conn.user, conn.port), conn.ssh_executable), daemon_scope)

      begin
        SSHManager.daemon_send(
          conn.conn_host,
          conn.user,
          conn.port,
          "#{remote_plugin_dir(conn.staging_user)}/#{simple_plugin_name(plugin_name)}",
          simple_plugin_name(plugin_name),
          JSON.parse(config),
          identity_file: conn.identity_file,
          become_user: daemon_user,
          become_password: Passwords.become(vars, host),
          extra_args: extra_args,
          daemon_scope: daemon_scope,
          ssh_executable: conn.ssh_executable,
          term: remote_term_forwarding(vars, conn),
          connection: conn
        )
      rescue ex : SSHManager::DaemonDispatchUnknownError
        # The request reached the daemon but its response did not come
        # back intact - the module may have executed, and its result is
        # unknown. Silently re-running it over the one-shot path would
        # double-apply a possibly non-idempotent action, so fail the
        # task instead. `_connection_failure` keeps failed_when:/
        # changed_when: from reinterpreting a result no module actually
        # produced (see apply_changed_failed_when).
        daemon_dispatch_unknown_result(ex, SSHUnreachableMsg.pipelining_enabled?(vars), host.connection_host)
      rescue SSHManager::DaemonEnvStaleError
        nil
      rescue ex
        # A daemon whose own ssh could not reach the host carries ssh's
        # stderr (SSHManager#spawn_daemon). That is Ansible's unreachable
        # detail, so let the caller book it instead of falling back: the
        # fallback dial would attach to the dead master's control socket
        # and report "Shared connection ... closed." (issue #1697).
        raise ex if SSHManager.connection_level_exception?(ex)
        # Nothing provably dispatched - the caller's per-task fallback.
        nil
      end
    end

    # The `_task_timeout` marker result a deadline kill turns into: the
    # executor (TaskExecutor#execute_task_once / handler dispatch) reads
    # the marker key out of the plugin result and converts it into
    # Ansible's own Timed-out task failure shape before display.
    def self.task_timeout_marker(task_timeout : Int64?) : JSON::Any
      JSON.parse({
        "changed"       => false,
        "failed"        => true,
        "_task_timeout" => task_timeout,
      }.to_json)
    end

    # The exec_script timeout for one dispatch of a `timeout:` task: the
    # task budget minus whatever earlier stages already spent after the
    # clock started (the plugin upload happens BEFORE it), bounded below at 1s so a budget exhausted
    # before the exec still gets one immediate-chance attempt instead of
    # a zero/negative timeout. nil (no task timeout) keeps the transport's
    # own default. Public as a spec seam - see deadline_exhausted?.
    def self.remaining_exec_timeout(started : Time::Instant?, task_timeout : Int64?) : Int32
      return SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS unless started && task_timeout
      remaining = task_timeout - (Time.instant - started).total_seconds
      remaining < 1 ? 1 : remaining.to_i32
    end

    # Whether the just-returned exec_script result is the transport
    # SIGKILLed by the task's own deadline (as opposed to a legitimate
    # transport failure or a module that ran and failed). Deliberately
    # narrow: exit_code 137 is run_with_timeout's signal-killed mapping
    # (128+SIGKILL) for the local ssh process, and the only other shape
    # the deadline path produces carries its own "timed out after" words;
    # both must ALSO line up with the wall clock having actually reached
    # the task's budget - a module that genuinely died of its own SIGKILL
    # (an OOM on the target, say) before the deadline keeps its real
    # booking.
    private def self.task_timeout_kill?(started : Time::Instant?, task_timeout : Int64?, result : NamedTuple(exit_code: Int32, stdout: String, stderr: String)) : Bool
      return false unless started && task_timeout
      return false unless result[:exit_code] == 137 ||
                          (result[:exit_code] == 255 && result[:stderr].includes?("timed out after"))
      (Time.instant - started).total_seconds >= task_timeout
    end

    # Does this failure look like "the plugin binary is not on the
    # target"? Deliberately narrow: a real module failing normally
    # returns parseable JSON, so this only fires on the shell's own
    # "command not found"/"No such file" shapes.
    # Spec seams. The real methods stay private because nothing outside
    # this class should be making these decisions; these exist so the
    # two properties the safety argument rests on can be pinned.
    def self.missing_remote_binary_for_spec?(result : JSON::Any) : Bool
      dir = remote_plugin_dir(nil)
      missing_remote_binary?(result, "#{dir}/command", dir)
    end

    # Host-aware variant for TaskExecutor's batch path: the staging dir is
    # per-connecting-user now, so the check needs the same user the batch
    # was uploaded/executed with.
    def self.missing_remote_binary_on_host?(result : JSON::Any, target : String, remote_user : String?) : Bool
      missing_remote_binary?(result, target, remote_plugin_dir(remote_user))
    end

    # Which steps of a batch script must be sent again after some step found
    # its plugin binary missing. Only the missing steps and the steps that
    # never got a result are re-sent: every other step already ran on the
    # target, and re-sending it repeats its side effects (a `file:` step
    # reruns and reports ok because the first run already created the
    # directory). Real ansible runs each task once, so its tasks are never
    # re-sent.
    def self.batch_steps_to_resend(interpreted : Hash(Int32, JSON::Any), module_names : Array(String), remote_user : String?) : Array(Int32)
      missing = (0...module_names.size).select do |idx|
        result = interpreted[idx]?
        result && missing_remote_binary_on_host?(result, "#{remote_plugin_dir(remote_user)}/#{module_names[idx]}", remote_user)
      end
      return [] of Int32 if missing.empty?

      (0...module_names.size).select { |idx| interpreted[idx]?.nil? || missing.includes?(idx) }
    end

    def self.host_state_satisfies_for_spec?(host_key : String, names : Array(String)) : Bool
      host_state_satisfies?(host_key, names)
    end

    private def self.missing_remote_binary?(result : JSON::Any, target : String, staging_dir : String) : Bool
      return false unless result["failed"]?.try(&.as_bool?)

      text = "#{result["stdout"]?.try(&.as_s?)}#{result["stderr"]?.try(&.as_s?)}"
      return false if text.empty?

      # A shell `exec` ENOENT reports "<path>: not found" - neither phrase
      # below covers it. This is a real become-path shape, not just the
      # suite's fake sudo (issue #2843): `become_method: su` runs the
      # plugin through `/bin/sh -c`, and a custom become-exe wrapper
      # script execs its argv, so a warm host-state entry that outlived a
      # /var/tmp staging wipe left the task failed here instead of
      # re-uploading. Requiring the phrase to follow OUR staging path
      # keeps the recovery from firing on a module's own "not found"
      # about some other file.
      shell_shape = text.matches?(/#{Regex.escape(staging_dir)}\/[^\s:]+: not found/)
      return false unless shell_shape ||
                          text.includes?("No such file or directory") ||
                          text.includes?("command not found")

      # The message has to be about OUR binary, not about some path the
      # module itself was asked to operate on.
      text.includes?(staging_dir) || target.includes?(staging_dir)
    end

    # Batch-path counterpart: one invalidation, one upload covering
    # every module the group needs.
    def self.recover_missing_plugins!(host : Host, plugin_names : Array(String), vars : Hash(String, JSON::Any)) : Nil
      conn = ConnectionSettings.resolve(host, vars)
      simple_names = plugin_names.map { |name| simple_plugin_name(name) }.uniq!

      drop_stale_plugin_beliefs(conn, simple_names)
      upload_plugins_to_host(host, simple_names, conn)
    end

    private def self.recover_missing_plugin!(host : Host, plugin_name : String, vars : Hash(String, JSON::Any)) : Nil
      conn = ConnectionSettings.resolve(host, vars)
      simple_name = simple_plugin_name(plugin_name)

      drop_stale_plugin_beliefs(conn, [simple_name])
      upload_plugins_to_host(host, [simple_name], conn)
    end

    # Everything this process came to believe about *conn*'s target
    # holding the named plugin binaries is wrong - a /var/tmp sweep
    # (systemd-tmpfiles on long-lived hosts), a host rebuilt behind the
    # same address, a hardening role remounting /tmp mid-play - and the
    # caller is about to prove it by uploading for real.
    #
    # Three stale beliefs rest on the same "the binary is there"
    # premise and all three die with it: the controller-side host-state
    # record (so the next run re-verifies), this process's own
    # uploaded-plugin memo, and the daemon circuit breaker's "this
    # connection's daemon cannot start" stamp (issue #1158). That stamp
    # exists only because the daemon spawn handshake failed against the
    # very binary that was missing - leaving it in place kept the whole
    # run on the per-task ssh path (the ~2x slower
    # first-run-after-a-sweep of that issue) even after the binary was
    # back and the daemon would have started fine. Public as a spec
    # seam.
    def self.drop_stale_plugin_beliefs(conn : ConnectionSettings, simple_names : Array(String)) : Nil
      host_key = conn.spec_key
      invalidate_host_state(host_key)
      if set = @@uploaded_plugins[host_key]?
        simple_names.each { |name| set.delete(name) }
      end
      SSHManager.clear_daemon_failures(conn.conn_host, conn.user, conn.port,
        SSHManager.connection_sig(conn.identity_file, conn.ssh_extra_options, conn.password))
    end

    # Resolves a plugin's remote path (`remote_plugin_dir/<simple name>`)
    # and, if `become`, wraps it in `sudo -H -n -u <become_user> --`.
    # Shared by the normal one-task-at-a-time remote path above and by
    # TaskExecutor's batch script generation (batching, on by default),
    # so both ways of reaching a remote plugin resolve the exact same
    # target string. `become_user` is expected to
    # already have passed `valid_become_user?` - this only formats, it
    # doesn't validate (the SSH path interpolates the result directly
    # into a shell command, unlike the local/args-array path, so
    # validation happens once, at the call site, before this is ever
    # invoked with untrusted input).
    # Uploads *plugin_name* to *host* if this run hasn't already put it
    # there. Pre-upload (batch_upload_plugins_for_playbook) covers
    # everything statically reachable from the playbook, but it cannot
    # see inside a runtime `include_tasks:`/`include_role:` - those name
    # a file that may itself be templated, so their contents are unknown
    # until they actually run. A module used *only* inside one therefore
    # reached the target with no binary present and failed with a bare
    # "staging_dir/set_fact: No such file or directory",
    # which is both confusing and, for a role like dev-sec's
    # os_hardening, fatal on the first included task.
    #
    # Calling this before every remote execution makes pre-upload a pure
    # optimization rather than a correctness requirement: it is a hash
    # lookup when the plugin is already there (the overwhelmingly common
    # case, since pre-upload got it), and costs the upload round trips
    # only the first time an unforeseen module is actually needed.
    def self.ensure_uploaded(host : Host, plugin_name : String, vars : Hash(String, JSON::Any)) : Nil
      simple_name = simple_plugin_name(plugin_name)
      conn = ConnectionSettings.resolve(host, vars)
      host_key = conn.spec_key

      # Belt-and-braces against the entry points' own registration pass:
      # every remote dispatch path funnels through here, so a host that
      # only acquires a connection password at RUNTIME (add_host:, a
      # set_fact) still gets it keyed for the SSH calls below. No-op
      # when no password is set - the overwhelmingly common case.
      # Keyed on the EFFECTIVE spec: a task-level ansible_user/port/
      # password registers under the triple this task's ssh calls are
      # actually keyed on, not the inventory's.
      if conn_password = conn.password
        SSHManager.register_connection_password(conn.conn_host, conn.user, conn.port, conn_password)
      end

      return if @@uploaded_plugins[host_key]?.try(&.includes?(simple_name))

      upload_plugins_to_host(host, [simple_name], conn)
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
    rescue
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

    # Single-quotes *str* for shell embedding - shared implementation in
    # ./shell.cr (was its own copy, drift risk for a security-relevant
    # primitive).
    private def self.shell_single_quote(str : String) : String
      Shell.single_quote(str)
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
    # Public as a spec seam: the command construction is pinned
    # directly in the unit tests.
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
    def self.become_allow_same_user? : Bool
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
    # exposed for TaskExecutor's batch path (item 3), which resolves
    # become/become_user per task itself (from Task#become/#become_user,
    # already substituted the same way the non-batched path does) rather
    # than going through the config-JSON-embedded fields resolve_become
    # reads. One shared regex, two call sites, no risk of the two
    # diverging.
    def self.valid_become_user?(user : String) : Bool
      !!user.match(/\A[a-zA-Z_][a-zA-Z0-9_.-]{0,31}\z/)
    end

    # Same interpretation `execute_remote_plugin` already applies to a
    # single task's raw SSH result - exit code wins first (a nonzero exit
    # means the plugin crashed or couldn't run at all, so its stdout, if
    # any, isn't trustworthy JSON), otherwise the plugin's own stdout is
    # parsed as its authoritative result. Exposed so TaskExecutor's batch
    # path (item 3) interprets each step's captured result exactly the
    # same way, instead of re-deriving this logic.
    def self.interpret_remote_result(exit_code : Int32, stdout : String, stderr : String) : JSON::Any
      if exit_code != 0
        failure = {
          "changed"             => false,
          "failed"              => true,
          "msg"                 => "Plugin execution failed on remote",
          "stdout"              => stdout,
          "stderr"              => stderr,
          "_connection_failure" => true,
        }
        # A nonzero exit whose stderr names the SSH transport itself (ssh
        # never reached or never authenticated to the host) is
        # UNREACHABLE in Ansible, not a failed task - TaskExecutor's
        # facts/task booking paths check this marker and book the host
        # exactly like the pre-run unreachable pass does. A remote plugin
        # crash also arrives here nonzero, but its stderr names the
        # remote failure (a loader error, a traceback), never one of
        # SSHManager.connection_level_failure?'s transport-only shapes,
        # so it keeps the generic failed-task booking.
        failure["unreachable"] = true if SSHManager.connection_level_failure?(exit_code, stderr, stdout)
        return JSON.parse(failure.to_json)
      end

      begin
        normalize_module_result(BigJson.parse(stdout))
      rescue
        JSON.parse({
          "changed"             => false,
          "failed"              => true,
          "msg"                 => "Failed to parse plugin output from remote",
          "stdout"              => stdout,
          "stderr"              => stderr,
          "_connection_failure" => true,
        }.to_json)
      end
    end

    # Controller-side result normalization - Ansible's own
    # task_executor._execute_internal pass, applied to every module
    # result before register:/when:/display ever see it: a module wire
    # result only carries `failed` when the module called fail_json (a
    # successful exit_json never emits the key), so the controller
    # backfills it - `failed: true` when a nonzero rc says so, `false`
    # otherwise - and backfills `changed: false` when the module
    # omitted it. (Live-verified against 2.19.4: a registered command
    # result carries "failed": false even though command.py's
    # exit_json never passes it; the ad-hoc JSON dump still omits it
    # because the CALLBACK pipeline strips failed/skipped from the
    # display copy - ResultDisplay.adhoc_result_json mirrors that
    # strip.) Applied where module wire results are parsed: the local
    # spawn, the remote one-shot/batch interpretation, and the daemon
    # response (via execute_remote_plugin's transport wrap).
    def self.normalize_module_result(result : JSON::Any) : JSON::Any
      hash = result.as_h? || return result

      # Module warnings are NOT part of the module's wire dict in the
      # registered result: Ansible 2.19.11 (live-verified: user create with a
      # warning, systemd with enabled:) registers ... ansible_facts,
      # failed, warnings - the executor backfills failed (and changed)
      # onto the wire dict and the module's warnings land AFTER that
      # backfill. krikri's plugins emit warnings in the wire, so pull it
      # out and re-append it after the failed/changed backfill.
      warnings = hash.delete("warnings")
      # `deprecations` gets the same treatment, for the same reason: the
      # controller appends its collected deprecations AFTER the failed
      # backfill (round 992003 kop_storage: ansible.posix.mount registers
      # ..., fstype, failed, deprecations on real, while a wire-side
      # deprecations lands before the backfilled failed key here).
      deprecations = hash.delete("deprecations")

      unless hash.has_key?("failed")
        rc = hash["rc"]?.try(&.as_i?) || hash["rc"]?.try(&.as_s?).try(&.to_i?)
        hash["failed"] = JSON::Any.new(!(rc.nil? || rc == 0))
      end
      # A FAILED result with no `changed` key is the real controller-side
      # exception shape ({failed, msg} only - see PluginResult#to_json's
      # omit_changed); backfilling it with changed: false here would
      # turn a registered variable's undefined `changed` into a defined
      # one, diverging from Ansible's failure surface. Modules whose
      # exit_json passes no changed (ping/getent/wait_for/...) get it
      # backfilled here on success exactly like Ansible's task executor;
      # the deliberate no-changed failures skip that.
      if !hash.has_key?("changed") && !hash["failed"].as_bool?
        hash["changed"] = JSON::Any.new(false)
      end

      project_module_exception(hash)

      hash["warnings"] = warnings if warnings
      hash["deprecations"] = deprecations if deprecations

      JSON::Any.new(hash)
    end

    # A module's caught exception, as ansible-core 2.21 registers it.
    #
    # fail_json(exception=ex) no longer puts the exception's text in the
    # result: the module sends a message-chain event and the CONTROLLER
    # projects that to the literal "(traceback unavailable)" for every
    # result key, unless DISPLAY_TRACEBACK asks for a traceback
    # (ansible/_internal/_templating/_transform.py's error_summary). The
    # cause chain still reaches the [ERROR] block, which composes its
    # "<msg>: <exception text>" line from the event. A `stat:` on a path
    # whose component is a file, or a `file:/copy:/template:` whose chown
    # is refused, registered krikri's OSError text where real registers the
    # placeholder (issue #2671).
    #
    # krikri's plugins hand the text over under `exception` - the key real
    # fail_json names it by - so project it once here, at the single point
    # every module result passes through. The value is replaced IN PLACE so
    # the key order the plugin registered survives, and the text moves to
    # the display-only `_ansible_error_exception` key ResultDisplay
    # composes the block from (register:/when: never see an `_ansible_*`
    # key - the executor strips them).
    private def self.project_module_exception(hash : Hash(String, JSON::Any)) : Nil
      return unless hash["failed"]?.try(&.as_bool?)
      detail = hash["exception"]?.try(&.as_s?) || return
      return if detail.empty? || detail == "(traceback unavailable)"

      hash["_ansible_error_exception"] = JSON::Any.new(detail)
      hash["exception"] = JSON::Any.new("(traceback unavailable)")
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

    # Get local plugin path (compiled binary).
    #
    # *target_arch* is the target host's probed `uname -m` (nil when not
    # probed yet). Matching this build's arch - or nil - takes the
    # default plugins/ lookup below, unchanged. A DIFFERENT arch takes
    # the plugins-<arch>/ per-arch build instead (see the arch-awareness
    # comment at the top of this class), and raises
    # PluginArchUnsupportedError when none was built.
    private def self.get_local_plugin_path(plugin_name : String, target_arch : String? = nil) : String
      # Strip FQCN to get simple plugin filename
      simple_name = simple_plugin_name(plugin_name)

      # An externally supplied plugin (issue #1755) resolves through the
      # operator's --plugin-path/KRIKRI_PLUGIN_PATH roots, never through
      # krikri's own plugins/ dirs - and its name is already a flat, safe
      # path component (the registry rejects anything else).
      if RuntimePluginRegistry.registered?(simple_name)
        return runtime_plugin_path(simple_name, target_arch)
      end

      if arch = arch_override_for(target_arch)
        # Resolved next to the running binary first (an installed
        # krikri-playbook keeps its per-arch builds beside plugins/),
        # then a cwd-relative bin/plugins-<arch>/ (crystal run in dev).
        if executable = (@@executable_path ||= Process.executable_path)
          if path = arch_specific_plugin_path(File.join(File.dirname(executable), "plugins-#{arch}"), simple_name)
            return path
          end
        end
        if path = arch_specific_plugin_path("./bin/plugins-#{arch}", simple_name)
          return path
        end

        raise PluginArchUnsupportedError.new(
          "no #{arch} plugin binaries available for #{plugin_name}: the target host reports " \
          "a different platform than this krikri-playbook build " \
          "(#{controller_os}-#{build_arch.empty? ? "unknown" : build_arch}), and the controller's own " \
          "binary could only fail there with an exec-format error. krikri's modules are compiled " \
          "binaries (real Ansible ships Python modules, so it has no such problem). " \
          "Download the #{arch} release (https://github.com/weirdbricks/krikri/releases, " \
          "krikri-<version>-#{release_label(arch)}.tar.gz) and install its plugins/ " \
          "directory as plugins-#{arch}/ next to the krikri-playbook executable (or as " \
          "bin/plugins-#{arch}/ in the checkout); or run ./build.sh on a machine of that " \
          "architecture and install the resulting bin/plugins/ the same way." \
          "#{multiarch_remedy(arch)}"
        )
      end

      # Resolve plugins/ next to the running binary itself, not relative to
      # the current working directory - otherwise krikri-playbook could
      # only ever be invoked from inside its own checkout (`cd
      # /path/to/krikri-playbook && ./bin/krikri-playbook playbook.yml`),
      # unlike ansible-playbook, which can run from anywhere.
      # Memoized: this is a readlink("/proc/self/exe") syscall, and it
      # resolves a path that cannot change for the life of the process,
      # yet it was paid on every single plugin resolution.
      if executable = (@@executable_path ||= Process.executable_path)
        compiled = File.join(File.dirname(executable), "plugins", simple_name)
        return compiled if File.exists?(compiled)
      end

      # Fall back to a cwd-relative lookup (e.g. `crystal run` in dev,
      # where there's no real installed binary to resolve a sibling from).
      compiled = "./bin/plugins/#{simple_name}"
      return compiled if File.exists?(compiled)

      raise "Plugin binary not found: #{plugin_name} (looked for #{compiled})"
    end

    # Resolve an external plugin's own binary (issue #1755).
    #
    # *target_arch* is the target's platform key, exactly as the per-arch
    # krikri builds read it: nil for a local connection (which must never
    # probe an arch, matching where a local dispatch actually runs), the
    # bare arch for a same-OS target, `<os>-<arch>` otherwise. A key that
    # differs from this build's platform takes `plugins-<key>/<name>` ONLY:
    # the controller-platform binary would just die with an exec-format
    # error on that target, so a miss raises PluginArchUnsupportedError
    # naming the directories actually searched instead of uploading it.
    private def self.runtime_plugin_path(name : String, target_arch : String?) : String
      if arch = arch_override_for(target_arch)
        if path = RuntimePluginRegistry.arch_path(name, arch)
          return path
        end

        raise PluginArchUnsupportedError.new(
          "no #{arch} binary for external plugin #{name}: the target host reports a different " \
          "platform than this krikri-playbook build " \
          "(#{controller_os}-#{build_arch.empty? ? "unknown" : build_arch}), and an external plugin " \
          "is an ordinary executable with no per-arch fallback. Build or obtain a #{arch} binary " \
          "and place it in plugins-#{arch}/ under one of the plugin directories " \
          "(--plugin-path/KRIKRI_PLUGIN_PATH); the directories searched were " \
          "#{RuntimePluginRegistry.arch_search_dirs(arch).join(", ")}"
        )
      end

      RuntimePluginRegistry.flat_path(name) || raise PluginBinaryNotFoundError.new(
        "Plugin binary not found: #{name} (external plugin: looked for " \
        "#{RuntimePluginRegistry.flat_search_dirs.join(", ")}; set --plugin-path or " \
        "KRIKRI_PLUGIN_PATH to the directory that contains it)"
      )
    end

    # The arch directory to override the default plugin lookup with, when
    # *target_arch* is known, normalized, and genuinely different from
    # this build's arch. nil means "use the default plugins/ path" -
    # including when either side's arch is unknown (an unprobeable arch
    # must never regress the working same-arch path).
    private def self.arch_override_for(target_arch : String?) : String?
      return nil if target_arch.nil? || target_arch.empty?
      arch = normalize_arch(target_arch)
      return nil if arch.empty? || build_arch.empty? || arch == build_arch
      arch
    end

    # Resolve a binary inside a per-arch plugin directory: the exact
    # module name when one exists there, otherwise ANY executable regular
    # file in the dir. The second half is not sloppiness - build.sh's
    # fat-plugin model makes one binary serve every module name (the
    # per-name hardlinks are materialized on the remote side exactly as
    # for the default dir), so a per-arch dir only ever needs ONE file
    # in it. .md5 sidecars (and any non-executable stray) never qualify.
    private def self.arch_specific_plugin_path(dir : String, simple_name : String) : String?
      return nil unless Dir.exists?(dir)
      exact = File.join(dir, simple_name)
      return exact if File.exists?(exact)
      Dir.children(dir)
        .sort
        .each do |child|
          next if child.starts_with?(".")
          path = File.join(dir, child)
          return path if File.file?(path) && File::Info.executable?(path)
        end
      nil
    end

    # Stages *source_path* (the compiled plugin binary, resolved next to
    # krikri-playbook's own executable) into a per-user staging dir under
    # /var/tmp before a local-connection `become_user:` exec.
    #
    # The dir is per-invoking-user (`.krikri-playbook-<user>-<hash>`,
    # mirroring remote_plugin_dir's remote layout) and hardened against
    # the same pre-creation attack /var/tmp's sticky-world bit enables:
    # ownership + symlink checks on every component, mode 0711 on the
    # dirs (traversable so the become_user can reach the binary, never
    # listable or writable by anyone else), 0755 on the staged binary.
    #
    # Ansible never executes its own module files in place - it
    # always copies them to a tmp location the target user can reach
    # first. execute_local_plugin previously always ran the compiled
    # binary straight from wherever krikri-playbook itself was installed
    # - fine when become_user is the invoking user, but broken the
    # moment krikri-playbook lives under a directory that become_user
    # can't traverse (a root-owned install dir like /root/... is a
    # common real-world case for anything run as root). Found
    # benchmarking geerlingguy.solr's own "Ensure core configuration
    # directories exist." task (become_user: solr, krikri-playbook
    # installed under /root/krikri-playbook-bin): `sudo: Sorry, user
    # root is not allowed to execute '/root/.../plugins/command' as
    # solr` - not actually a sudoers policy denial (`sudo -n -u solr --
    # /bin/echo hi` worked fine on the same host), but a plain EACCES
    # from execve needing +x on every path component including /root
    # itself (mode 0700) - sudo's own error text doesn't distinguish
    # that from a real policy denial, so it read like one.
    #
    # Copies once per plugin per process (mirrors upload_plugins_to_
    # host's own memoization for the SSH path) - the local binary can't
    # change mid-run.
    # Owner uid of *path* via a raw stat, or nil when it doesn't exist.
    # File::Info exposes no uid, and the ownership check is the whole
    # point of the staging-dir hardening.
    private def self.staging_path_uid(path : String) : UInt32?
      stat = LibC::Stat.new
      return nil unless LibC.stat(path, pointerof(stat)) == 0
      stat.st_uid
    end

    # What an operator can DO about a staging tree the hardening check
    # refused, shared by the local and the ssh staging paths so both
    # failures read the same. The refusal itself stays unconditional:
    # whoever owns a foreign /var/tmp tree could have planted the very
    # plugin binaries this run would execute (CVE-2014-3498). But
    # ownership cannot distinguish that from a benign leftover - a
    # krikri run under a different local user (a sudo'd benchmark, or a
    # test suite whose fake ssh target connects as root) leaves its own
    # /var/tmp/.krikri-playbook-<user>-<hash> behind, and it wedges every
    # later run that happens to connect as the same user (issue #2849).
    # Clearing such a tree after verifying nothing is using it is always
    # safe: the next run recreates the dir with the right owner and mode.
    def self.staging_refusal_remedy(staging_base : String) : String
      "Verify no krikri run is using it, then remove it with " \
      "`sudo rm -rf #{staging_base}` and re-run."
    end

    private def self.staged_local_plugin_path(plugin_name : String, source_path : String) : String
      staging_base = "/var/tmp/.krikri-playbook-#{staging_dir_tag(local_username || "u#{LibC.getuid}")}"
      staging_dir = File.join(staging_base, "plugins")
      staged_path = File.join(staging_dir, File.basename(source_path))
      # The memo alone is not enough: /var/tmp gets swept mid-run
      # (systemd-tmpfiles on long-lived hosts - issue #1109), taking an
      # already-staged binary with it. Trusting the record then fails the
      # task with an inscrutable "No such file or directory" where ansible,
      # which stages a fresh copy for every task, runs fine - so verify the
      # binary is still there and re-stage on a miss, the local counterpart
      # of the ssh path's #recover_missing_plugin!.
      return staged_path if @@staged_local_plugins.includes?(plugin_name) && File.exists?(staged_path)

      refuse = ->(reason : String) {
        raise "Refusing to use local plugin staging dir #{staging_base}: #{reason}. " \
              "#{staging_refusal_remedy(staging_base)}"
      }
      refuse.call("symlinked") if File.symlink?(staging_base) || File.symlink?(staging_dir)
      if (base_uid = staging_path_uid(staging_base)) && base_uid != LibC.getuid
        refuse.call("foreign-owned (owner uid #{base_uid}, running as #{LibC.getuid}; " \
                    "a local user appears to have planted it)")
      end

      Dir.mkdir_p(staging_dir)
      [staging_base, staging_dir].each do |dir|
        if (uid = staging_path_uid(dir)) && uid != LibC.getuid
          refuse.call("changed owner mid-setup (now owner uid #{uid}, running as #{LibC.getuid})")
        end
        File.chmod(dir, 0o711)
      end
      # Copy to a temp name and rename into place: a plain cp can be
      # observed half-written by a concurrent local `become:` exec under
      # --forks>1 (the memo below is only added after the copy, so two
      # fibers can both be mid-copy) - rename(2) is atomic, so an
      # executing binary is always fully-formed. Temp name uses
      # Random::Secure so a local user can't pre-empt it.
      tmp_path = "#{staged_path}.tmp.#{Random::Secure.hex(8)}"
      begin
        FileUtils.cp(source_path, tmp_path)
        File.chmod(tmp_path, 0o755)
        File.rename(tmp_path, staged_path)
      rescue ex
        File.delete(tmp_path) if File.exists?(tmp_path)
        raise ex
      end
      @@staged_local_plugins << plugin_name
      staged_path
    end

    # The connection-type sets and the loader-aware transport verdicts
    # live in connection_types.cr / connection_type_loader.cr, so
    # ConnectionSettings can consult the SSM predicate without requiring
    # Ansible's connection-plugin loader (and its role/playbook parser)
    # into every plugin binary. These aliases keep the existing
    # PluginManager spelling for callers and specs.
    LOCAL_CONNECTION_TYPES       = ConnectionTypes::LOCAL_CONNECTION_TYPES
    SSH_CONNECTION_TYPES         = ConnectionTypes::SSH_CONNECTION_TYPES
    UNSUPPORTED_CONNECTION_TYPES = ConnectionTypes::UNSUPPORTED_CONNECTION_TYPES
    SSM_CONNECTION_TYPES         = ConnectionTypes::SSM_CONNECTION_TYPES

    # Whether *raw* (the effective connection type: an inventory/role/
    # task-level ansible_connection value, or a task's own `connection:`
    # keyword after substitution) names no connection plugin Ansible
    # could resolve either - so a task using it must fail the way
    # Ansible's TaskExecutor._get_connection does, instead of silently
    # falling back to SSH.
    def self.connection_plugin_not_found?(raw : String, playbook_dir : String? = nil) : Bool
      ConnectionTypes.not_found?(raw, playbook_dir)
    end

    # This engine's transport for *raw*: "local", "ssh" or "ssm", or nil
    # when this engine has none - Ansible's loader would not resolve the
    # name either, or it names a deliberately unsupported built-in plugin
    # (winrm/psrp). A built-in name keeps its fixed transport; in
    # particular the three SSM aliases return "ssm" BEFORE
    # ConnectionPluginLoader is consulted, so an installed
    # amazon.aws/community.aws collection cannot turn aws_ssm
    # back into the "resolved but not executable" failure. Any other
    # resolvable plugin resolves to the transport its own class implies
    # (ConnectionPluginLoader).
    def self.connection_plugin_transport(raw : String, playbook_dir : String? = nil) : String?
      ConnectionTypes.transport(raw, playbook_dir)
    end

    # Whether *raw* names a connection plugin Ansible itself WOULD load
    # and execute but this engine cannot: a Python connection plugin
    # found on one of Ansible's loader paths, or ansible-core's own
    # Windows transports (winrm/psrp), which this engine refuses instead
    # of dialling over ssh (ConnectionTypes.unsupported_transport?).
    def self.connection_plugin_unsupported?(raw : String, playbook_dir : String? = nil) : Bool
      ConnectionTypes.unsupported?(raw, playbook_dir)
    end

    private def self.builtin_connection_type?(raw : String) : Bool
      ConnectionTypes.builtin?(raw)
    end

    # The task failure a plugin Ansible would run gets here. The prefix is
    # the same one the not-found failure uses, so a gather-time failure of
    # either kind prints in Ansible's one-line [ERROR] shape (see
    # gather_resolution_failure_message? in the facts path).
    def self.connection_plugin_execution_failure(raw : String) : String
      "Task failed: the connection plugin '#{raw}' cannot be executed by krikri-playbook " \
      "(Python connection plugins are not supported)"
    end

    # The playbook directory the executor's vars_context carries as the
    # `playbook_dir` magic variable - nil outside a playbook run (and for
    # the inventory-only vars some callers pass), where only the
    # configured and role-local plugin roots can be searched.
    def self.playbook_dir_from(vars : Hash(String, JSON::Any)) : String?
      vars["playbook_dir"]?.try(&.as_s?)
    end

    # Check if connection is local. Public - TaskExecutor's batch path
    # (item 3) needs the same local/remote decision execute_plugin
    # already makes internally, before deciding whether batching even
    # applies to a given host. A custom connection plugin Ansible's
    # loader resolves is local when its own class derives from Ansible's
    # local connection (issue #1457), exactly like the built-in name.
    #
    # *context_first* is for a caller that KNOWS *vars* is the exec host's
    # own merged task context (the implicit setup task's, whose gather
    # context is built for this very host): real resolves the connection
    # plugin from that context, where a -e extra var outranks the
    # inventory's own ansible_connection. The default keeps the Host's raw
    # inventory vars first because some callers can pass a FOREIGN origin
    # context (see the delegate note below).
    def self.local_connection?(host : Host, vars : Hash(String, JSON::Any), playbook_dir : String? = nil,
                               context_first : Bool = false) : Bool
      dir = playbook_dir || playbook_dir_from(vars)
      if context_first
        if conn = vars["ansible_connection"]?
          return conn.as_s?.try { |name| connection_plugin_transport(name, dir) == "local" } || false
        end
      end
      # The host's OWN connection setting wins first. On a delegate_to:
      # task, `vars` here is the vars_context of the host the task would
      # otherwise have run on (build_vars_context injects
      # ansible_connection="ssh" into every non-local origin host's
      # context), NOT the delegated target's - so the passed vars must
      # never override the target host's own inventory setting. Found via
      # cloudalchemy.node_exporter (round 195): its get_url tasks use
      # `delegate_to: localhost`; the origin host's injected "ssh" won
      # the vars-first check, the local-connection decision went remote,
      # and the engine crashed with an unhandled "ssh: connect to host
      # localhost port 22: Connection refused" trying to upload the
      # get_url plugin binary to the controller as if it were a remote
      # target - where Ansible runs the task locally and rc=0s.
      if conn = host.vars["ansible_connection"]?
        return conn.as_s?.try { |name| connection_plugin_transport(name, dir) == "local" } || false
      end

      # Fall back to the passed vars - for the same-host (non-delegate)
      # case this is the host's own merged context (inventory-set
      # ansible_connection, or the "ssh" default build_vars_context
      # injects), for a delegate it correctly loses to the check above.
      if conn = vars["ansible_connection"]?
        return conn.as_s?.try { |name| connection_plugin_transport(name, dir) == "local" } || false
      end

      # The HOST NAME itself is never a connection decision (issue #677):
      # real ansible-core runs an inventory-defined "localhost"/"127.0.0.1"
      # over plain ssh - `{{ ansible_connection }}` renders "ssh" on a
      # bare inventory localhost entry (live-verified vs 2.19.11, which
      # UNREACHABLEs with "connect to host localhost port 22" for both a
      # direct and a delegated task), and one carrying connection vars
      # (ansible_port=2299 etc.) SSHes to that port. Only the IMPLICIT
      # localhost ansible auto-creates when no inventory entry exists is
      # local, and it is local because InventoryData's
      # _create_implicit_localhost SETS ansible_connection=local on it -
      # which this engine mirrors at both implicit-localhost creation
      # sites (the inventory pattern resolver and the unresolvable-
      # delegate fallback), so every genuinely-local localhost already
      # carries the var and the old name shortcut here only ever
      # misrouted inventory-defined ones to the controller (issue #677:
      # become: on an inventory localhost with ansible_port fed the
      # become password to the CONTROLLER user's sudo; nothing reached
      # the target).
      false
    end

    # Get the actual hostname to connect to (checks ansible_host
    # variable). Public - TaskExecutor's batch path needs this to know
    # which host to run the batch script against, same as the
    # non-batched remote path above.
    def self.get_connection_host(host : Host, vars : Hash(String, JSON::Any)) : String
      # Check for ansible_host variable (overrides inventory hostname)
      if ansible_host = vars["ansible_host"]?
        return ansible_host.as_s
      end

      # Fall back to inventory hostname
      host.name
    end

    # Clear uploaded plugins cache (for testing)
    # Spec seams (the repo's *_for_spec convention) for the arch-aware
    # decision logic - the privates they expose are pinned directly in
    # the unit tests.
    def self.local_plugin_path_for_spec(plugin_name : String, target_arch : String?) : String
      get_local_plugin_path(plugin_name, target_arch)
    end

    def self.target_arch_for_spec(host_key : String) : String?
      effective_target_arch(host_key)
    end

    def self.record_host_state_for_spec(host_key : String, md5s : Hash(String, String), arch : String?) : Nil
      record_host_state(host_key, md5s, arch)
    end

    # Lets a test point the "plugins/ next to the executable" resolution
    # at a throwaway tree. MUST be restored (nil) by the test - while set,
    # the default plugins/ lookup falls through to the cwd-relative
    # ./bin/plugins/ fallback, so it stays correct for other code.
    def self.executable_path_for_spec=(path : String?)
      @@executable_path = path
    end

    def self.clear_cache : Nil
      @@uploaded_plugins.clear
      @@local_md5_cache.clear
      @@local_md5_representatives.clear
      @@host_state = nil
      @@host_state_dirty = false
      @@host_arch.clear
    end
  end
end
