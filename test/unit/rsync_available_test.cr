require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# Issue #3448: rsync availability must be a PATH lookup, not a spawned
# `which` (a minimal PATH without `which` crashed the playbook, the same
# #1643 shape sshpass already avoids). rsync_upload/rsync_upload_batch
# return false when rsync is absent, falling back to scp; pin that with
# a PATH holding no rsync and no `which`.
describe "SSHManager rsync availability (issue #3448)" do
  serial! # pins ENV["PATH"]

  it "returns false without raising when PATH has neither rsync nor which" do
    dir = PluginSpecHelper.tmp_path("rsync-absent-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(dir)
    previous_path = ENV["PATH"]?
    begin
      Krikri::SSHManager.rsync_available_for_spec = nil
      ENV["PATH"] = dir
      local = File.join(dir, "payload")
      File.write(local, "x")
      Krikri::SSHManager.rsync_upload_batch("192.0.2.1", "root", [local], "/tmp", 22).must_equal(false)
      Krikri::SSHManager.rsync_upload("192.0.2.1", "root", local, "/tmp/payload", 22).must_equal(false)
    ensure
      Krikri::SSHManager.rsync_available_for_spec = nil
      previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
    end
  end
end
