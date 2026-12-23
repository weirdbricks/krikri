require "../minitest_helper"
require "../../src/krikri/plugin_helpers/pkg_mgr_fact"
require "../../src/krikri/plugin_helpers/rpm_package"

# Issue #3234 (vi7.docker on Ubuntu): ansible's ansible_pkg_mgr collector
# keeps a Debian-family host on apt even after a package task installs
# /usr/bin/dnf (the role's first package task installs dnf-plugins-core).
# Krikri's separate first-match binary probes flipped the fact and the
# package: action to dnf, so the next package task failed with libdnf's
# Depsolve error instead of apt's "No package matching ... is available".
describe Krikri::PluginHelpers::PkgMgrFact do
  describe ".parse_probe" do
    it "keeps apt on a Debian-family host that also has dnf installed" do
      output = "id:ubuntu\nlike:debian\ndnf_bin:/usr/bin/dnf\npath:/usr/bin/dnf\npath:/usr/bin/apt-get\n"
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(output).must_equal("apt")
    end

    it "upgrades Debian's apt to apt_rpm when rpm owns /usr/bin/apt-get" do
      output = "id:debian\npath:/usr/bin/apt-get\napt_rpm\n"
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(output).must_equal("apt_rpm")
    end

    it "keeps the PKG_MGRS last-match order on non-family hosts" do
      output = "id:arch\npath:/usr/bin/apt-get\npath:/usr/local/bin/brew\n"
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(output).must_equal("homebrew")
    end

    it "applies the RedHat _check_rh_versions override over the path scan" do
      base = "id:rocky\nlike:rhel\npath:/usr/bin/yum\npath:/usr/bin/dnf-3\n"
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(base).must_equal("unknown")
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(base + "dnf_bin:/usr/bin/dnf\n").must_equal("dnf")
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(base + "dnf_bin:/usr/bin/dnf5\n").must_equal("dnf5")
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(base + "ostree\n").must_equal("atomic_container")
    end

    it "maps Altlinux apt to apt_rpm and ignores its /usr/bin/pkg" do
      output = "id:altlinux\npath:/usr/bin/apt-get\npath:/usr/bin/pkg\n"
      Krikri::PluginHelpers::PkgMgrFact.parse_probe(output).must_equal("apt_rpm")
    end

    it "accepts the legacy fact: probe stubs" do
      Krikri::PluginHelpers::PkgMgrFact.parse_probe("fact:dnf5").must_equal("dnf5")
    end
  end
end

private class PkgMgrProbeHarness
  include Krikri::PluginHelpers::RpmPackage

  def initialize(@stdout : String)
    @params = {"use_backend" => "auto"} of String => String
    @vars = {} of String => JSON::Any
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    {exit_code: 0, stdout: @stdout, stderr: ""}
  end

  def pkg_manager_binary : String
    "dnf"
  end

  def fact : String
    pkg_mgr_fact
  end
end

describe "dnf: on-demand pkg_mgr fetch on a Debian host with dnf installed (issue 3234)" do
  it "returns apt from the shared collector instead of dnf" do
    output = "id:ubuntu\nlike:debian\ndnf_bin:/usr/bin/dnf\npath:/usr/bin/dnf\npath:/usr/bin/apt-get\n"
    PkgMgrProbeHarness.new(output).fact.must_equal("apt")
  end

  it "still returns dnf5 for the legacy fact: stub" do
    PkgMgrProbeHarness.new("fact:dnf5").fact.must_equal("dnf5")
  end
end
