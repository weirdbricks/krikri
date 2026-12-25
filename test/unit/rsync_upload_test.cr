require "../minitest_helper"
require "file_utils"
require "../../src/krikri/ssh_manager"
require "../../src/krikri/rsync_upload"

# Issue #3519: plugin-binary uploads no longer depend on a local `rsync`
# binary (openrsync-crystal runs the protocol in-process, still over the ssh
# child), and any failure returns false so the plugin manager keeps its scp
# fallback.
describe "SSHManager in-process rsync upload (issue #3519)" do
  # exclusive!, not serial!: PATH is replaced outright, so a non-serial test
  # spawning a tool meanwhile found nothing (`iconv` in TextFileIO's tests).
  exclusive!
  it "returns false without raising when no ssh/rsync/which exists on PATH" do
    dir = PluginSpecHelper.tmp_path("rsync-absent-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    previous_path = ENV["PATH"]?
    begin
      ENV["PATH"] = dir
      local = File.join(dir, "payload")
      File.write(local, "x")
      Krikri::SSHManager.rsync_upload_batch("192.0.2.1", "root", [local], "/tmp", 22).must_equal(false)
      Krikri::SSHManager.rsync_upload("192.0.2.1", "root", local, "/tmp/payload", 22).must_equal(false)
    ensure
      previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
    end
  end

  it "transfers a batch through a local ssh stand-in and stock remote rsync" do
    skip("no local rsync for remote-server stand-in") if Process.find_executable("rsync").nil?

    dir = PluginSpecHelper.tmp_path("rsync-upload-#{Random::Secure.hex(4)}")
    dest = File.join(dir, "dest")
    FileUtils.mkdir_p(dest)
    # Named `ssh` so the openrsync ssh shard adds its `--` guard and the
    # options all sit before the host, exactly as for the real binary.
    fake_ssh = File.join(dir, "ssh")
    File.write(fake_ssh, <<-SH)
      #!/bin/sh
      while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
      [ "$#" -gt 0 ] && shift
      [ "$#" -gt 0 ] && shift
      exec sh -c "$*"
      SH
    File.chmod(fake_ssh, 0o755)

    first = File.join(dir, "alpha")
    second = File.join(dir, "beta")
    File.write(first, "alpha-bytes")
    File.write(second, "beta-bytes")

    Krikri::SSHManager.rsync_upload_batch(
      "fake-renamed-target", "root", [first, second], dest, 22,
      ssh_executable: fake_ssh
    ).must_equal(true)

    File.read(File.join(dest, "alpha")).must_equal("alpha-bytes")
    File.read(File.join(dest, "beta")).must_equal("beta-bytes")
    (File.info(File.join(dest, "alpha")).permissions.value & 0o777).must_equal(0o755)
  end
end
