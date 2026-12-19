require "../minitest_helper"
require "file_utils"
require "http/server"

# Regression for the symlink/TOCTOU class in the DeepSeek review (finding #5):
# plugins used to build target-side temp paths from a URL basename or a small
# Random.rand(100000..999999) range and then write to them with
# symlink-following opens, so a local user could pre-plant /tmp/<that exact
# path> as a symlink to any file and have the plugin (running as root) clobber
# the target through it (for the 6-digit range: plant all 900k paths and every
# run hits one).
#
# The fix stages downloads through an O_EXCL/0600 pre-created file
# inside a fresh ansible-tmp module dir (never a predictable /tmp path
# written through a bare open), so a pre-planted path is never used.
# Both properties are asserted below: the planted path is untouched, and
# the download's own staging path (exposed as `src` in the result) is in
# Ansible's module-tmpdir shape rather than the old predictable
# 6-digit /tmp form.

# crystal spec ran this setup in Spec.before_suite and captured
# `RACE_BASE` in each example's closure; minitest compiles `it` bodies
# as methods, so the once-per-process setup is file-level constants.
# The dir is unique per process (each suite run rebuilds it), matching
# the classic before_suite's rm_rf+mkdir-fresh semantics.
private RACE_DIR = begin
  dir = File.join(Dir.tempdir, "symlink-race-#{Random::Secure.hex(4)}")
  FileUtils.rm_rf(dir) if Dir.exists?(dir)
  Dir.mkdir_p(File.join(dir, "src"))
  File.write(File.join(dir, "src", "canary.txt"), "sentinel")
  `tar czf #{File.join(dir, "race.tar.gz")} -C #{File.join(dir, "src")} canary.txt`
  # The file the planted symlink points at (what an attacker wants root to
  # clobber through the predictable temp path).
  File.write(File.join(dir, "target.txt"), "sentinel")
  dir
end

RACE_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/race.tar.gz"
    context.response.status_code = 200
    IO.copy(File.open(File.join(RACE_DIR, "race.tar.gz")), context.response)
  else
    context.response.status_code = 404
  end
end
RACE_ADDRESS = RACE_TEST_SERVER.bind_unused_port
spawn { RACE_TEST_SERVER.listen }
Fiber.yield
RACE_BASE = "http://#{RACE_ADDRESS}"

private def old_unarchive_path : String
  # The exact shape unarchive.cr used before the fix.
  "/tmp/.krikri-playbook-unarchive-123456"
end

describe "plugin temp-file symlink race hardening" do
  it "does not follow a symlink planted at the old predictable unarchive download path" do
    target = File.join(RACE_DIR, "target.txt")
    planted = old_unarchive_path
    File.delete(planted) if File.exists?(planted) || File.symlink?(planted)
    File.symlink(target, planted)

    dest = File.join(RACE_DIR, "dest")
    FileUtils.rm_rf(dest) if Dir.exists?(dest)
    Dir.mkdir_p(dest)

    result = PluginSpecHelper.run("unarchive", {
      "src"  => "#{RACE_BASE}/race.tar.gz",
      "dest" => dest,
      # Real's action plugin refuses a URI src when remote_src is falsy
      # ("Unsupported option, an URI src ...", pinned by the #3106 corpus
      # case), so the fetch_file download path this probe hardens is only
      # reachable with remote_src: true.
      "remote_src" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # The download itself landed in the plugin's own temp file and extracted...
    File.read(File.join(dest, "canary.txt")).must_equal("sentinel")
    # ...and the pre-planted symlink was neither replaced nor followed...
    File.symlink?(planted).must_equal(true)
    File.read(target).must_equal("sentinel")
    # ...and the staging path is in Ansible's own module-tmpdir shape
    # (this is what deterministically fails against the old code, whose
    # result src was /tmp/.krikri-playbook-unarchive-<6 digits>), with
    # Ansible's own staged-name shape (fetch_file's _split_multiext):
    # race.tar.gz -> race<8 random>.tar.gz - the last two suffix
    # components move to the tempfile's suffix, unlike splitext.
    staging = result["src"].as_s
    staging.wont_match(/-[0-9]{6}$/)
    staging.must_match(/\/\.ansible\/tmp\/ansible-tmp-[\d.]+-\d+-\d+\/race[a-z0-9]{8}\.tar\.gz$/)
    # ...and the ansible-tmp module dir was cleaned up with the file.
    Dir.exists?(File.dirname(staging)).must_equal(false)
  end
end
