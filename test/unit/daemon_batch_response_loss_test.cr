require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# The batch transport's half of daemon_fresh_spawn_response_loss_test's rule:
# a request that reached a handshake-proven daemon has no known outcome when
# its response is lost, so #daemon_send_batch must raise
# DaemonDispatchUnknownError (the caller fails those steps) rather than a raw
# transport error the caller would answer by re-sending the whole group as a
# script - which would re-execute possibly non-idempotent modules.
private def batch_loss_host : String
  "daemon-batch-#{Random::Secure.hex(4)}.invalid"
end

private def batch_ready_frame_b64 : String
  io = IO::Memory.new
  payload = %({"daemon":"ready"})
  io.write_bytes(payload.bytesize.to_u32, IO::ByteFormat::BigEndian)
  io.print(payload)
  Base64.strict_encode(io.to_s)
end

private def write_batch_fake_ssh(path : String) : Nil
  File.write(path, "#!/bin/bash\nprintf '%s' '#{batch_ready_frame_b64}' | base64 -d\nsleep 60\n")
  File.chmod(path, 0o755)
end

describe "SSHManager.daemon_send_batch on a freshly spawned daemon" do
  it "raises DaemonDispatchUnknownError when a handshake-proven daemon's response is lost" do
    dir = PluginSpecHelper.tmp_path("fresh-spawn-daemon-batch")
    Dir.mkdir_p(dir)
    fake_ssh = File.join(dir, "fake-ssh")
    write_batch_fake_ssh(fake_ssh)
    host = batch_loss_host
    steps = [
      {module_name: "command", config: JSON.parse(%({"params": {"_raw_params": "echo one"}})), ignore_errors: false},
      {module_name: "command", config: JSON.parse(%({"params": {"_raw_params": "echo two"}})), ignore_errors: false},
    ]
    begin
      ex = assert_raises(Krikri::SSHManager::DaemonDispatchUnknownError) do
        Krikri::SSHManager.daemon_send_batch(host, "spec-user", nil, "/var/tmp/krikri/command",
          steps, timeout: 2, ssh_executable: fake_ssh)
      end
      ex.message.to_s.must_include("response was lost")
    ensure
      Krikri::SSHManager.clear_daemon_for_spec(host, "spec-user", nil, nil)
      Krikri::SSHManager.clear_daemon_failures(host, "spec-user", nil)
    end
  end
end
