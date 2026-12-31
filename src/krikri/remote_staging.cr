require "digest/sha1"
require "./shell"

module Krikri
  # The shared per-host staging tree: plugin binaries, batch working dirs and
  # the SSM rsync bridge all live under one per-user directory here.
  #
  # `/var/tmp`, not `/tmp`: some hardening roles remount `/tmp` as a fresh,
  # empty tmpfs mid-play, which would wipe anything staged there. The
  # `<name>-<hash>` tag keeps the path collision-proof and unpredictable
  # enough that a local user cannot pre-create it; PluginManager and the SSM
  # bridge verify ownership/symlink-freedom before using it, and the
  # directories are mode 0711 (traversable for a `become_user:` exec, never
  # listable or writable by anyone else).
  module RemoteStaging
    extend self

    BASE = "/var/tmp/.krikri-playbook"

    # Stable, collision-proof directory-name tag for a connecting user: the
    # sanitized name stays human-readable, the hash suffix guarantees two
    # distinct users never map to one directory (and that a hostile username
    # can't alias an existing path).
    def dir_tag(user : String) : String
      safe = user.gsub(/[^a-zA-Z0-9._-]/, "-")
      "#{safe}-#{Digest::SHA1.hexdigest(user)[0, 8]}"
    end

    def plugin_dir(remote_user : String?) : String
      user = remote_user.presence || "root"
      "#{BASE}-#{dir_tag(user)}/plugins"
    end

    # POSIX sh helper printing a path's numeric owner uid, failing when it
    # cannot be read or the answer is not digits. GNU coreutils and busybox
    # `stat -c %u` succeed on Linux; BSD/macOS stat rejects `-c` and answers
    # `-f %u`. GNU `stat -f` instead means "filesystem" and prints prose, so
    # the digits-only check keeps the fallback fail-closed (issue #3583).
    OWNER_UID_FUNCTION = <<-SH
      krikri_owner_uid() {
        u=$(stat -c %u "$1" 2>/dev/null || stat -f %u "$1" 2>/dev/null) || u=
        case "$u" in ''|*[!0-9]*) return 1 ;; esac
        printf '%s' "$u"
      }
      SH

    # Shared by the plugin staging, batch staging and SSM staging scripts:
    # refuses a symlink or foreign-owned path, and fails closed when the
    # owner cannot be read. A non-existent path is not unsafe here; the
    # post-mkdir checks call krikri_owner_uid directly so a missing dir is
    # refused too.
    STAGING_CHECK_FUNCTIONS = <<-SH
      #{OWNER_UID_FUNCTION}
      krikri_staging_unsafe() {
        [ -L "$1" ] && return 0
        [ -e "$1" ] || return 1
        [ "$(krikri_owner_uid "$1")" = "$(id -u)" ] || return 0
        return 1
      }
      SH

    def self.staging_check_functions : String
      STAGING_CHECK_FUNCTIONS
    end

    def self.make_tmp_path_command(basetmpdir : String, basefile : String) : String
      basetmp = "#{basetmpdir}/#{basefile}"
      cmd = "mkdir -p \"` echo #{basetmpdir} `\""
      cmd += "&& mkdir \"` echo #{basetmp} `\""
      cmd += " && echo #{basefile}=\"` echo #{basetmp} `\""
      "( umask 77 && #{cmd} )"
    end

    USER_HOME_PATH_RE = /^~[_.A-Za-z0-9][-_.A-Za-z0-9]*$/

    def self.expand_user_command(user_home_path : String) : String
      path = user_home_path
      unless path == "~" || path.matches?(USER_HOME_PATH_RE)
        path = Shell.single_quote(path)
      end
      "echo #{path}"
    end

    def self.pwd_command : String
      "echo \"`pwd`\""
    end

    def self.tmpdir_sweep_command(path : String) : String
      target = path.matches?(/\s/) ? Shell.single_quote(path) : path
      "rm -f -r #{target} > /dev/null 2>&1"
    end
  end
end
