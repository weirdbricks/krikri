require "../minitest_helper"
require "file_utils"
require "digest/sha1"
require "system/user"
require "system/group"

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

private def attr_syscall_lstat_gid(path : String) : UInt32
  s = uninitialized LibC::Stat
  LibC.lstat(path, pointerof(s))
  s.st_gid
end

private def attr_syscall_stat_gid(path : String) : UInt32
  s = uninitialized LibC::Stat
  LibC.stat(path, pointerof(s))
  s.st_gid
end

private ATTR_SYSCALL_EXTRA_GROUP = begin
  primary = `id -gn`.strip
  `id -Gn`.split.find { |group| group != primary }
end

# BasePlugin#apply_owner_group_mode (shared by the community.crypto file
# plugins and apt_repository) is basic.py's set_fs_attributes_if_different
# owner/group/mode tail: a refused chown/chgrp fails the task, a symlink is
# lchown'd rather than its target changed, and a symbolic mode is resolved
# the way _symbolic_mode_to_octal does instead of a blind chmod(1).
describe "openssl_publickey plugin - shared file attribute failures" do
  it "fails a fresh write whose chown is refused with basic.py's failure shape" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    key = PluginSpecHelper.tmp_path("chown-fresh.key")
    pub = PluginSpecHelper.tmp_path("chown-fresh.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => pub,
      "privatekey_path" => key,
      "owner"           => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed")
    result["exception"].as_s.must_match(/Operation not permitted/)
    result["path"].as_s.must_equal(pub)
    result["owner"].as_s.must_equal((System::User.find_by?(id: LibC.getuid.to_s) || raise "unexpected nil").username)
    result["mode"].as_s.must_equal("0%03o" % (File.info(pub).permissions.value.to_i & 0o7777))
  end

  it "fails the idempotent attribute reconciliation on a refused chown" do
    skip "chown to root always succeeds when running as root" if PluginSpecHelper.running_as_root?
    key = PluginSpecHelper.tmp_path("chown-idem.key")
    pub = PluginSpecHelper.tmp_path("chown-idem.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`
    PluginSpecHelper.run("openssl_publickey", {"path" => pub, "privatekey_path" => key})

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => pub,
      "privatekey_path" => key,
      "owner"           => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed")
    result["exception"].as_s.must_match(/Operation not permitted/)
  end

  it "keeps the path and stat block on an unresolvable owner lookup" do
    key = PluginSpecHelper.tmp_path("owner-lookup.key")
    pub = PluginSpecHelper.tmp_path("owner-lookup.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`
    PluginSpecHelper.run("openssl_publickey", {"path" => pub, "privatekey_path" => key})
    info = File.info(pub)

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => pub,
      "privatekey_path" => key,
      "owner"           => "kpg_nosuchuser_3874",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chown failed: failed to look up user kpg_nosuchuser_3874")
    result["path"].as_s.must_equal(pub)
    result["uid"].as_i64.must_equal(info.owner_id.to_i64)
    result["gid"].as_i64.must_equal(info.group_id.to_i64)
    result["owner"].as_s.must_equal((System::User.find_by?(id: info.owner_id) || raise "unexpected nil").username)
    result["group"].as_s.must_equal((System::Group.find_by?(id: info.group_id) || raise "unexpected nil").name)
    result["mode"].as_s.must_equal("0%03o" % (info.permissions.value.to_i & 0o7777))
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal(File.size(pub))
  end

  it "keeps the path and stat block on an unresolvable group lookup" do
    key = PluginSpecHelper.tmp_path("group-lookup.key")
    pub = PluginSpecHelper.tmp_path("group-lookup.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`
    PluginSpecHelper.run("openssl_publickey", {"path" => pub, "privatekey_path" => key})
    info = File.info(pub)

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => pub,
      "privatekey_path" => key,
      "group"           => "kpg_nosuchgroup_3874",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chgrp failed: failed to look up group kpg_nosuchgroup_3874")
    result["path"].as_s.must_equal(pub)
    result["uid"].as_i64.must_equal(info.owner_id.to_i64)
    result["gid"].as_i64.must_equal(info.group_id.to_i64)
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal(File.size(pub))
  end

  it "resolves a symbolic mode natively without shelling to chmod(1)" do
    key = PluginSpecHelper.tmp_path("symbolic-mode.key")
    pub = PluginSpecHelper.tmp_path("symbolic-mode.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`
    PluginSpecHelper.run("openssl_publickey", {"path" => pub, "privatekey_path" => key})
    File.chmod(pub, 0o640)

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => pub,
      "privatekey_path" => key,
      "mode"            => "go-rwx",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    (File.info(pub).permissions.value.to_i & 0o7777).must_equal(0o600)
  end

  it "lchowns a symlink path itself without touching its target" do
    skip "needs a supplementary group distinct from the primary one" unless grp = ATTR_SYSCALL_EXTRA_GROUP
    key = PluginSpecHelper.tmp_path("symlink-owner.key")
    target = PluginSpecHelper.tmp_path("symlink-owner-target.pub")
    link = PluginSpecHelper.tmp_path("symlink-owner-link.pub")
    `openssl genrsa -out #{key} 1024 2>/dev/null`
    PluginSpecHelper.run("openssl_publickey", {"path" => target, "privatekey_path" => key})
    File.symlink(target, link)
    target_gid = attr_syscall_stat_gid(target)
    group_gid = `getent group #{grp} | cut -d: -f3`.strip.to_u32

    result = PluginSpecHelper.run("openssl_publickey", {
      "path"            => link,
      "privatekey_path" => key,
      "group"           => grp,
    })

    result["failed"]?.must_be_nil
    attr_syscall_lstat_gid(link).must_equal(group_gid)
    attr_syscall_stat_gid(target).must_equal(target_gid)
  end
end
