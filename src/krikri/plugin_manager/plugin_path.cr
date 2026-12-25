require "../plugin_manager"

module Krikri
  class PluginManager
    # Get local plugin path (compiled binary).
    #
    # *target_arch* is the target host's probed `uname -m` (nil when not
    # probed yet). Matching this build's arch - or nil - takes the
    # default plugins/ lookup below, unchanged. A DIFFERENT arch takes
    # the plugins-<arch>/ per-arch build instead (see the arch-awareness
    # comment at the top of this class), and raises
    # PluginArchUnsupportedError when none was built.
    private def self.executable_path : String?
      @@executable_path ||= Process.executable_path
    end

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
        if executable = executable_path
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
      if executable = executable_path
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
    private def self.staging_refusal_remedy(staging_base : String) : String
      "Verify no krikri run is using it, then remove it with " \
      "`sudo rm -rf #{staging_base}` and re-run."
    end

    # Copies once per plugin per process — the local binary can't
    # change mid-run (the memo check is first in the method below).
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
      my_uid = LibC.getuid
      if (base_uid = staging_path_uid(staging_base)) && base_uid != my_uid
        refuse.call("foreign-owned (owner uid #{base_uid}, running as #{my_uid}; " \
                    "a local user appears to have planted it)")
      end

      Dir.mkdir_p(staging_dir)
      [staging_base, staging_dir].each do |dir|
        if (uid = staging_path_uid(dir)) && uid != my_uid
          refuse.call("changed owner mid-setup (now owner uid #{uid}, running as #{my_uid})")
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
  end
end
