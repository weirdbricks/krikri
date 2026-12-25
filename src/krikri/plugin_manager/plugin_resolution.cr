require "../plugin_manager"

module Krikri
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
        rescue IO::Error
          # no uname to spawn: the empty arch falls back to the same-arch lookup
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
    private def self.normalize_arch(raw : String) : String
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

    private def self.host_state_path : String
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
      rescue IO::Error | JSON::ParseException
        # A corrupt or unreadable cache is never fatal - it only ever
        # means "verify the slow way this time": a wrong-typed cache is a
        # parse failure, a missing/unreadable one a file error.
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
    private def self.invalidate_host_state(host_key : String) : Nil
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
    rescue IO::Error
      # Never let a cache write failure affect the run: only an IO failure
      # writing the cache can happen here, so a programming error stays loud.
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
  end
end
