require "../minitest_helper"
require "file_utils"
require "json"

# Issue #3107 (the kpg async_status fuzz rows): async_status.py's cleanup
# runs its unguarded `os.unlink(log_path)` AFTER the os.path.exists gate,
# so on real a status file that vanishes between the two - two hosts
# cleaning one job under `strategy: free` both pass the gate - dies with
# the OS error verbatim over the action plugin's seeded base dict
# (live-verified vs 2.21.6: `could not find job` for the sequential
# shape, `Task failed: Module failed: [Errno 2] No such file or directory:
# '<path>'` for the racing one, and the same brief with `[Errno 13]`
# for a file it cannot delete). krikri's cleanup swallowed every delete
# error ("counts as cleaned up either way"), so the racing pair printed
# `ok` twice where real always fails one of the two, and the [Errno ...]
# shapes were missing from its shape set entirely.
#
# The mapping itself runs in the plugin binary (PluginSpecHelper, same as
# async_status_plugin_test.cr); the PermissionError branch is the one the
# suite can reach deterministically - a status file inside a directory it
# cannot write. The FileNotFoundError branch is the same rescue structure
# over the same seeded base, only reachable by the race itself.
describe "async_status cleanup OS-error crash shapes (issue 3107)" do
  serial! # per-test private HOME handed to the child only

  it "dies with the OS error verbatim when the status file cannot be deleted" do
    skip "running as root: a read-only directory is still writable, so the crash cannot be exercised" if PluginSpecHelper.running_as_root?

    home = File.join(Dir.tempdir, "krikri-async-status-err-#{Random::Secure.hex(4)}")
    async_dir = File.join(home, ".ansible_async")
    Dir.mkdir_p(async_dir)
    status = File.join(async_dir, "kpgjob")
    File.write(status, "{}")
    File.chmod(async_dir, 0o555)
    begin
      result = PluginSpecHelper.run("async_status",
        {"jid" => "kpgjob", "mode" => "cleanup"}, env: {"HOME" => home})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 13] Permission denied: '#{status}'")
      # the seeded base dict carries started/finished false, unlike the
      # not-found fail_json's module-rules True/True pair
      result["started"].as_bool.must_equal(false)
      result["finished"].as_bool.must_equal(false)
      result["ansible_job_id"].as_s.must_equal("kpgjob")
      result["erased"].as_s.must_equal(status)
    ensure
      File.chmod(async_dir, 0o755)
      FileUtils.rm_r(home) if Dir.exists?(home)
    end
  end
end
