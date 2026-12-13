require "../minitest_helper"
require "file_utils"

# Regression specs for plugins/patch.cr, the native port of
# ansible.posix.patch added for issue #2484 (juju4.ipsumdump's "Focal |
# patch SIOCGSTAMP for latest kernel headers", whose task krikri dropped as
# "uses unimplemented plugin" - the role's `make` then compiled unpatched
# source and failed, diverging every later task in juju4.zeek).
#
# Shapes pinned here, all from ansible.posix 2.1.0's patch.py:
# - idempotency is a REVERSE dry run, so a second run of the same patch
#   answers changed: false and writes nothing;
# - --check applies as a dry run: changed without touching the file;
# - the module's own check order (src readable, dest writable, basedir
#   present, required-one-of) decides which message surfaces;
# - a patch that does not apply fails with patch's own stderr as msg.
#
# The action-plugin half - `src:` looked up in files/ and transferred -
# belongs to TaskExecutor#stage_controller_side_src; the playbook cases at
# the bottom cover the task and handler call sites.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private PATCH_BIN    = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

PATCH_HEADER = "--- src/fromdevice.cc.orig\t2021-07-04 00:06:48.987000000 +0000\n" \
               "+++ src/fromdevice.cc\t2021-07-04 00:07:40.366000000 +0000\n"
PATCHED_TEXT = [
  "#include <sys/ioctl.h>",
  "",
  "void FromDevice::selected(int fd, int mask)",
  "{",
  "    p->timestamp_anno().set_timeval_ioctl(fd, SIOCGSTAMP);",
  "}",
  "",
].join("\n")

private def patch_hunk(replacement : String) : String
  PATCH_HEADER + [
    "@@ -3,6 +3,6 @@",
    " void FromDevice::selected(int fd, int mask)",
    " {",
    "-    p->timestamp_anno().set_timeval_ioctl(fd, SIOCGSTAMP);",
    "+    p->timestamp_anno().set_timeval_ioctl(fd, #{replacement});",
    " }",
    "",
  ].join("\n")
end

# A scratch tree holding the patch's target (basedir/src/fromdevice.cc) and
# the patch file itself, both outside any case directory.
private def patch_tree(name : String, replacement : String = "SIOCGSTAMP_OLD") : NamedTuple(patch: String, basedir: String, target: String)
  root = PluginSpecHelper.tmp_path("patch-#{name}-#{Random::Secure.hex(4)}")
  basedir = File.join(root, "ipsumdump-1.86")
  FileUtils.mkdir_p(File.join(basedir, "src"))
  target = File.join(basedir, "src", "fromdevice.cc")
  File.write(target, PATCHED_TEXT)
  patch = File.join(root, "patch-src-fromdevice.cc")
  File.write(patch, patch_hunk(replacement))
  {patch: patch, basedir: basedir, target: target}
end

private def run_patch(params : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run("patch", params)
end

private def tmp_file(name : String, content : String = "") : String
  path = PluginSpecHelper.tmp_path("patch-#{name}-#{Random::Secure.hex(4)}")
  File.write(path, content)
  path
end

describe "patch plugin" do
  it "applies the patch once, then reports the already-applied tree unchanged" do
    tree = patch_tree("apply")

    first = run_patch({"src" => tree[:patch], "basedir" => tree[:basedir]})
    first["changed"].as_bool.must_equal(true)
    first["failed"]?.try(&.as_bool?).must_equal(nil)
    File.read(tree[:target]).must_include("SIOCGSTAMP_OLD")

    second = run_patch({"src" => tree[:patch], "basedir" => tree[:basedir]})
    second["changed"].as_bool.must_equal(false)
  end

  it "reports changed in check mode without writing the file" do
    tree = patch_tree("check")

    result = run_patch({"src" => tree[:patch], "basedir" => tree[:basedir], "_ansible_check_mode" => "true"})
    result["changed"].as_bool.must_equal(true)
    File.read(tree[:target]).must_include("SIOCGSTAMP);")
  end

  it "reverts an applied patch with state absent" do
    tree = patch_tree("absent")
    run_patch({"src" => tree[:patch], "basedir" => tree[:basedir]})

    reverted = run_patch({"src" => tree[:patch], "basedir" => tree[:basedir], "state" => "absent"})
    reverted["changed"].as_bool.must_equal(true)
    File.read(tree[:target]).must_include("SIOCGSTAMP);")
  end

  it "fails with the module's own src message for an unreadable patch file" do
    tree = patch_tree("missing-src")
    missing = File.join(tree[:basedir], "nope.cc")

    result = run_patch({"src" => missing, "basedir" => tree[:basedir], "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("src #{missing} doesn't exist or not readable")
  end

  it "fails with the module's own basedir message when the directory is absent" do
    tree = patch_tree("missing-basedir")
    absent = File.join(tree[:basedir], "no-such-dir")

    result = run_patch({"src" => tree[:patch], "basedir" => absent, "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("basedir #{absent} doesn't exist")
  end

  it "fails with the module's own dest message for an unwritable target" do
    tree = patch_tree("dest")
    dest = tmp_file("dest-target", "content\n")
    File.chmod(dest, 0o444)

    result = run_patch({"src" => tree[:patch], "dest" => dest, "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("dest #{dest} doesn't exist or not writable")
  end

  it "requires one of dest or basedir" do
    tree = patch_tree("required-one-of")

    result = run_patch({"src" => tree[:patch], "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("one of the following is required: dest, basedir")
  end

  it "fails with patch's own stderr when the hunk does not apply" do
    tree = patch_tree("no-apply")
    File.write(tree[:target], "nothing this patch has ever seen\n")

    result = run_patch({"src" => tree[:patch], "basedir" => tree[:basedir], "remote_src" => "true"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("FAILED")
  end

  it "honours strip for the a/ b/ header shape roles usually ship" do
    tree = patch_tree("strip", "SIOCGSTAMP_NEW")
    stripped = File.join(File.dirname(tree[:patch]), "ab.patch")
    File.write(stripped, patch_hunk("SIOCGSTAMP_NEW")
      .sub("--- src/fromdevice.cc.orig", "--- a/src/fromdevice.cc")
      .sub("+++ src/fromdevice.cc", "+++ b/src/fromdevice.cc"))

    result = run_patch({"src" => stripped, "basedir" => tree[:basedir], "strip" => "1"})
    result["changed"].as_bool.must_equal(true)
    File.read(tree[:target]).must_include("SIOCGSTAMP_NEW")
  end
end

private def run_patch_playbook(yaml : String, dir : String)
  playbook = File.join(dir, "playbook.yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(PATCH_BIN, ["-i", INVENTORY, playbook], output: output, error: output, chdir: dir)
  {status, output.to_s}
end

# The action-plugin half: a relative `src:` names a controller-side file in
# the playbook's files/ dir (real's _find_needle), which krikri's
# controller-side staging resolves before the module runs - both on the
# ordinary task path and on a handler's, which used to spell the staging
# calls out separately.
describe "patch controller-side src staging" do
  it "resolves a relative src from the playbook's files/ dir" do
    dir = PluginSpecHelper.tmp_path("patch-playbook-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "files"))
    FileUtils.mkdir_p(File.join(dir, "src"))
    target = File.join(dir, "src", "fromdevice.cc")
    File.write(target, PATCHED_TEXT)
    File.write(File.join(dir, "files", "patch-src-fromdevice.cc"), patch_hunk("SIOCGSTAMP_OLD"))

    _status, output = run_patch_playbook(<<-YAML, dir)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: Focal | patch SIOCGSTAMP for latest kernel headers
            ansible.posix.patch:
              src: patch-src-fromdevice.cc
              basedir: #{dir}
      YAML

    output.must_include("changed: [localhost]")
    output.wont_include("uses unimplemented plugin")
    File.read(target).must_include("SIOCGSTAMP_OLD")
  end

  it "runs a patch from a handler as well as from a task" do
    dir = PluginSpecHelper.tmp_path("patch-handler-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(File.join(dir, "files"))
    FileUtils.mkdir_p(File.join(dir, "src"))
    target = File.join(dir, "src", "fromdevice.cc")
    File.write(target, PATCHED_TEXT)
    File.write(File.join(dir, "files", "patch-src-fromdevice.cc"), patch_hunk("SIOCGSTAMP_OLD"))

    _status, output = run_patch_playbook(<<-YAML, dir)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: A change that wants the source patched
            ansible.builtin.debug:
              msg: changed
            changed_when: true
            notify: Patch the kernel headers
        handlers:
          - name: Patch the kernel headers
            ansible.posix.patch:
              src: patch-src-fromdevice.cc
              basedir: #{dir}
      YAML

    output.must_include("RUNNING HANDLER [Patch the kernel headers]")
    output.must_include("changed: [localhost]")
    File.read(target).must_include("SIOCGSTAMP_OLD")
  end
end
