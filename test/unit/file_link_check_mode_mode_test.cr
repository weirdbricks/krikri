require "../minitest_helper"
require "file_utils"

# `file: state=link` over an already-correct symlink still runs real
# file.py's set_fs_attributes_if_different, so its set_mode_if_different
# compares `mode:` against basic.py's os.lstat of the path
# load_file_common_arguments resolved: the link's TARGET with the default
# follow: true, the link itself (always 0777, never changeable on Linux)
# with follow: false. Under --check a difference returns changed before any
# chmod is attempted; a real run over a follow: false link chmods through
# the link, re-reads the link's unchanged 0777 and reports ok, so only the
# check-mode side is observable. buluma.timezone's
# `mode: '0644'` + `follow: false` /etc/localtime task hit exactly that
# (issue #2133), where the previous unconditional skip of `mode:` for
# state=link reported ok. Verified against ansible-playbook 2.21.6.
describe "file state=link mode comparison (file_link_check_mode_mode_test.cr)" do
  it "reports changed under --check when follow: false and mode: differs from the link's 0777" do
    dir = PluginSpecHelper.tmp_path("link-check-mode", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "zone")
    File.write(target, "")
    File.chmod(target, 0o644)
    dest = File.join(dir, "localtime")
    File.symlink(target, dest)

    result = PluginSpecHelper.run("file", {
      "src"                 => target,
      "dest"                => dest,
      "state"               => "link",
      "mode"                => "0644",
      "follow"              => "false",
      "_ansible_check_mode" => "true",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    File.readlink(dest).must_equal(target)
    File.info(target).permissions.value.must_equal(0o644)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "reports ok under --check when follow: false and mode: matches the link's 0777" do
    dir = PluginSpecHelper.tmp_path("link-check-mode-0777", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "zone")
    File.write(target, "")
    dest = File.join(dir, "localtime")
    File.symlink(target, dest)

    result = PluginSpecHelper.run("file", {
      "src"                 => target,
      "dest"                => dest,
      "state"               => "link",
      "mode"                => "0777",
      "follow"              => "false",
      "_ansible_check_mode" => "true",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "compares the target's mode under --check with the default follow" do
    dir = PluginSpecHelper.tmp_path("link-check-mode-follow", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "zone")
    File.write(target, "")
    File.chmod(target, 0o644)
    dest = File.join(dir, "localtime")
    File.symlink(target, dest)

    matching = PluginSpecHelper.run("file", {
      "src"                 => target,
      "dest"                => dest,
      "state"               => "link",
      "mode"                => "0644",
      "_ansible_check_mode" => "true",
    })
    differing = PluginSpecHelper.run("file", {
      "src"                 => target,
      "dest"                => dest,
      "state"               => "link",
      "mode"                => "0600",
      "_ansible_check_mode" => "true",
    })

    matching["changed"].as_bool.must_equal(false)
    differing["changed"].as_bool.must_equal(true)
    File.info(target).permissions.value.must_equal(0o644)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "stays ok in a real run over a follow: false link, leaving the target's mode alone" do
    dir = PluginSpecHelper.tmp_path("link-real-mode", Random::Secure.hex(4))
    FileUtils.mkdir_p(dir)
    target = File.join(dir, "zone")
    File.write(target, "")
    File.chmod(target, 0o644)
    dest = File.join(dir, "localtime")
    File.symlink(target, dest)

    result = PluginSpecHelper.run("file", {
      "src"    => target,
      "dest"   => dest,
      "state"  => "link",
      "mode"   => "0600",
      "follow" => "false",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    File.info(target).permissions.value.must_equal(0o644)
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
