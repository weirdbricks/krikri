require "../minitest_helper"
require "../../src/krikri/ssh_manager"
require "../../src/krikri/connection_settings"

# Issue #2880: the persistent-daemon path dials ssh itself - one spawn per
# daemon start rather than one per task - so ansible-core's
# 1 + reconnection_retries attempts (ssh.py's _ssh_retry) have to apply
# there too. Before this, a flapping endpoint whose FIRST dial was refused
# booked the host UNREACHABLE even with ansible_ssh_retries set.
#
# The stub below is the whole transport: it logs every spawn and fails like a
# refused connect, so the spawn count is the only observable. Deliberately
# not a divergence-corpus case: real ansible has no daemon to compare against
# and its retry narration is display.vv only, so a recording could never
# carry the count.
private SSH_RETRY_DAEMON_WORDING = "ssh: connect to host 192.0.2.1 port 22: Connection refused"

describe "daemon dial retries (issue #2880)" do
  it "makes 1 + retries daemon-spawn attempts before reporting the transport failure" do
    dir = PluginSpecHelper.tmp_path("daemon-retry-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(dir)
    wrapper = File.join(dir, "ssh-wrapper")
    log = File.join(dir, "calls.log")
    File.write(wrapper, <<-SH)
      #!/bin/sh
      printf '%s\\n' "$*" >> #{log}
      echo "#{SSH_RETRY_DAEMON_WORDING}" >&2
      exit 255
      SH
    File.chmod(wrapper, 0o755)

    host = "daemon-retry-#{Random::Secure.hex(4)}.invalid"
    connection = Krikri::ConnectionSettings.new(
      host, "root", 22, nil, nil, [] of String, [] of String,
      wrapper, host, nil, nil, nil, Krikri::AdminUsers::DEFAULT, 2)

    error = assert_raises(Krikri::SSHManager::SshTransportFailureError) do
      Krikri::SSHManager.daemon_send(host, "root", 22, "/var/tmp/krikri/command", "command",
        JSON.parse(%({"params": {"_raw_params": "echo hi"}})),
        ssh_executable: wrapper, connection: connection)
    end

    error.message.to_s.includes?(SSH_RETRY_DAEMON_WORDING).must_equal(true, error.message.to_s)
    File.read(log).lines.size.must_equal(3)
  end
end
