module Krikri
  # Real ansible starts a fresh sshd login shell for every remote task, so a
  # task that rewrites shell startup files (apolloclark.nano_highlighting
  # copies /root/.bashrc, issue #3045) changes the environment later tasks
  # see. krikri's persistent daemon and batch script keep one shell/process
  # across tasks, so they must notice that change and ask the controller for
  # a fresh connection rather than reusing the old environment snapshot.
  module ShellEnvState
    HOME_FILES = %w[.bashrc .bash_profile .bash_login .profile .bash_aliases .bash_env]
    HOME_DIRS  = %w[.bashrc.d .profile.d]
    ETC_FILES  = %w[/etc/bashrc /etc/bash.bashrc /etc/profile /etc/environment
      /etc/zshrc /etc/zprofile /etc/zshenv]
    ETC_DIRS = %w[/etc/profile.d /etc/environment.d]

    # The startup-file sourcing at issue is the sshd-invoked login shell's
    # (RHEL's SSH_SOURCE_BASHRC reads ~/.bashrc when SSH_CLIENT is set).
    # Non-SSH processes (the local daemon) have no per-task login shell to
    # re-read, so leave them alone.
    def self.ssh_session? : Bool
      !ENV["SSH_CLIENT"]?.presence.nil? || !ENV["SSH_CONNECTION"]?.presence.nil?
    end

    def self.fingerprint : String
      paths = [] of String
      if home = ENV["HOME"]?.presence
        HOME_FILES.each { |name| paths << File.join(home, name) }
        HOME_DIRS.each { |name| collect_dir(paths, File.join(home, name)) }
      end
      paths.concat(ETC_FILES)
      ETC_DIRS.each { |dir| collect_dir(paths, dir) }
      if bash_env = ENV["BASH_ENV"]?.presence
        paths << bash_env
      end

      String.build do |io|
        paths.uniq.sort!.each do |path|
          info = begin
            File.info(path)
          rescue
            nil
          end
          io << path << ':'
          if info
            io << info.size << ':' << info.modification_time.to_unix_ms
          else
            io << '-'
          end
          io << '\n'
        end
      end
    end

    private def self.collect_dir(paths : Array(String), dir : String) : Nil
      paths << dir
      return unless Dir.exists?(dir)
      begin
        Dir.children(dir).sort.each { |child| paths << File.join(dir, child) }
      rescue
      end
    end
  end
end
