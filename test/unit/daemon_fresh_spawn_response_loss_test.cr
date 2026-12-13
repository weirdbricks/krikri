require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# A daemon this call spawned itself is handshake-proven alive by the time
# #daemon_send writes its request (SSHManager.spawn_daemon's
# PluginDaemon.await_ready greeting check), so a lost response afterwards
# means the module MAY already have run - the same "dispatched, verdict
# unknown" class an already-cached daemon's lost response falls in. It
# must never fall back to the one-shot path, which re-executes the module
# from scratch and is therefore unsafe for a non-idempotent action.
#
# The "ssh" here is a local script, named through ssh_executable exactly
# like a wrapper would be: it greets, then never answers - a fresh spawn
# whose handshake succeeded and whose response is lost.
private def fresh_spawn_host : String
  "daemon-fresh-#{Random::Secure.hex(4)}.invalid"
end

private def ready_frame_b64 : String
  io = IO::Memory.new
  payload = %({"daemon":"ready"})
  io.write_bytes(payload.bytesize.to_u32, IO::ByteFormat::BigEndian)
  io.print(payload)
  Base64.strict_encode(io.to_s)
end

private def write_fake_ssh(path : String) : Nil
  File.write(path, "#!/bin/bash\nprintf '%s' '#{ready_frame_b64}' | base64 -d\nsleep 60\n")
  File.chmod(path, 0o755)
end

describe "SSHManager.daemon_send on a freshly spawned daemon" do
  it "raises DaemonDispatchUnknownError when a handshake-proven daemon's response is lost" do
    dir = PluginSpecHelper.tmp_path("fresh-spawn-daemon")
    Dir.mkdir_p(dir)
    fake_ssh = File.join(dir, "fake-ssh")
    write_fake_ssh(fake_ssh)
    host = fresh_spawn_host
    begin
      ex = assert_raises(Krikri::SSHManager::DaemonDispatchUnknownError) do
        Krikri::SSHManager.daemon_send(host, "spec-user", nil, "/var/tmp/krikri/command", "command",
          JSON.parse(%({"params": {"_raw_params": "echo hi"}})), timeout: 2, ssh_executable: fake_ssh)
      end
      ex.message.to_s.must_include("response was lost")
    ensure
      Krikri::SSHManager.clear_daemon_for_spec(host, "spec-user", nil, nil)
      Krikri::SSHManager.clear_daemon_failures(host, "spec-user", nil)
    end
  end
end
