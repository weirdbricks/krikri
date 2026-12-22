require "../minitest_helper"
require "file_utils"
require "system/user"
require "system/group"

# Issue #3212: yum_repository's file-common attributes/SELinux parameters
# (basic.py's set_fs_attributes_if_different) must match ansible-core.
describe "yum_repository file attributes and SELinux (issue 3212)" do
  private def yum3212_repo_dir(label : String) : String
    dir = PluginSpecHelper.tmp_path("yum3212-#{label}")
    Dir.mkdir_p(dir)
    dir
  end

  private def yum3212_fake_bin(label : String, scripts : Hash(String, String)) : String
    dir = PluginSpecHelper.tmp_path("yum3212-bin-#{label}")
    Dir.mkdir_p(dir)
    scripts.each do |name, body|
      path = File.join(dir, name)
      File.write(path, body)
      File.chmod(path, 0o755)
    end
    dir
  end

  private def yum3212_params(dir : String, name : String) : Hash(String, String)
    {
      "name"        => name,
      "description" => "d",
      "baseurl"     => "https://example.com",
      "reposdir"    => dir,
    }
  end

  private def yum3212_attr_scripts : Hash(String, String)
    lsattr = <<-'SH'
      #!/bin/sh
      if [ -f "$YUM3212_ATTR_STATE" ]; then
        cat "$YUM3212_ATTR_STATE"
      else
        printf -- '--------------e------- %s\n' "$YUM3212_ATTR_TARGET"
      fi
      SH
    chattr = <<-'SH'
      #!/bin/sh
      printf '%s\n' "$*" >> "$YUM3212_ATTR_LOG"
      op="$1"
      flags="${op#?}"
      printf -- '--------------%s------- %s\n' "$flags" "$2" > "$YUM3212_ATTR_STATE"
      exit 0
      SH
    {"lsattr" => lsattr, "chattr" => chattr}
  end

  it "applies attributes via chattr, converges, and reports drift in check mode" do
    dir = yum3212_repo_dir("attrs")
    bin = yum3212_fake_bin("attrs", yum3212_attr_scripts)
    log = PluginSpecHelper.tmp_path("yum3212-attrs-log")
    state = PluginSpecHelper.tmp_path("yum3212-attrs-state")
    target = File.join(dir, "attrs.repo")
    env = {
      "PATH"                => "#{bin}:/usr/bin:/bin",
      "YUM3212_ATTR_LOG"    => log,
      "YUM3212_ATTR_STATE"  => state,
      "YUM3212_ATTR_TARGET" => target,
    }

    created = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs"), env: env)
    created["changed"].as_bool.must_equal(true)
    created.as_h.has_key?("failed").must_equal(false)

    checked = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs").merge({
      "attributes" => "+i", "_ansible_check_mode" => "true",
    }), env: env)
    checked["changed"].as_bool.must_equal(true)
    checked.as_h.has_key?("failed").must_equal(false)
    File.exists?(log).must_equal(false)

    applied = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs").merge({
      "attributes" => "+i",
    }), env: env)
    applied["changed"].as_bool.must_equal(true)
    applied.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["+i #{target}"])

    warm = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs").merge({
      "attributes" => "+i",
    }), env: env)
    warm["changed"].as_bool.must_equal(false)
    warm.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["+i #{target}"])

    dash = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs").merge({
      "attributes" => "-i",
    }), env: env)
    dash["changed"].as_bool.must_equal(true)
    dash.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["+i #{target}", "-i #{target}"])

    dash_warm = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrs").merge({
      "attributes" => "-i",
    }), env: env)
    dash_warm["changed"].as_bool.must_equal(true)
    File.read(log).lines.must_equal(["+i #{target}", "-i #{target}", "-i #{target}"])
  end

  it "reports chattr failures with basic.py's msg, details and path stat block" do
    dir = yum3212_repo_dir("chattr-fail")
    bin = yum3212_fake_bin("chattr-fail", {
      "lsattr" => "#!/bin/sh\nprintf -- '--------------e------- %s\\n' \"$2\"\n",
      "chattr" => "#!/bin/sh\nprintf 'out'\nprintf 'boom\\n' >&2\nexit 1\n",
    })

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "chattrfail").merge({
      "attributes" => "+i",
    }), env: {"PATH" => "#{bin}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chattr failed")
    result["details"].as_s.must_equal("Error while setting attributes: outboom\n")
    path = File.join(dir, "chattrfail.repo")
    result["path"].as_s.must_equal(path)
    result["uid"].as_i64.must_equal(File.info(path).owner_id.to_i64)
    result["gid"].as_i64.must_equal(File.info(path).group_id.to_i64)
    result["owner"].as_s.must_equal((System::User.find_by?(id: File.info(path).owner_id.to_s) || raise "no owner").username)
    result["group"].as_s.must_equal((System::Group.find_by?(id: File.info(path).group_id.to_s) || raise "no group").name)
    result["mode"].as_s.matches?(/\A0[0-7]{3,4}\z/).must_equal(true)
    result["state"].as_s.must_equal("file")
    result["size"].as_i64.must_equal(File.size(path))
  end

  it "treats stderr from a zero-exit chattr as a failure like basic.py" do
    dir = yum3212_repo_dir("chattr-stderr")
    bin = yum3212_fake_bin("chattr-stderr", {
      "lsattr" => "#!/bin/sh\nprintf -- '--------------e------- %s\\n' \"$2\"\n",
      "chattr" => "#!/bin/sh\nprintf 'warn\\n' >&2\nexit 0\n",
    })

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "chattrstderr").merge({
      "attributes" => "+i",
    }), env: {"PATH" => "#{bin}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("chattr failed")
    result["details"].as_s.must_equal("Error while setting attributes: warn\n")
  end

  it "skips attributes when chattr is absent and treats a null attributes as absent" do
    dir = yum3212_repo_dir("attr-missing")
    bin = yum3212_fake_bin("attr-missing", {
      "lsattr" => "#!/bin/sh\nprintf -- '--------------e------- %s\\n' \"$2\"\n",
    })
    env = {"PATH" => bin}

    created = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrnobin").merge({
      "attributes" => "+i",
    }), env: env)
    created["changed"].as_bool.must_equal(true)
    created.as_h.has_key?("failed").must_equal(false)
    absent = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrnobin").merge({
      "attributes" => "+i",
    }), env: env)
    absent["changed"].as_bool.must_equal(false)
    absent.as_h.has_key?("failed").must_equal(false)

    log = PluginSpecHelper.tmp_path("yum3212-attr-null-log")
    bin2 = yum3212_fake_bin("attr-null", yum3212_attr_scripts)
    null_attr = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attrnull").merge({
      "attributes" => Krikri::NONE_SENTINEL,
    }), env: {
      "PATH"                => "#{bin2}:/usr/bin:/bin",
      "YUM3212_ATTR_LOG"    => log,
      "YUM3212_ATTR_STATE"  => PluginSpecHelper.tmp_path("yum3212-attr-null-state"),
      "YUM3212_ATTR_TARGET" => File.join(dir, "attrnull.repo"),
    })
    null_attr["changed"].as_bool.must_equal(true)
    null_attr.as_h.has_key?("failed").must_equal(false)
    File.exists?(log).must_equal(false)
  end

  it "resolves the attr alias and warns when both spellings are set" do
    dir = yum3212_repo_dir("attr-alias")
    bin = yum3212_fake_bin("attr-alias", yum3212_attr_scripts)
    log = PluginSpecHelper.tmp_path("yum3212-attr-alias-log")
    state = PluginSpecHelper.tmp_path("yum3212-attr-alias-state")
    target = File.join(dir, "attralias.repo")
    env = {
      "PATH"                => "#{bin}:/usr/bin:/bin",
      "YUM3212_ATTR_LOG"    => log,
      "YUM3212_ATTR_STATE"  => state,
      "YUM3212_ATTR_TARGET" => target,
    }

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "attralias").merge({
      "attributes" => "+a", "attr" => "+d",
    }), env: env)

    result["changed"].as_bool.must_equal(true)
    result.as_h.has_key?("failed").must_equal(false)
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Both option attributes and its alias attr are set.",
    ])
    File.read(log).lines.must_equal(["+d #{target}"])
    File.read(target).wont_include("attr =")
  end

  it "accepts SELinux options as a no-op when SELinux is not enabled" do
    skip "SELinux is enabled on this host" if Dir.exists?("/sys/fs/selinux")
    dir = yum3212_repo_dir("selinux-noop")
    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selinuxnoop").merge({
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    }))

    result.as_h.has_key?("failed").must_equal(false)
    result["changed"].as_bool.must_equal(true)
    File.read(File.join(dir, "selinuxnoop.repo")).must_include("name = d\n")
  end

  private def yum3212_selinux_env(label : String, initial : String, default_ctx : String? = nil,
                                  fail : Bool = false) : {String, String, Hash(String, String)}
    scratch = PluginSpecHelper.tmp_path("yum3212-sel-#{label}")
    shim_dir = File.join(scratch, "bin")
    fs_dir = File.join(scratch, "selinuxfs")
    Dir.mkdir_p(shim_dir)
    Dir.mkdir_p(fs_dir)
    File.write(File.join(fs_dir, "mls"), "1\n")
    state = File.join(scratch, "context")
    log = File.join(scratch, "chcon.log")
    File.write(File.join(shim_dir, "ls"), <<-'SH')
      #!/bin/sh
      if [ -f "$YUM3212_SELINUX_STATE" ]; then
        cat "$YUM3212_SELINUX_STATE"
      else
        printf '%s\n' "$YUM3212_SELINUX_INITIAL"
      fi
      SH
    File.write(File.join(shim_dir, "chcon"), <<-'SH')
      #!/bin/sh
      printf '%s\n' "$*" >> "$YUM3212_SELINUX_LOG"
      if [ -n "$YUM3212_SELINUX_FAIL" ]; then
        printf "chcon: invalid context: '%s': Invalid argument\n" "$2" >&2
        exit 1
      fi
      printf '%s\n' "$2" > "$YUM3212_SELINUX_STATE"
      exit 0
      SH
    File.write(File.join(shim_dir, "matchpathcon"), <<-'SH')
      #!/bin/sh
      if [ -n "$YUM3212_SELINUX_DEFAULT" ]; then
        printf '%s\n' "$YUM3212_SELINUX_DEFAULT"
        exit 0
      fi
      exit 1
      SH
    File.chmod(File.join(shim_dir, "ls"), 0o755)
    File.chmod(File.join(shim_dir, "chcon"), 0o755)
    File.chmod(File.join(shim_dir, "matchpathcon"), 0o755)
    env = {
      "PATH"                    => "#{shim_dir}:/usr/bin:/bin",
      "KRIKRI_SELINUX_FS_PATH"  => fs_dir,
      "YUM3212_SELINUX_STATE"   => state,
      "YUM3212_SELINUX_LOG"     => log,
      "YUM3212_SELINUX_INITIAL" => initial,
    }
    env["YUM3212_SELINUX_DEFAULT"] = default_ctx if default_ctx
    env["YUM3212_SELINUX_FAIL"] = "1" if fail
    {state, log, env}
  end

  it "applies SELinux contexts, converges, and reports drift in check mode" do
    dir = yum3212_repo_dir("selinux")
    state, log, env = yum3212_selinux_env("apply", "system_u:object_r:var_t:s0")

    created = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selapply").merge({
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    }), env: env)
    created["changed"].as_bool.must_equal(true)
    created.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["-h system_u:object_r:etc_t:s0 #{File.join(dir, "selapply.repo")}"])

    warm = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selapply").merge({
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    }), env: env)
    warm["changed"].as_bool.must_equal(false)
    warm.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["-h system_u:object_r:etc_t:s0 #{File.join(dir, "selapply.repo")}"])

    File.write(state, "system_u:object_r:var_t:s0\n")
    checked = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selapply").merge({
      "seuser" => "system_u", "setype" => "etc_t", "selevel" => "s0",
      "_ansible_check_mode" => "true",
    }), env: env)
    checked["changed"].as_bool.must_equal(true)
    checked.as_h.has_key?("failed").must_equal(false)
    File.read(log).lines.must_equal(["-h system_u:object_r:etc_t:s0 #{File.join(dir, "selapply.repo")}"])
  end

  it "resolves _default SELinux parts via matchpathcon" do
    dir = yum3212_repo_dir("selinux-default")
    _state, log, env = yum3212_selinux_env("default", "system_u:object_r:var_t:s0",
      default_ctx: "system_u:object_r:usr_t:s0")

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "seldefault").merge({
      "setype" => "_default",
    }), env: env)
    result.as_h.has_key?("failed").must_equal(false)
    result["changed"].as_bool.must_equal(true)
    File.read(log).lines.must_equal(["-h system_u:object_r:usr_t:s0 #{File.join(dir, "seldefault.repo")}"])
  end

  it "reports SELinux context failures with basic.py's shape" do
    dir = yum3212_repo_dir("selinux-fail")
    _state, _log, env = yum3212_selinux_env("fail", "system_u:object_r:var_t:s0", fail: true)

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selfail").merge({
      "setype" => "bad_t",
    }), env: env)

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("invalid selinux context: [Errno 22] Invalid argument")
    path = File.join(dir, "selfail.repo")
    result["path"].as_s.must_equal(path)
    result["state"].as_s.must_equal("file")
    result["secontext"].as_s.must_equal("system_u:object_r:var_t:s0")
    result["cur_context"].as_a.map(&.as_s).must_equal(["system_u", "object_r", "var_t", "s0"])
    result["new_context"].as_a.map(&.as_s).must_equal(["system_u", "object_r", "bad_t", "s0"])
    input_was = result["input_was"].as_a
    input_was.size.must_equal(4)
    input_was[0].raw.must_be_nil
    input_was[1].raw.must_be_nil
    input_was[2].as_s.must_equal("bad_t")
    input_was[3].raw.must_be_nil
  end

  it "ignores explicit null SELinux options on an SELinux-enabled host" do
    dir = yum3212_repo_dir("selinux-null")
    _state, log, env = yum3212_selinux_env("null", "system_u:object_r:var_t:s0")
    PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selnull"), env: env)

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "selnull").merge({
      "seuser" => Krikri::NONE_SENTINEL, "serole" => Krikri::NONE_SENTINEL,
      "setype" => Krikri::NONE_SENTINEL, "selevel" => Krikri::NONE_SENTINEL,
    }), env: env)
    result["changed"].as_bool.must_equal(false)
    result.as_h.has_key?("failed").must_equal(false)
    File.exists?(log).must_equal(false)
  end

  it "applies a real chattr attribute when the filesystem supports it" do
    dir = yum3212_repo_dir("real-attr")
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?(dir)

    result = PluginSpecHelper.run("yum_repository", yum3212_params(dir, "realattr").merge({
      "attributes" => "-i",
    }))
    result.as_h.has_key?("failed").must_equal(false)
    result["changed"].as_bool.must_equal(true)
    File.file?(File.join(dir, "realattr.repo")).must_equal(true)
  end
end
