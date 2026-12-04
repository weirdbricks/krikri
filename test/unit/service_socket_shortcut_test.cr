require "../minitest_helper"
require "../../src/krikri/plugin_helpers/service_socket_shortcut"

# The service plugin's socket shortcut (issue #2285) may only apply to the
# SSH daemon, the unit that carries the connection. Any other socket-
# activated unit is genuinely inactive when its ActiveState says so:
# rpcbind (issue #2306/#2310 family) must not be reported as running.
describe "Krikri::ServiceSocketShortcut.ssh_connection_unit?" do
  it "is true for ssh and sshd" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("ssh").must_equal(true)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("sshd").must_equal(true)
  end

  it "is true for ssh.service and sshd.service (optional .service suffix)" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("ssh.service").must_equal(true)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("sshd.service").must_equal(true)
  end

  it "is false for rpcbind, which is TriggeredBy a socket but inactive at rest" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("rpcbind").must_equal(false)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("rpcbind.service").must_equal(false)
  end

  it "is false for snapd and udev, the other socket-triggered units in the field reports" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("snapd").must_equal(false)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("snapd.service").must_equal(false)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("udev").must_equal(false)
  end

  it "is false for an ordinary service such as nginx.service" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("nginx.service").must_equal(false)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("nginx").must_equal(false)
  end

  it "is false for names that merely contain ssh rather than equal it" do
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("openssh-server").must_equal(false)
    Krikri::ServiceSocketShortcut.ssh_connection_unit?("ssh-agent").must_equal(false)
  end
end
