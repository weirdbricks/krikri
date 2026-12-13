require "../minitest_helper"
require "file_utils"

# fetch's dest-dir creation failure surface.
#
# Real fetch's `flat: false` layout is dest/<hostname>/<src> and the
# containing directories are created on the CONTROLLER inside the action
# plugin's run() (makedirs_safe). When an ancestor is a non-directory -
# dest=/etc/passwd on a local connection lands the file at
# /etc/passwd/target/etc/hostname, and /etc/passwd is a file - the
# AnsibleError escapes run() uncaught: CPython's os.makedirs reports the
# first component it failed to mkdir ("[Errno 20] Not a directory:
# b'<path>'"), the executor prefixes the registered msg with
# "Task failed: ", and the result carries no `file` key (live-verified vs
# ansible-core 2.21.6). fetch.cr previously reported Crystal's own
# mkdir_p wording ("Unable to create local directories(<dir>): Unable to
# create directory: ... File exists").
private def with_temp_dir(&)
  dir = File.tempname("fetch-destdir-spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "fetch dest-dir creation failure" do
  it "fails with makedirs_safe's message when a dest ancestor is a file (controller-side AnsibleError shape)" do
    with_temp_dir do |dir|
      parent = File.join(dir, "parent")
      File.write(parent, "i am a file, not a directory\n")

      src = File.join(dir, "source.txt")
      File.write(src, "fetch me\n")

      result = PluginSpecHelper.run("fetch", {
        "src"  => src,
        "dest" => File.join(parent, "target", "etc"),
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      dest_dir = File.dirname(File.join(parent, "target", "etc", "localhost", src))
      result["msg"].as_s.must_equal(
        "Task failed: Unable to create local directories '#{dest_dir}': " \
        "[Errno 20] Not a directory: b'#{File.join(parent, "target")}'")
      result["file"]?.must_be_nil
    end
  end
end
