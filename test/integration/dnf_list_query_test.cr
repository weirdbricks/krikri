require "../minitest_helper"
require "file_utils"

# Ansible.builtin.dnf/yum treat a scalar `list:` value as a QUERY,
# never as packages to act on - `dnf: {list: updates}` lists available
# updates and returns {"changed": false, "results": [...]}. The dnf/yum
# plugins' parse_package_names used to concatenate a scalar `list:` into
# the package names instead, so `dnf: {list: updates}` ran
# `dnf install updates` and failed with "Error: Unable to find a match:
# updates" where ansible-playbook succeeded (rc=0). Found via
# oatakan.rhel_upgrade's own "check for missing updates (dnf)" task
# (round 310183).
#
# There is no real dnf on the spec host, so a fake `dnf`/`yum`
# executable is put on PATH printing realistic `dnf list <spec>` output -
# the plugin shells out through remote_exec -> LocalExecutor, which
# inherits the process environment, exactly like the real thing does on
# a target host.
FAKE_LIST_OUTPUT = [
  "Last metadata expiration check: 0:00:32 ago on Fri 11 Sep 2026 02:13:26 AM EDT.",
  "",
  "Available Upgrades",
  "kernel.x86_64                        5.14.0-427.13.1.el9_4     baseos",
  "kernel-tools.x86_64                  5.14.0-427.13.1.el9_4     baseos",
  "openssl-libs.x86_64                  1:1.1.1k-9.el8_7          security",
].join("\n") + "\n"

def with_fake_pkg_manager(name : String, output : String, &block)
  bin_dir = File.tempname("krikri-fake-pkgmgr")
  Dir.mkdir_p(bin_dir)
  script = File.join(bin_dir, name)
  File.write(script, "#!/bin/sh\nprintf '%s' \"#{output}\"")
  File.chmod(script, 0o755)
  # ENV is process-global, so the whole block holds ENV_MUTEX like every
  # other PATH-shimming helper (with_recording_pkg_managers, with_rpm_key_shims, ...).
  PluginSpecHelper::ENV_MUTEX.synchronize do
    previous = ENV["PATH"]?
    ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
    begin
      block.call
    ensure
      previous ? (ENV["PATH"] = previous) : ENV.delete("PATH")
    end
  end
  FileUtils.rm_r(bin_dir)
end

describe "dnf/yum list: query mode" do
  exclusive! # PATH is process-wide: a concurrent test's child would inherit the shim
  it "returns a results array for the magic `updates` spec instead of installing it" do
    with_fake_pkg_manager("dnf", FAKE_LIST_OUTPUT) do
      result = PluginSpecHelper.run("dnf", {
        "list"  => "updates",
        "state" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      result["changed"].as_bool.must_equal(false)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      results = result["results"].as_a
      results.size.must_equal(3)

      first = results[0].as_h
      first["name"].as_s.must_equal("kernel")
      first["arch"].as_s.must_equal("x86_64")
      first["version"].as_s.must_equal("5.14.0")
      first["release"].as_s.must_equal("427.13.1.el9_4")
      first["repo"].as_s.must_equal("baseos")
      # Ansible's _package_dict reports epoch as a STRING always ("0" when
      # unset) and spells nevra/envra WITHOUT it.
      first["epoch"].as_s.must_equal("0")
      first["envra"].as_s.must_equal("0:kernel-5.14.0-427.13.1.el9_4.x86_64")
      first["nevra"].as_s.must_equal("0:kernel-5.14.0-427.13.1.el9_4.x86_64")

      with_epoch = results[2].as_h
      with_epoch["name"].as_s.must_equal("openssl-libs")
      with_epoch["epoch"].as_s.must_equal("1")
      with_epoch["version"].as_s.must_equal("1.1.1k")
      with_epoch["release"].as_s.must_equal("9.el8_7")
      with_epoch["envra"].as_s.must_equal("1:openssl-libs-1.1.1k-9.el8_7.x86_64")
      with_epoch["nevra"].as_s.must_equal("1:openssl-libs-1.1.1k-9.el8_7.x86_64")
    end
  end

  it "does the same through the yum plugin" do
    with_fake_pkg_manager("yum", FAKE_LIST_OUTPUT) do
      result = PluginSpecHelper.run("yum", {
        "list"  => "updates",
        "state" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["results"].as_a.size.must_equal(3)
      result["results"].as_a[0].as_h["name"].as_s.must_equal("kernel")
    end
  end

  # Issue #2436 (ccdc.cpp_required_tools, Rocky 9): dnf pads each column to
  # the widest value it prints, so a row whose name fills the name column
  # exactly leaves only ONE space before the version - the row below is that
  # round's own capture from the role's 24-name install. Reading that single
  # space as part of the first column glued the version onto the name and put
  # the repo in the version slot, which raised "Index out of bounds" and
  # turned the whole task into a plugin crash where real ansible reported its
  # per-spec failures.
  it "parses a row whose name fills its column, leaving one space before the version" do
    # dnf's own column widths for that listing: the name column is 43 wide
    # (42-character names leave exactly one space), the version column 36.
    tight_row = "texlive-collection-fontsrecommended.noarch".ljust(43) + "9:20200406-26.el9_2".ljust(36) + "appstream"
    output = [
      "Available Packages",
      tight_row,
      "zstd.x86_64".ljust(43) + "1.5.5-1.el9".ljust(36) + "baseos",
    ].join("\n") + "\n"

    with_fake_pkg_manager("dnf", output) do
      result = PluginSpecHelper.run("dnf", {
        "list"  => "texlive-collection-fontsrecommended",
        "state" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      results = result["results"].as_a
      results.size.must_equal(2)

      tight = results[0].as_h
      tight["name"].as_s.must_equal("texlive-collection-fontsrecommended")
      tight["arch"].as_s.must_equal("noarch")
      tight["epoch"].as_s.must_equal("9")
      tight["version"].as_s.must_equal("20200406")
      tight["release"].as_s.must_equal("26.el9_2")
      tight["repo"].as_s.must_equal("appstream")
      tight["envra"].as_s.must_equal("9:texlive-collection-fontsrecommended-20200406-26.el9_2.noarch")
      tight["nevra"].as_s.must_equal("9:texlive-collection-fontsrecommended-20200406-26.el9_2.noarch")
    end
  end

  it "returns an empty results array when nothing matches" do
    with_fake_pkg_manager("dnf", "Last metadata expiration check: 0:00:32 ago\n") do
      result = PluginSpecHelper.run("dnf", {
        "list"  => "updates",
        "state" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["results"].as_a.size.must_equal(0)
    end
  end
end
