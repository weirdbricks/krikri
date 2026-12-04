module Krikri
  # Decides whether the service plugin may treat a systemd unit that is
  # INACTIVE by ActiveState as already running because its TriggeredBy=
  # socket is listening. Factored into its own file (like SystemdEnabledState
  # next door) so a spec can require the decision directly without
  # triggering plugins/service.cr's bottom-of-file STDIN entry point.
  #
  # Only the SSH daemon qualifies. Its socket shortcut exists because the
  # connection the plugin runs over is itself what keeps ssh.service active
  # for Ansible's own probe (issue #2285). Every other socket-activated unit
  # (rpcbind, snapd, udev, ...) is a real inactive-at-rest service that
  # Ansible starts; treating its listening socket as "running" made krikri
  # report `ok` where Ansible reports `changed` (issues #2306, #2310).
  module ServiceSocketShortcut
    SSH_UNIT_NAMES = {"ssh", "sshd"}

    # `name` is the unit name as written in the playbook, with or without
    # the optional `.service` suffix.
    def self.ssh_connection_unit?(name : String) : Bool
      SSH_UNIT_NAMES.includes?(name.rchop(".service"))
    end
  end
end
