require "../minitest_helper"
require "file_utils"

# A link syscall that fails (the dest's parent directory missing is the
# common case - nvidia.enroot's `install bash completions` links into
# /etc/bash_completion.d, which the role never creates) goes through
# file.py's fail_json(msg=f"Error while linking: {to_native(e)}",
# path=path) in BOTH ensure_symlink and ensure_hardlink. The OSError text
# it formats carries Python's b'' repr of the two names, src first, and
# the failed result has no stderr key. Verified against ansible-playbook
# 2.21.6 (issue #2114).
describe "file link creation failure (file_link_creation_failure_test.cr)" do
  it "reports Error while linking with both b'' names for a symlink" do
    dir = PluginSpecHelper.tmp_path("link-create-fail", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "target.txt")
    File.write(target, "payload")
    dest = File.join(dir, "missing-dir", "link.lnk")

    result = PluginSpecHelper.run("file", {
      "src"   => target,
      "dest"  => dest,
      "state" => "link",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Error while linking: [Errno 2] No such file or directory: b'#{target}' -> b'#{dest}'"
    )
    result["path"].as_s.must_equal(dest)
    result["stderr"]?.must_be_nil
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "reports the same Error while linking shape for a hard link" do
    dir = PluginSpecHelper.tmp_path("hard-create-fail", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "target.txt")
    File.write(target, "payload")
    dest = File.join(dir, "missing-dir", "link.hard")

    result = PluginSpecHelper.run("file", {
      "src"   => target,
      "dest"  => dest,
      "state" => "hard",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Error while linking: [Errno 2] No such file or directory: b'#{target}' -> b'#{dest}'"
    )
    result["path"].as_s.must_equal(dest)
    result["stderr"]?.must_be_nil
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
