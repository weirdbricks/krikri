require "../minitest_helper"
require "file_utils"

# Issue #2250 (lfit.system-update, round 29937512): `package:` with
# `upgrade: dist` and no `name:` reported `ok` on a host with pending
# updates, where ansible-playbook reported `changed` and the recap counted
# the change. Ansible's package action plugin forwards `upgrade:` to the
# apt module, whose main() runs `apt-get dist-upgrade` over the whole
# pending set and reports changed whenever apt actually upgraded
# something; this module ignored the parameter and fell through to its
# "Nothing to do" exit, so the host was never patched on either engine's
# cold run.
private def with_apt_upgrade_shim(stdout : String, exit_code : Int32 = 0, &)
  dir = PluginSpecHelper.tmp_path("fake-apt-upgrade")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "apt-get"), <<-SH)
    #!/bin/sh
    printf '%s\\n' "$*" > "#{dir}/argv"
    cat <<'KRIKRI_FAKE_APT_EOF'
    #{stdout}
    KRIKRI_FAKE_APT_EOF
    exit #{exit_code}
    SH
  File.chmod(File.join(dir, "apt-get"), 0o755)
  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, dir
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
  end
end

describe "package: upgrade: with no name (issue 2250)" do
  it "reports changed when apt has pending upgrades to apply" do
    with_apt_upgrade_shim(
      "NOTE: This is only a simulation!\nReading package lists...\n" \
      "Building dependency tree...\nReading state information...\n" \
      "Calculating upgrade...\nThe following packages will be upgraded:\n" \
      "  crystal\n1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    ) do |env, dir|
      result = PluginSpecHelper.run("package", {
        "upgrade"             => "dist",
        "_ansible_check_mode" => "true",
        "use"                 => "apt",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      # apt.py runs upgrade() with its own check_arg, so the simulate run
      # is what the task registers as stdout.
      File.read(File.join(dir, "argv")).must_include("--simulate dist-upgrade")
    end
  end

  it "reports ok when the upgrade run has nothing to do" do
    with_apt_upgrade_shim(
      "NOTE: This is only a simulation!\nReading package lists...\n" \
      "Building dependency tree...\nReading state information...\n" \
      "Calculating upgrade...\n0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    ) do |env, _dir|
      result = PluginSpecHelper.run("package", {
        "upgrade"             => "dist",
        "_ansible_check_mode" => "true",
        "use"                 => "apt",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end
  end

  it "spells upgrade: safe as apt-get upgrade --with-new-pkgs" do
    with_apt_upgrade_shim(
      "The following packages will be upgraded:\n  crystal\n" \
      "1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    ) do |env, dir|
      PluginSpecHelper.run("package", {
        "upgrade"      => "safe",
        "use"          => "apt",
        "_environment" => env,
      })

      File.read(File.join(dir, "argv")).must_include("upgrade --with-new-pkgs")
    end
  end

  it "keeps upgrade: no a no-op" do
    result = PluginSpecHelper.run("package", {
      "upgrade" => "no",
      "use"     => "apt",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(false)
    # `upgrade: no` is apt's default spelled out, so this is the nameless
    # install-family exit: install([]) retvals plus main()'s cache keys,
    # no msg (live-verified vs 2.21.6, issue #2614).
    result.as_h.has_key?("msg").must_equal(false)
    result["cache_updated"].as_bool.must_equal(false)
    result.as_h.has_key?("cache_update_time").must_equal(true)
  end
end
