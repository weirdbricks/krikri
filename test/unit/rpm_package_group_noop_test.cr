require "../minitest_helper"
require "file_utils"

# Round 900999 tcosta84.yum: a package-group (`@Group Name`) install was
# never idempotent on a warm rerun - this engine always reported
# changed: true because it trusted exit_code plus the plain-package
# "Nothing to do" text, which a no-op GROUP install never prints. Real
# yum/dnf CLI's own no-op shape for an already-installed group
# (live-captured from a rockylinux:9 container: `yum -y install
# @"Development tools"` run twice) is a full successful run whose
# Transaction Summary section lists NO `Install N Packages` /
# `Upgrade N Packages` count line at all, just the `====` rule and then
# `Complete!` - while an actual install always carries at least one such
# count line. These specs drive the real yum plugin binary against a
# fake `yum` on PATH replaying both captured output shapes verbatim.
#
# Issue #2069 (geerlingguy.ruby on Rocky 10 --check): the same empty
# summary is the ONLY no-op signal under --check, where the plugin's
# resolution probe runs the install with --assumeno and so gets the
# abort at the confirmation prompt ("Operation aborted.", rc 1, no
# `Complete!`) instead of a clean run - an already-installed group still
# carrying its own group record in the CLI's transaction. The ABORTED_*
# captures below are verbatim from that target.
NOOP_GROUP_OUTPUT = <<-YUM
  Last metadata expiration check: 0:01:10 ago on Sat Sep 19 13:26:53 2026.
  Dependencies resolved.
  ================================================================================
   Package           Architecture     Version             Repository         Size
  ================================================================================
  Installing Groups:
   Development Tools

  Transaction Summary
  ================================================================================

  Complete!
  YUM

ACTUAL_GROUP_OUTPUT = <<-YUM
  Last metadata expiration check: 0:01:12 ago on Sat Sep 19 13:26:53 2026.
  Dependencies resolved.
  ================================================================================
   Package           Architecture     Version             Repository         Size
  ================================================================================
  Installing Groups:
   Development Tools

  Transaction Summary
  ================================================================================
  Install  418 Packages
  Upgrade    3 Packages

  Complete!
  YUM

# `yum install ... --assumeno` on the same host with the group already
# installed: only the group record is left, so the summary is empty and
# the run aborts at the prompt.
ABORTED_NOOP_GROUP_OUTPUT = <<-YUM
  Last metadata expiration check: 0:01:56 ago on Mon Nov 30 04:41:15 2026.
  Dependencies resolved.
  ================================================================================
   Package           Architecture     Version             Repository         Size
  ================================================================================
  Installing Groups:
   Development Tools

  Transaction Summary
  ================================================================================



  Operation aborted.
  YUM

# The same probe for a group with packages left to install: the summary
# carries dnf's own count line, so the abort IS a pending change.
ABORTED_PENDING_GROUP_OUTPUT = <<-YUM
  Last metadata expiration check: 0:03:44 ago on Mon Nov 30 04:41:15 2026.
  Dependencies resolved.
  ================================================================================
   Package                      Arch     Version                Repository   Size
  ================================================================================
  Installing group/module packages:
   rpmdevtools                  noarch   9.6-9.el10             appstream    87 k
  Installing dependencies:
   python3-argcomplete          noarch   3.2.2-4.el10           appstream    88 k
   python3-charset-normalizer   noarch   3.4.2-1.el10           baseos      114 k
   python3-idna                 noarch   3.7-6.el10_2           baseos      113 k
   python3-requests             noarch   2.32.4-1.el10_0        baseos      160 k
   python3-urllib3              noarch   1.26.19-4.el10_2.2     baseos      259 k
  Installing Groups:
   RPM Development Tools

  Transaction Summary
  ================================================================================
  Install  6 Packages

  Total download size: 820 k
  Installed size: 2.8 M


  Operation aborted.
  YUM

private def with_fake_yum(output : String, exit_code : Int32 = 0, &)
  shim_dir = PluginSpecHelper.tmp_path("fake-yum")
  Dir.mkdir_p(shim_dir)
  File.write("#{shim_dir}/yum", "#!/bin/sh\ncat <<'KRIKRI_FAKE_YUM_EOF'\n#{output}\nKRIKRI_FAKE_YUM_EOF\nexit #{exit_code}\n")
  File.chmod("#{shim_dir}/yum", 0o755)
  PluginSpecHelper::ENV_MUTEX.synchronize do
    old_path = ENV["PATH"]?
    ENV["PATH"] = "#{shim_dir}:#{old_path}"
    begin
      yield
    ensure
      old_path ? (ENV["PATH"] = old_path) : (ENV.delete("PATH"))
    end
  end
ensure
  FileUtils.rm_r(shim_dir) if shim_dir
end

describe "yum: package-group install idempotency" do
  exclusive! # PATH is process-wide: a concurrent test's child would inherit the shim
  it "reports changed: false for an already-installed group (empty Transaction Summary)" do
    with_fake_yum(NOOP_GROUP_OUTPUT) do
      result = PluginSpecHelper.run("yum", {"name" => "@Development tools", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(false)
      # Ansible's no-op shape (dnf/yum exit_json(**response) with nothing
      # resolved): msg "Nothing to do", empty results - NOT a prose
      # summary naming the already-satisfied group.
      result["msg"].as_s.must_equal("Nothing to do")
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "still reports changed: true for a group with real Install/Upgrade counts" do
    with_fake_yum(ACTUAL_GROUP_OUTPUT) do
      result = PluginSpecHelper.run("yum", {"name" => "@Development tools", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(true)
      # A group has no NEVRA of its own, so real-shaped `results` names
      # the requested spec.
      result["msg"].as_s.must_equal("")
      result["results"].as_a.first.as_s.must_equal("Installed: @Development tools")
    end
  end

  it "reports changed: false for an already-installed group under --check (issue 2069)" do
    with_fake_yum(ABORTED_NOOP_GROUP_OUTPUT, 1) do
      result = PluginSpecHelper.run("yum", {"name" => "@Development tools", "state" => "present", "_ansible_check_mode" => "true"}, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["results"].as_a.must_equal([] of JSON::Any)
    end
  end

  it "still reports the would-install shape under --check when the group has pending packages" do
    with_fake_yum(ABORTED_PENDING_GROUP_OUTPUT, 1) do
      result = PluginSpecHelper.run("yum", {"name" => "@RPM Development Tools", "state" => "present", "_ansible_check_mode" => "true"}, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Check mode: No changes made, but would have if not in check mode")
      result["results"].as_a.map(&.as_s).must_equal(["Installed: @RPM Development Tools"])
    end
  end
end
