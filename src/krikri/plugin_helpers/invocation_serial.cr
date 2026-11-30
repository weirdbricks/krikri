module Krikri
  # Ansible names a module's timestamped backup after the pid of the
  # PYTHON PROCESS that made it (`backup_local`'s
  # `<path>.<pid>.<YYYY-MM-DD@HH:MM:SS>~`), and that process is fresh for
  # every task and every loop iteration - which is what keeps two backups
  # of one destination, taken inside the same second, from colliding.
  # krikri's persistent plugin daemon serves a host's whole play from ONE
  # process, so a bare Process.pid repeats for every task: a loop copying
  # over one dest left a single backup where ansible leaves one per
  # iteration (the second-resolution timestamp does not separate them
  # either). This returns a pid-shaped number that is unique per module
  # invocation within the daemon, so the name keeps both its
  # ansible-compatible shape and its uniqueness. The pid stays part of the
  # value because two daemons (two local-connection hosts, or two become
  # users) can write the same path on one machine.
  module PluginInvocation
    @@serial = Atomic(Int64).new(0)

    def self.serial : Int64
      Process.pid.to_i64 * 1_000_000_i64 + @@serial.add(1)
    end
  end
end
