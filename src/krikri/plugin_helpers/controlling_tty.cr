module Krikri
  # Gives the CURRENT (plugin) process a controlling terminal, so that
  # anything it spawns afterwards can `open("/dev/tty")`.
  #
  # Why this exists: ansible-core's ssh connection plugin asks for a
  # remote pty on essentially every module invocation - see
  # `plugins/connection/ssh.py`:
  #
  #     use_tty = self.get_option('use_tty')
  #     ...
  #     if not in_data and sudoable and use_tty:
  #         args = ('-tt', self.host, cmd)
  #
  # and `sudoable` is True for ordinary module dispatch (it is only
  # forced False for the internal `dd`-based put_file/fetch_file
  # helpers). So under Ansible the whole remote process tree - the
  # module, and whatever subprocess a `command:`/`shell:` task spawns -
  # inherits a controlling terminal, and `/dev/tty` is openable there.
  #
  # This engine's `SSHManager` never passes `-t`/`-tt`, deliberately:
  # the same channel carries each plugin's JSON `PluginResult` back to
  # the controller, and a pty would merge stderr into stdout, translate
  # LF to CRLF, and change buffering - i.e. it would risk corrupting the
  # result protocol for all 100+ plugins, on every path (one-shot exec,
  # the `bash -s` batch script, and the length-prefixed persistent
  # daemon pipe alike). So instead of asking ssh for a tty, the process
  # that actually needs one manufactures its own, entirely on the target
  # host and entirely off the transport:
  #
  #   posix_openpt -> setsid -> TIOCSCTTY on the pty slave
  #
  # Nothing about the ssh channel changes: stdin/stdout/stderr of this
  # process are untouched (still the pipes the transport handed us), so
  # the JSON result travels back byte-for-byte as before. The pty is a
  # side channel that only `/dev/tty` opens reach.
  #
  # Found via the Galaxy role `imntreal.smallstep_ca`, whose
  # `command: step ca init ...` task fails under this engine with
  # "error allocating terminal: open /dev/tty: no such device or
  # address" while ansible-playbook succeeds - the `step` CLI
  # opens /dev/tty unconditionally to render a banner, even when (as
  # there) every credential comes from `--password-file` and it never
  # actually reads from it.
  #
  # This is a REMOTE-only need. Real's local connection never asks ssh
  # for a pty, so a local module's children carry exactly the terminal
  # ansible-playbook itself inherited - usually none when the controller
  # runs detached. The spawn plugins therefore call #ensure only when the
  # executor marked the payload `__krikri_remote_tty`: manufacturing one
  # for a local run makes a /dev/tty reader that real answers with EOF -
  # sudo's password prompt - block forever instead (issue #1728).
  module ControllingTty
    # Linux asm-generic/ioctls.h. `arg: 0` = don't steal the tty from
    # another session (impossible for a pty we just allocated anyway).
    # Deliberately namespaced here rather than at top level: the
    # `expect` plugin defines its own top-level TIOCSCTTY and both land
    # in the same fat-plugin compilation unit.
    TIOCSCTTY = 0x540E_u64

    # Linux O_NOCTTY - opening a terminal with it must never make that
    # terminal the caller's controlling one as a side effect (only the
    # explicit TIOCSCTTY below is allowed to do that).
    O_NOCTTY = 0o400

    # Crystal's own LibC bindings define VMIN but not VTIME
    # (termios.cr) - Linux's c_cc index for it.
    VTIME = 5

    @@attempted = false
    @@acquired = false
    # Held for the life of the process on purpose. The master keeps the
    # pty alive (so a write to /dev/tty by a child never gets EIO), and
    # the slave keeps a reader-visible endpoint open (so the drain fiber
    # below parks on an empty read instead of spinning on EOF).
    @@master : IO::FileDescriptor? = nil
    # The slave end as a spawnable IO - see #slave_io.
    @@slave : IO::FileDescriptor? = nil
    # That slave's device path (/dev/pts/N) - see #slave_name.
    @@slave_name : String? = nil

    # Idempotent: safe to call before every spawn, and in particular
    # safe in the `--persistent-daemon` remote half, where one resident
    # process serves many tasks and must only ever do this once.
    #
    # Returns true if this process has a controlling terminal when it
    # returns. Never raises and never changes behavior on failure: if
    # anything here is unavailable (no /dev/ptmx, no permission,
    # already a session leader of a session that lost its tty, a
    # non-Linux target), the caller simply proceeds exactly as it did
    # before this existed.
    def self.ensure : Bool
      return @@acquired if @@attempted
      @@attempted = true
      @@acquired = present? || acquire
    end

    # The manufactured pty's slave end, or nil when no tty could be
    # manufactured (local run, pty-less target).
    #
    # Real hands a `command:` child exactly this, as its stdin: `ssh -tt`
    # allocates a remote pty for the ssh session, the module process
    # inherits it, and AnsibleModule.run_command passes stdin=None (so
    # the child inherits it too) unless the task sets `stdin:`. A
    # program's own `[ -t 0 ]` branch therefore takes its interactive
    # path - nix's installer prints one dot per store path only there,
    # and that progress line was the whole `ableton.nix` difference
    # (issue #2143). configure_slave's VMIN=0/VTIME=0 is what makes the
    # read side behave like real's already-closed controller stdin: a
    # read returns 0 at once instead of parking for a line.
    #
    # Only a remote dispatch may ask: this manufactures a tty where none
    # exists, which real's local connection never has (issue #1728).
    def self.slave_io : IO::FileDescriptor?
      self.ensure
      @@slave
    end

    # The device path of the terminal this process holds (/dev/pts/N), or
    # nil when it has none and none could be manufactured.
    #
    # sshd exports the device of the pty it allocated for a `ssh -tt`
    # session as SSH_TTY, so a role reading `ansible_env` sees a device
    # name. This transport carries no pty (see the module comment), so the
    # only device name this process can honestly report is the pty it
    # manufactured for itself - which is what the fact reports when real's
    # session had one (issue #2302).
    def self.slave_name : String?
      self.ensure
      @@slave_name
    end

    # True if this process already has a controlling terminal - the
    # normal case for `ansible_connection=local` runs from an
    # interactive shell, where the plugin binary inherits the user's own
    # terminal and there is nothing to do.
    def self.present? : Bool
      fd = LibC.open("/dev/tty", LibC::O_RDWR | O_NOCTTY)
      return false if fd < 0
      LibC.close(fd)
      true
    end

    private def self.acquire : Bool
      master_fd = LibC.posix_openpt(LibC::O_RDWR | O_NOCTTY)
      return false if master_fd < 0

      if LibC.grantpt(master_fd) != 0 || LibC.unlockpt(master_fd) != 0
        LibC.close(master_fd)
        return false
      end

      name_ptr = LibC.ptsname(master_fd)
      if name_ptr.null?
        LibC.close(master_fd)
        return false
      end
      device = String.new(name_ptr)

      # TIOCSCTTY only works for a session leader with no controlling
      # terminal. Under ssh this process is a child of the remote
      # `bash`, so setsid() succeeds; under `sudo -n -u <become_user>`
      # with sudo's own pty handling it may already BE the leader, in
      # which case setsid() fails with EPERM and that is fine.
      if LibC.setsid < 0 && LibC.getsid(0) != Process.pid
        LibC.close(master_fd)
        return false
      end

      slave_fd = LibC.open(device, LibC::O_RDWR)
      if slave_fd < 0
        LibC.close(master_fd)
        return false
      end

      LibC.ioctl(slave_fd, TIOCSCTTY, 0)

      unless present?
        LibC.close(slave_fd)
        LibC.close(master_fd)
        return false
      end

      configure_slave(slave_fd)

      # A pty master is a character device, so Crystal's own auto-
      # detection wraps it non-blocking/evented - which is what the
      # drain fiber below needs (a blocking read(2) on a fiber would
      # park the whole thread and deadlock the Process#wait the caller
      # is about to do). Both ends are close-on-exec so neither fd
      # leaks into the spawned command.
      master = IO::FileDescriptor.new(master_fd)
      master.close_on_exec = true
      LibC.fcntl(slave_fd, LibC::F_SETFD, LibC::FD_CLOEXEC)
      @@master = master
      # The slave is a character device too, so the wrapper's own
      # auto-detection flips it non-blocking - but real's sshd pty is
      # blocking, and a child inheriting O_NONBLOCK would see EAGAIN
      # where real sees a terminal that is merely at EOF.
      slave = IO::FileDescriptor.new(slave_fd)
      IO::FileDescriptor.set_blocking(slave_fd, true)
      @@slave = slave
      @@slave_name = device

      # A pty's line discipline holds only a few KB. Nothing on the
      # controller ever reads this side (Ansible's equivalent
      # bytes end up mixed into ssh's stdout and are discarded when the
      # module's JSON is parsed out of it), so without a reader a
      # program that writes more than that to /dev/tty would block
      # forever. Drain and discard.
      spawn drain(master)

      true
    end

    private def self.drain(master : IO::FileDescriptor) : Nil
      buffer = Bytes.new(4096)
      loop do
        break if master.read(buffer) == 0
      end
    rescue
      # Master closed / EIO at process teardown - nothing to do.
    end

    # Canonical-mode ICANON with the default VMIN=1 would make a read of
    # /dev/tty block forever waiting for a line nobody will ever type.
    # Ansible's remote pty is fed by ssh from a controller stdin
    # that is closed, so a read there sees EOF rather than hanging;
    # VMIN=0/VTIME=0 is the closest local equivalent - a read returns 0
    # immediately instead of blocking. ECHO off for the same reason
    # `expect` turns it off: nothing should be echoed back into the
    # stream we are discarding.
    private def self.configure_slave(slave_fd : LibC::Int) : Nil
      termios = uninitialized LibC::Termios
      return unless LibC.tcgetattr(slave_fd, pointerof(termios)) == 0

      termios.c_lflag &= ~((LibC::ICANON | LibC::ECHO).to_u32)
      termios.c_cc[LibC::VMIN] = 0_u8
      termios.c_cc[VTIME] = 0_u8
      LibC.tcsetattr(slave_fd, LibC::TCSANOW, pointerof(termios))
    end
  end
end

lib LibC
  fun posix_openpt(flags : Int) : Int
  fun grantpt(fd : Int) : Int
  fun unlockpt(fd : Int) : Int
  fun ptsname(fd : Int) : Char*
  fun getsid(pid : PidT) : PidT
  # Signatures deliberately identical to the ones plugins/expect.cr
  # declares - both files land in the same fat-plugin compilation unit,
  # where a differing signature for the same fun would not compile.
  fun setsid : PidT
  fun ioctl(fd : Int, request : ULong, ...) : Int
end
