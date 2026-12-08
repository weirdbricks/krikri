require "../minitest_helper"
require "file_utils"
require "digest/sha1"
require "system/user"

# A refused chown syscall is a TASK FAILURE in real Ansible: basic.py's
# set_owner_if_different calls fail_json(path=..., msg='chown failed',
# exception=ex) on the OSError, and set_group_if_different the same with
# 'chgrp failed'. copy.cr/template.cr used to rescue File::Error and
# report the unchanged success instead, so a non-root task whose owner:
# named another user silently did nothing where ansible-playbook failed.
#
# The owner: root case needs a NON-root run (a root process may chown to
# anyone, so there is nothing to refuse).
describe "copy plugin - refused chown syscall" do
  it "fails with basic.py's bare 'chown failed' plus the OSError and the stat block" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    dir = PluginSpecHelper.tmp_path("copy-chown-syscall")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "owned.conf")

    result = PluginSpecHelper.run("copy", {
      "content" => "payload\n",
      "dest"    => dest,
      "owner"   => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    result["exception"].as_s.must_match(/Operation not permitted/)
    result["path"].as_s.must_equal(dest)
    # fail_json's own add_path_info appends the path's stat block.
    result["owner"].as_s.must_equal((System::User.find_by?(id: LibC.getuid.to_s) || raise "unexpected nil").username)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end

describe "template plugin - refused chown syscall" do
  it "fails with basic.py's bare 'chown failed', the OSError and the rendered checksum" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    dir = PluginSpecHelper.tmp_path("template-chown-syscall")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "rendered.conf")

    result = PluginSpecHelper.run("template", {
      "content" => "payload\n",
      "dest"    => dest,
      "owner"   => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    result["exception"].as_s.must_match(/Operation not permitted/)
    result["path"].as_s.must_equal(dest)
    result["checksum"].as_s.must_equal(Digest::SHA1.hexdigest("payload\n"))
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "fails the equal-content attribute reconciliation the same way" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    dir = PluginSpecHelper.tmp_path("template-chown-syscall-equal")
    FileUtils.mkdir_p(dir)
    dest = File.join(dir, "rendered.conf")
    File.write(dest, "same\n")

    result = PluginSpecHelper.run("template", {
      "content" => "same\n",
      "dest"    => dest,
      "owner"   => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed")
    result["exception"].as_s.must_match(/Operation not permitted/)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
