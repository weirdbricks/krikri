require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ssh_manager"

# Issue #3594: run_scp_once mapped a signal-killed scp to exit code 255 via
# `status.exit_code? || 255`, which is ssh(1)'s own transport-failure code.
# Python's Popen.returncode (and so ansible's ssh.py) is the negative signal
# number; _file_transport_command raises a plain AnsibleError transfer
# failure for it, not a retryable unreachable (issue #3595): the message
# ends at the colon with empty stdout/stderr, exactly as real ansible's
# "failed to transfer file to <local> <remote>:" does.
describe "SSHManager scp signal status (issue #3594)" do
  exclusive! # PATH is process-wide

  it "maps a signal-killed scp to a negative transfer-failure code" do
    dir = PluginSpecHelper.tmp_path("ssh-scp-signal-#{Random::Secure.hex(4)}")
    stubs = File.join(dir, "bin")
    FileUtils.mkdir_p(stubs)
    scp = File.join(stubs, "scp")
    log = File.join(dir, "calls")
    File.write(scp, "#!/bin/sh\necho call >> #{log}\nkill -9 $$\n")
    File.chmod(scp, 0o755)
    local = File.join(dir, "src")
    File.write(local, "x")

    original_path = ENV["PATH"]?
    ENV["PATH"] = "#{stubs}:#{original_path}"
    begin
      ex = assert_raises(Krikri::SSHManager::TransferFailureError) do
        Krikri::SSHManager.upload("192.0.2.1", "root", local, "/tmp/dst", port: 22, mode: nil)
      end
      ex.exit_code.must_equal(-9)
      ex.connection_failure?.must_equal(false)
      ex.message.to_s.must_equal("failed to transfer file to #{local} /tmp/dst:")
      Krikri::SSHManager.connection_level_exception?(ex).must_equal(false)
      # A negative return code is not ssh's retryable 255: one attempt only.
      File.read(log).lines.size.must_equal(1)
    ensure
      ENV["PATH"] = original_path if original_path
      FileUtils.rm_rf(dir)
    end
  end
end
