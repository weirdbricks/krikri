require "openrsync-crystal-ssh"
require "./ssh_manager"

module Krikri
  # In-process plugin-binary uploads over the rsync wire protocol.
  #
  # Replaces the controller-side `rsync` subprocess that used to be spawned
  # from SSHManager: openrsync-crystal-core speaks the protocol and
  # openrsync-crystal-ssh runs the ssh child, so krikri needs no local rsync
  # binary except for the synchronize module's own rsync CLI contract.
  #
  # The remote end still needs a stock `rsync --server`; every failure here
  # returns false so PluginManager keeps its per-file scp fallback.
  class SSHManager
    # The core transfer options equivalent to the old argv:
    # `rsync -az --no-o --no-g --chmod=<mode>`. Owner/group preservation is
    # explicitly off so a root controller does not recreate its own uid/gid on
    # the target (issue #729).
    def self.rsync_upload_options(mode : Int32 = 0o755) : OpenRsyncCrystalCore::Options
      OpenRsyncCrystalCore::Options.new(
        recursive: true,
        preserve_links: true,
        preserve_perms: true,
        preserve_times: true,
        preserve_uids: false,
        preserve_gids: false,
        devices: true,
        specials: true,
        compress: true,
        chmod: OpenRsyncCrystalCore::ChmodSpec.parse(mode.to_s(8)),
      )
    end

    # The ssh words the in-process transport hands to the ssh child, in the
    # same order the rsync `-e` command carried them. Public as a spec seam.
    def self.rsync_upload_ssh_args(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      password : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      host_key_checking : Bool? = nil,
    ) : Array(String)
      args = [] of String
      args += effective_ssh_args
      args += strict_host_key_args(host_key_checking)
      args += port_option(port)
      args += identity_option(identity_file)
      args += no_password_auth_args(password)
      args += ["-o", "ConnectTimeout=#{CliOptions.timeout}"]
      args += CliOptions.extra_ssh_args + extra_args
      args += persistence_control_args(args, control_path)
      args += askpass_args
      args
    end

    # The ssh record openrsync-crystal-ssh spawns from: the program is
    # ansible_ssh_executable (or ssh), and every option word stays exact in
    # extra_args so `-o Port=`/`-o IdentityFile=` and their ordering match the
    # rest of krikri's transports.
    def self.rsync_upload_ssh_options(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      password : String? = nil,
      extra_args : Array(String) = [] of String,
      ssh_executable : String? = nil,
      host_key_checking : Bool? = nil,
    ) : OpenRsyncCrystalSsh::Options
      OpenRsyncCrystalSsh::Options.new(
        program: ssh_executable || "ssh",
        extra_args: rsync_upload_ssh_args(
          control_path, identity_file, port, password, extra_args,
          ssh_executable, host_key_checking
        ),
      )
    end

    # Runs one push through openrsync-crystal-ssh. Any openrsync failure
    # (including an invalid ssh option shape) is a false answer to the
    # caller's scp fallback, never an exception out of upload.
    private def self.openrsync_push(
      control_path : String,
      identity_file : String?,
      port : Int32?,
      password : String?,
      extra_args : Array(String),
      ssh_executable : String?,
      host_key_checking : Bool?,
      host : String,
      local_sources : Array(String),
      remote_sink : String,
      mode : Int32,
    ) : Bool
      # A password has no per-call env channel into the spawned ssh child;
      # rely on an already-established ControlMaster (round trip 1 of the
      # plugin upload opens it otherwise). Without one, report failure so
      # the caller's scp path handles authentication, rather than risk an
      # interactive password prompt on the protocol pipes.
      return false if password && !File.exists?(control_path)

      options = rsync_upload_options(mode)
      ssh = rsync_upload_ssh_options(
        control_path, identity_file, port, password, extra_args,
        ssh_executable, host_key_checking
      )

      begin
        outcome = TimingProfile.measure("transport.rsync", "transport") do
          OpenRsyncCrystalSsh::Transport.connect(options, :sender,
            host: host,
            ssh: ssh,
            sources: local_sources,
            sink: remote_sink,
          ) do |session|
            OpenRsyncCrystalCore::Sender.new(session, options, local_sources).run
          end
        end
        outcome.ok?
      rescue
        false
      end
    end

    # Upload one file using the in-process rsync protocol.
    # Returns true if successful, false on any failure (caller falls back to scp).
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

      password = password_for(host, user, port)
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection))
      ok = openrsync_push(
        control_path, identity_file, port, password, extra_args,
        ssh_executable, host_key_checking_for(host, user, port, connection),
        host, [local_path], remote_path, mode
      )
      if ok
        @@stats["files_uploaded"] += 1
      end
      ok
    end

    # Batch upload multiple files to one remote directory using the
    # in-process rsync protocol (one ssh session for the whole batch).
    # Returns true if successful, false on any failure (caller falls back to scp).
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
      return false if local_files.empty?

      init

      password = password_for(host, user, port)
      control_path = get_control_path(host, user, port, connection_sig(identity_file, extra_args, password, ssh_executable), connection_option_user(user, connection))
      ok = openrsync_push(
        control_path, identity_file, port, password, extra_args,
        ssh_executable, host_key_checking_for(host, user, port, connection),
        host, local_files, "#{remote_dir}/", mode
      )
      if ok
        @@stats["files_uploaded"] += local_files.size
      end
      ok
    end
  end
end
