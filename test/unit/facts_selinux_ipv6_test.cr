require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Pins three fact-presence fixes, all against Ansible's own
# collector semantics:
#
# - ansible_selinux.status: Ansible's SelinuxFactCollector loads
#   libselinux.so.1 via ctypes (CDLL('libselinux.so.1')) - Ubuntu ships
#   libselinux1 as a base dependency even on hosts that never use
#   SELinux, so real correctly reports "disabled" there. krikri gated on
#   the `getenforce` binary instead (policycoreutils, NOT installed on
#   stock Ubuntu) and reported "Missing selinux Python library", so
#   linux-system-roles.selinux's own
#   `when: ansible_facts['selinux']['status'] == "disabled"` warn task
#   wrongly skipped (round 952352).
# - ansible_all_ipv6_addresses: Ansible's LinuxNetwork collector ALWAYS
#   emits this fact (an empty list when there is no IPv6 beyond ::1),
#   never simply absent. krikri never set it, so
#   linux-system-roles.kdump's set_vars.yml gate
#   `__kdump_required_facts | difference(ansible_facts.keys()|list) |
#   length > 0` never emptied and a redundant setup task re-ran
#   (round 952548).
# - ansible_default_ipv6: Ansible's collector ALWAYS emits this fact
#   ({} when there is no IPv6 default route), never simply absent.
#   krikri never set it, so linux-system-roles.vpn's set_vars.yml gate
#   `__vpn_required_facts | difference(ansible_facts.keys()|list) |
#   length > 0` never emptied and a redundant setup task re-ran
#   (issue #560).
# Independent re-derivation of the libselinux probe (different code
# path from the engine's own helper, which goes ldconfig-cache first)
# so a broken probe cannot make these specs pass tautologically.
private def libselinux_present_locally? : Bool
  return true if File.exists?("/usr/lib/x86_64-linux-gnu/libselinux.so.1")
  return true if File.exists?("/usr/lib/aarch64-linux-gnu/libselinux.so.1")
  return true if File.exists?("/usr/lib64/libselinux.so.1")
  return true unless Dir.glob("/usr/lib/*/libselinux.so.1").empty?
  return true unless Dir.glob("/lib/*/libselinux.so.1").empty?

  ldconfig = Process.find_executable("ldconfig")
  return false unless ldconfig
  output = IO::Memory.new
  Process.run(ldconfig, ["-p"], output: output, error: Process::Redirect::Close)
  output.to_s.includes?("libselinux.so.1")
end

describe "Krikri::FactsGatherer (facts_selinux_ipv6_test.cr)" do
  describe "ansible_selinux.status" do
    it "reports 'disabled' when the libselinux library exists but SELinux is not active in the kernel (the stock-Ubuntu shape, round 952352)" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      selinux = facts["ansible_selinux"].as_h

      if libselinux_present_locally?
        if Dir.exists?("/sys/fs/selinux")
          ["enabled"].must_include(selinux["status"].as_s)
        else
          selinux["status"].as_s.must_equal("disabled")
          selinux["mode"]?.must_be_nil
        end
      else
        selinux["status"].as_s.must_equal("Missing selinux Python library")
      end
    end

    it "reports 'Missing selinux Python library' only when the library is genuinely absent, and keeps selinux_python_present consistent with it" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      status = facts["ansible_selinux"].as_h["status"].as_s
      # A real bool: ansible's collector stores the selinux import test's
      # result, so a dump prints true/false (issue #2290).
      python_present = facts["ansible_selinux_python_present"].as_bool

      if status == "Missing selinux Python library"
        libselinux_present_locally?.must_equal(false)
        python_present.must_equal(false)
      else
        libselinux_present_locally?.must_equal(true)
        python_present.must_equal(true)
      end
    end
  end

  describe "ansible_all_ipv6_addresses" do
    it "is always set once network facts are gathered, even with no IPv6 beyond ::1 (round 952548)" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      # Same ip-binary gate Ansible's LinuxNetwork.populate applies
      # before gathering anything: without iproute2 there are no network
      # facts at all (see facts_mount_network_scoping_spec.cr for FS5).
      ip_present = ((ENV["PATH"]?.try(&.split(':')) || [] of String) +
                    ["/sbin", "/usr/sbin", "/bin", "/usr/bin"]).any? do |dir|
        !dir.empty? && File::Info.executable?(File.join(dir, "ip"))
      end

      skip("conditional skip") unless ip_present

      all_ipv6 = facts["ansible_all_ipv6_addresses"]?
      all_ipv6.wont_be_nil
      addresses = all_ipv6.as(JSON::Any).as_a.map(&.as_s)

      # Ansible's own exclusion (network/linux.py's
      # `if not address == '::1'`): lo's one address must not make a
      # no-IPv6 host look like it has one.
      addresses.wont_include("::1")

      listed = `ip -6 addr show 2>/dev/null | grep 'inet6 ' | awk '{print $2}' | cut -d/ -f1`.split
      expect = listed.reject("::1").uniq!.sort!
      addresses.uniq.sort!.must_equal(expect)
    end
  end

  describe "ansible_default_ipv6" do
    it "is always set once network facts are gathered, and is {} on a host with no IPv6 default route (issue #560)" do
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h

      # Same ip-binary gate Ansible's LinuxNetwork.populate applies
      # before gathering anything: without iproute2 there are no network
      # facts at all (see facts_mount_network_scoping_spec.cr for FS5).
      ip_present = ((ENV["PATH"]?.try(&.split(':')) || [] of String) +
                    ["/sbin", "/usr/sbin", "/bin", "/usr/bin"]).any? do |dir|
        !dir.empty? && File::Info.executable?(File.join(dir, "ip"))
      end

      skip("conditional skip") unless ip_present

      default_ipv6 = facts["ansible_default_ipv6"]?
      default_ipv6.wont_be_nil
      default_ipv6.as(JSON::Any).as_h?.wont_be_nil

      # {} is only provably correct where no IPv6 default route exists;
      # on a routed host this fix deliberately still emits {} (the route
      # itself is not gathered).
      if `ip -6 route show default 2>/dev/null`.strip.empty?
        default_ipv6.as(JSON::Any).as_h.must_be_empty
      end
    end
  end
end

# Issue #2975: on an enabled host real's SelinuxFactCollector stores
# libselinux security_policyvers()'s integer return (selinuxfs's
# policyvers file), not the "unknown" placeholder its exception branch
# uses; the round's Rocky host saw 33.
describe "ansible_selinux.policyvers (issue 2975)" do
  exclusive! # the selinuxfs/config seam env vars feed every facts gather in-process

  it "reports the integer policy version from selinuxfs's policyvers file" do
    skip("libselinux absent") unless libselinux_present_locally?
    scratch = PluginSpecHelper.tmp_path("facts-selinux-2975")
    fs = File.join(scratch, "selinuxfs")
    Dir.mkdir_p(fs)
    File.write(File.join(fs, "policyvers"), "33\n")
    File.write(File.join(fs, "config"), "SELINUX=enforcing\nSELINUXTYPE=targeted\n")
    fakebin = File.join(scratch, "fakebin")
    Dir.mkdir_p(fakebin)
    getenforce = File.join(fakebin, "getenforce")
    File.write(getenforce, "#!/bin/sh\necho Enforcing\n")
    File.chmod(getenforce, 0o755)

    old_fs = ENV["KRIKRI_SELINUX_FS_PATH"]?
    old_config = ENV["KRIKRI_SELINUX_CONFIG_PATH"]?
    old_path = ENV["PATH"]?
    ENV["KRIKRI_SELINUX_FS_PATH"] = fs
    ENV["KRIKRI_SELINUX_CONFIG_PATH"] = File.join(fs, "config")
    ENV["PATH"] = "#{fakebin}:#{old_path || "/usr/bin:/bin"}"
    begin
      facts = JSON.parse(Krikri::FactsGatherer.run(nil))["ansible_facts"].as_h
      selinux = facts["ansible_selinux"].as_h
      selinux["policyvers"].as_i64.must_equal(33_i64)
      selinux["status"].as_s.must_equal("enabled")
    ensure
      if old_fs
        ENV["KRIKRI_SELINUX_FS_PATH"] = old_fs
      else
        ENV.delete("KRIKRI_SELINUX_FS_PATH")
      end
      if old_config
        ENV["KRIKRI_SELINUX_CONFIG_PATH"] = old_config
      else
        ENV.delete("KRIKRI_SELINUX_CONFIG_PATH")
      end
      if old_path
        ENV["PATH"] = old_path
      else
        ENV.delete("PATH")
      end
    end
  end
end
