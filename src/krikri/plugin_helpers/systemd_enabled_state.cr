module Krikri
  # Pure decision logic for the systemd plugin's own boot-enabled check,
  # factored out into its own file (rather than a private method on
  # SystemdPlugin) so a spec can require it directly without triggering
  # plugins/systemd.cr's own bottom-of-file STDIN entry point - same
  # reason AptLockRetry lives in its own file (see there).
  module SystemdEnabledState
    # Ansible's own systemd module runs `is-enabled '<name>' -l`
    # (long/no-truncate) and treats the result as enabled UNLESS its
    # (rstripped, but otherwise unparsed) stdout is EXACTLY one of
    # "enabled-runtime", "indirect", "alias" - anything else with rc=0
    # (including plain "enabled", "static", "generated", ...) counts as
    # already-enabled. This looks like it was meant to single out those
    # three states specifically, but `-l` makes an ALIASED unit's
    # is-enabled output multi-line ("alias\n  /path/to/real.service\n
    # /path/to/alias.service\n"), which never equals the bare string
    # "alias" - so Ansible's own check silently falls through to
    # "already enabled" for an alias and never calls `enable` on it at
    # all. Found via buluma.bind on Ubuntu 22.04: `bind9.service` is a
    # systemd Alias= of `named.service`, and `systemctl enable bind9`
    # genuinely refuses ("Refusing to operate on alias name or linked
    # unit file") - this engine's own single-line `is-enabled` (no `-l`)
    # correctly saw "alias" and tried to enable anyway, exactly the
    # refused command, while Ansible's `-l`-induced multi-line
    # output accidentally skipped the whole enable step. Replicating the
    # exact (if quirky) real-Ansible string comparison, `-l` and all, so
    # both engines make the identical enable/no-op decision on an
    # aliased unit. Live-reverified on a real Atlantic Ubuntu 22.04 host.
    # Ansible's systemd module also falls back to the SysV runlevel links for
    # an init-script service when `is-enabled` exits 1 without saying
    # "disabled": on Ubuntu's masked unattended-upgrades.service (which still
    # has /etc/init.d + rc?.d S?? links) Ansible treats the service as already
    # enabled, skips `enable`, and fails at `start` instead. Scope is only the
    # system manager because user units have no SysV init scripts.
    def self.enabled_from_is_enabled?(exit_code : Int32, stdout : String,
                                      scope_system : Bool = false,
                                      is_initd : Bool = false,
                                      sysv_enabled : Bool = false) : Bool
      if exit_code == 0
        return !{"enabled-runtime", "indirect", "alias"}.includes?(stdout.rstrip)
      end
      return false unless exit_code == 1
      scope_system && is_initd && !stdout.strip.ends_with?("disabled") && sysv_enabled
    end

    # module_utils' sysv_is_enabled(): any S?? runlevel link for the service
    # under the Debian-style /etc/rc?.d tree (falling back to init.d/rc?.d
    # where /etc/rc0.d is absent).
    def self.sysv_enabled?(name : String) : Bool
      rc_dir = File.directory?("/etc/rc0.d/") ? "/etc/rc?.d" : "/etc/init.d/rc?.d"
      !Dir.glob("#{rc_dir}/S??#{name}").empty?
    end
  end
end
