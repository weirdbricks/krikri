require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/filesystem.cr's per-fstype class
# instantiation, pinned against real community.general.filesystem
# (live-verified in Debian podman containers: issue #1856's kpg
# 000018-multi-dpkg_divert-happy check-mode run). Real main() reads
# blkid's TYPE, then instantiates the fstype's class - F2fs.__init__ and
# Btrfs.__init__ resolve their mkfs binary with get_bin_path(required=True)
# there, BEFORE the same-fs/resizefs branches and with no check_mode gate
# (create() is the only check-mode-aware part), so a host without the
# binary fails the task in check mode too. krikri answered `changed`.
describe "filesystem plugin fstype class instantiation" do
  private def existing_device(name : String) : String
    dir = PluginSpecHelper.tmp_path("filesystem-#{name}")
    dev = File.join(dir, "dest.txt")
    FileUtils.mkdir_p(dir)
    File.touch(dev)
    dev
  end

  it "fails a missing mkfs.f2fs in check mode instead of answering changed" do
    skip("mkfs.f2fs is installed here, so real Ansible would not fail at get_bin_path") if Process.find_executable("mkfs.f2fs")

    result = PluginSpecHelper.run("filesystem", {
      "dev"                 => existing_device("f2fs-probe"),
      "fstype"              => "f2fs",
      "state"               => "present",
      "resizefs"            => "true",
      "_ansible_check_mode" => "true",
    })

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.starts_with?(
      %(Failed to find required executable "mkfs.f2fs" in paths: )
    ).must_equal(true, result["msg"].as_s)
  end

  it "reports a missing device before resolving the fstype's mkfs binary" do
    result = PluginSpecHelper.run("filesystem", {
      "dev"    => "/krikri-does-not-exist/dest.txt",
      "fstype" => "f2fs",
      "state"  => "present",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Device /krikri-does-not-exist/dest.txt not found.")
  end

  # filesystem.py's argument_spec spells them `dev(aliases=['device'])` and
  # `fstype(aliases=['type'])`, and AnsibleModule resolves an alias before
  # every check - so the alias spelling reaches the same required-arguments
  # and choices failures the canonical spelling does.
  it "resolves dev's device: and fstype's type: argument-spec aliases" do
    no_dev = PluginSpecHelper.run("filesystem", {"state" => "present", "type" => "ext4"})
    no_dev["msg"].as_s.must_equal("missing required arguments: dev")

    result = PluginSpecHelper.run("filesystem", {
      "device" => "/krikri-does-not-exist/dest.txt",
      "type"   => "krikri_bogus_fs",
      "state"  => "present",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?("value of fstype must be one of: ").must_equal(true, result["msg"].as_s)
  end

  it "never resolves mkfs for state=absent" do
    result = PluginSpecHelper.run("filesystem", {
      "dev"                 => existing_device("absent-probe"),
      "fstype"              => "f2fs",
      "state"               => "absent",
      "_ansible_check_mode" => "true",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
  end
end

# AnsibleModule's argument-spec validation order/wording for the plugin
# path (the controller's baked spec catches playbook runs first), plus
# type=path expansion on dev.
describe "filesystem plugin argument validation and path expansion" do
  it "reports the mutually exclusive pair before missing required dev" do
    result = PluginSpecHelper.run("filesystem",
      {"fstype" => "ext4", "resizefs" => "true", "uuid" => "u"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: resizefs|uuid")
  end

  it "requires fstype when state is present" do
    result = PluginSpecHelper.run("filesystem", {"dev" => "/krikri-no-such-device"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("state is present but all of the following are missing: fstype")
  end

  it "rejects an unsupported parameter with Ansible's wording" do
    result = PluginSpecHelper.run("filesystem",
      {"dev" => "/krikri-no-such-device", "fstype" => "ext4", "bogus" => "1"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (community.general.filesystem) module: bogus. " \
      "Supported parameters include: dev, force, fstype, opts, resizefs, state, uuid (device, type).")
  end

  it "rejects an unconvertible force boolean" do
    result = PluginSpecHelper.run("filesystem",
      {"dev" => "/krikri-no-such-device", "fstype" => "ext4", "force" => "bogus"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(
      "argument 'force' is of type str and we were unable to convert to bool: The value 'bogus' is not a valid boolean. Valid booleans include: "
    ).must_equal(true, result["msg"].as_s)
  end

  it "expands ~ and environment variables in the path-typed dev" do
    home = ENV["HOME"]? || ""
    result = PluginSpecHelper.run("filesystem",
      {"dev" => "~/krikri-no-such-expanded.img", "fstype" => "ext4"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Device #{home}/krikri-no-such-expanded.img not found.")

    result = PluginSpecHelper.run("filesystem",
      {"dev" => "$HOME/krikri-no-such-expanded.img", "fstype" => "ext4"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Device #{home}/krikri-no-such-expanded.img not found.")
  end

  it "warns about both option-and-alias pairs in argument-spec order" do
    result = PluginSpecHelper.run("filesystem",
      {"dev" => "/krikri-no-such-device", "device" => "/krikri-no-such-device",
       "fstype" => "ext4", "type" => "ext4"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Device /krikri-no-such-device not found.")
    result["warnings"].as_a.map(&.as_s).must_equal([
      "Both option fstype and its alias type are set.",
      "Both option dev and its alias device are set.",
    ])
  end
end
