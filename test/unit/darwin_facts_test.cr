require "../minitest_helper"
require "../../src/krikri/plugin_helpers/darwin_facts"
require "../../src/krikri/plugin_helpers/stat_fields"

# The hand-written expectations below were computed by running ansible-core
# 2.21.6's own Python collectors on the exact same text (not by hand):
# DarwinNetwork(DarwinNetwork.populate) for the network cases and
# DarwinHardware(DarwinHardware.populate) for the hardware cases, with a fake
# `module` whose run_command/get_bin_path returned the fixture text. The
# primary fixture expectations are the values in the macOS CI run's
# facts.local.real.json (host name/serial/UUID replaced with invented ones in
# test/fixtures/darwin_facts/).
private DARWIN_FIXTURES = File.expand_path("../fixtures/darwin_facts", __DIR__)

private def darwin_fixture(name : String) : String
  File.read(File.join(DARWIN_FIXTURES, name))
end

private def canonical_json(value : JSON::Any) : String
  case raw = value.raw
  when Hash(String, JSON::Any)
    pairs = raw.to_a.sort_by { |pair| pair[0] }
    "{" + pairs.map { |pair| "#{canonical_json(JSON::Any.new(pair[0]))}:#{canonical_json(pair[1])}" }.join(",") + "}"
  when Array(JSON::Any)
    "[" + raw.map { |entry| canonical_json(entry) }.join(",") + "]"
  else
    value.to_json
  end
end

private def assert_facts_equal(actual : Hash(String, JSON::Any), expected_json : String, label : String)
  canonical_json(JSON::Any.new(actual)).must_equal(canonical_json(JSON.parse(expected_json)), label)
end

describe Krikri::PluginHelpers::DarwinFacts do
  describe "macOS parity fixture" do
    it "matches the deterministic values from facts.local.real.json" do
      sysctl_text = darwin_fixture("sysctl_hw_machdep_kern")
      sysctl = Krikri::PluginHelpers::DarwinFacts.parse_sysctl(sysctl_text)
      boottime = Krikri::PluginHelpers::DarwinFacts.parse_boottime_text(sysctl)
      boottime.must_equal(1798300113_i64)

      network = Krikri::PluginHelpers::DarwinFacts.network_facts(
        darwin_fixture("route_-n_get_default"),
        darwin_fixture("route_-n_get_-inet6_default"),
        darwin_fixture("ifconfig_-a"),
      )
      hardware = Krikri::PluginHelpers::DarwinFacts.hardware_facts(
        sysctl_text,
        darwin_fixture("vm_stat"),
        darwin_fixture("system_profiler_SPHardwareDataType"),
        boottime,
        1798302246.0,
      )
      virtual = Krikri::PluginHelpers::DarwinFacts.virtualization_facts
      nodename = darwin_fixture("hostname").chomp
      host = Krikri::PluginHelpers::DarwinFacts.hostname_facts(nodename, nodename)

      actual = {} of String => JSON::Any
      [network, hardware, virtual, host].each do |facts|
        facts.each { |key, value| actual[key] = value }
      end

      expected = JSON.parse(darwin_fixture("expected_facts.json")).as_h
      actual.keys.sort!.must_equal(expected.keys.sort!)
      expected.each do |key, value|
        # sources/vm_stat was captured at a different instant from
        # facts.local.real.json (memory counters drift), so its memfree_mb is
        # pinned in the next example from ansible's formula on the fixture.
        next if key == "memfree_mb"
        canonical_json(actual[key]).must_equal(canonical_json(value), "fact #{key}")
      end
    end

    it "derives memfree_mb from the vm_stat fixture like ansible's DarwinHardware" do
      hardware = Krikri::PluginHelpers::DarwinFacts.hardware_facts(
        darwin_fixture("sysctl_hw_machdep_kern"),
        darwin_fixture("vm_stat"),
        nil,
        1798300113_i64,
        1798302246.0,
      )
      hardware["memfree_mb"].as_i64.must_equal(6712)
      hardware["memtotal_mb"].as_i64.must_equal(14336)
    end
  end

  describe "Apple Silicon" do
    it "falls back to system_profiler for processor and hw.physicalcpu for cores" do
      sysctl = <<-SYSCTL
        hw.model: Mac14,2
        kern.osversion: 24H241
        kern.osrevision: 199506
        hw.memsize: 17179869184
        hw.pagesize: 16384
        hw.physicalcpu: 8
        hw.logicalcpu: 8
        hw.ncpu: 8
        SYSCTL
      vm_stat = <<-VM
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages free: 1000.
        Pages active: 4000.
        Pages inactive: 2000.
        Pages wired down: 1000.
        VM
      profile = <<-PROFILE
        Hardware:

            Hardware Overview:

              Model Name: MacBook Air
              Model Identifier: Mac14,2
              Processor Name: Apple M2
              Processor Speed: 3.49 GHz
              Total Number of Cores: 8
              Memory: 16 GB
        PROFILE
      actual = Krikri::PluginHelpers::DarwinFacts.hardware_facts(
        sysctl, vm_stat, profile, 1798300113_i64, 1798302246.0
      )
      assert_facts_equal(actual, <<-JSON, "apple silicon")
        {
          "memfree_mb": 16275,
          "memtotal_mb": 16384,
          "model": "Mac14,2",
          "osrevision": "199506",
          "osversion": "24H241",
          "processor": "Apple M2 @ 3.49 GHz",
          "processor_cores": "8",
          "processor_vcpus": "8",
          "product_name": "Mac14,2",
          "uptime_seconds": 2133
        }
        JSON
    end

    it "uses hw.ncpu when hw.logicalcpu is absent and keeps processor_vcpus a string" do
      sysctl = <<-SYSCTL
        hw.model: Mac14,2
        kern.osversion: 24H241
        kern.osrevision: 199506
        hw.memsize: 17179869184
        hw.pagesize: 16384
        hw.physicalcpu: 8
        hw.ncpu: 6
        SYSCTL
      profile = <<-PROFILE
        Processor Name: Apple M2
        Processor Speed: 3.49 GHz
        PROFILE
      actual = Krikri::PluginHelpers::DarwinFacts.hardware_facts(sysctl, nil, profile, nil, 0.0)
      actual["processor_vcpus"].as_s.must_equal("6")
      assert_facts_equal(actual, <<-JSON, "apple silicon ncpu fallback")
        {
          "memfree_mb": 0,
          "memtotal_mb": 16384,
          "model": "Mac14,2",
          "osrevision": "199506",
          "osversion": "24H241",
          "processor": "Apple M2 @ 3.49 GHz",
          "processor_cores": "8",
          "processor_vcpus": "6",
          "product_name": "Mac14,2"
        }
        JSON
    end

    it "returns no hardware facts when required sysctl or system_profiler values are missing" do
      sysctl = <<-SYSCTL
        hw.model: Mac14,2
        kern.osversion: 24H241
        kern.osrevision: 199506
        hw.memsize: 17179869184
        hw.physicalcpu: 8
        hw.ncpu: 8
        SYSCTL
      Krikri::PluginHelpers::DarwinFacts.hardware_facts(sysctl, nil, nil, nil, 0.0).must_be_empty
      Krikri::PluginHelpers::DarwinFacts.hardware_facts("", nil, nil, nil, 0.0).must_be_empty
    end
  end

  describe "hardware with missing vm_stat" do
    it "keeps memfree_mb 0 and the rest of the facts" do
      sysctl_text = darwin_fixture("sysctl_hw_machdep_kern")
      actual = Krikri::PluginHelpers::DarwinFacts.hardware_facts(
        sysctl_text, nil, nil, 1798300113_i64, 1798302246.0
      )
      assert_facts_equal(actual, <<-JSON, "missing vm_stat")
        {
          "memfree_mb": 0,
          "memtotal_mb": 14336,
          "model": "Macmini6,2",
          "osrevision": "199506",
          "osversion": "24H241",
          "processor": "Intel(R) Core(TM) i7-8700B CPU @ 3.20GHz",
          "processor_cores": "4",
          "processor_vcpus": "4",
          "product_name": "Macmini6,2",
          "uptime_seconds": 2133
        }
        JSON
    end
  end

  describe "odd ifconfig inputs" do
    it "parses an interface without any address and no default route" do
      ifconfig = "gif0: flags=8010<POINTOPOINT,MULTICAST> mtu 1280\n"
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", "", ifconfig)
      assert_facts_equal(actual, <<-JSON, "interface without address")
        {
          "all_ipv4_addresses": [],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {},
          "gif0": {
            "device": "gif0",
            "flags": ["POINTOPOINT", "MULTICAST"],
            "ipv4": [],
            "ipv6": [],
            "macaddress": "unknown",
            "mtu": "1280",
            "type": "unknown"
          },
          "interfaces": ["gif0"]
        }
        JSON
    end

    it "keeps several IPv4 addresses and converts a 0x hex netmask" do
      ifconfig = <<-IFCONFIG
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \tether aa:bb:cc:dd:ee:ff
        \tinet 10.0.0.5 netmask 0xffffff00 broadcast 10.0.0.255
        \tinet 10.0.1.5 netmask 255.255.255.0
        IFCONFIG
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", "", ifconfig)
      assert_facts_equal(actual, <<-JSON, "several ipv4 addresses")
        {
          "all_ipv4_addresses": ["10.0.0.5", "10.0.1.5"],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {},
          "en0": {
            "device": "en0",
            "flags": ["UP", "BROADCAST", "SMART", "RUNNING", "SIMPLEX", "MULTICAST"],
            "ipv4": [
              {
                "address": "10.0.0.5",
                "broadcast": "10.0.0.255",
                "netmask": "255.255.255.0",
                "network": "10.0.0.0"
              },
              {
                "address": "10.0.1.5",
                "broadcast": "10.0.1.255",
                "netmask": "255.255.255.0",
                "network": "10.0.1.0"
              }
            ],
            "ipv6": [],
            "macaddress": "aa:bb:cc:dd:ee:ff",
            "mtu": "1500",
            "type": "ether"
          },
          "interfaces": ["en0"]
        }
        JSON
    end

    it "converts a bare eight-hex-digit netmask and computes broadcast" do
      ifconfig = <<-IFCONFIG
        en1: flags=8863<UP,BROADCAST,RUNNING,MULTICAST> mtu 1500
        \tinet 172.16.4.9 netmask ffff0000
        IFCONFIG
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", "", ifconfig)
      assert_facts_equal(actual, <<-JSON, "bare hex netmask")
        {
          "all_ipv4_addresses": ["172.16.4.9"],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {},
          "en1": {
            "device": "en1",
            "flags": ["UP", "BROADCAST", "RUNNING", "MULTICAST"],
            "ipv4": [
              {
                "address": "172.16.4.9",
                "broadcast": "172.16.255.255",
                "netmask": "255.255.0.0",
                "network": "172.16.0.0"
              }
            ],
            "ipv6": [],
            "macaddress": "unknown",
            "mtu": "1500",
            "type": "unknown"
          },
          "interfaces": ["en1"]
        }
        JSON
    end

    it "leaves default_ipv4 and default_ipv6 empty when route has no default" do
      ifconfig = <<-IFCONFIG
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \tether aa:bb:cc:dd:ee:ff
        \tinet 192.168.1.20 netmask 0xffffff00 broadcast 192.168.1.255
        IFCONFIG
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", "", ifconfig)
      assert_facts_equal(actual, <<-JSON, "no default route")
        {
          "all_ipv4_addresses": ["192.168.1.20"],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {},
          "en0": {
            "device": "en0",
            "flags": ["UP", "BROADCAST", "SMART", "RUNNING", "SIMPLEX", "MULTICAST"],
            "ipv4": [
              {
                "address": "192.168.1.20",
                "broadcast": "192.168.1.255",
                "netmask": "255.255.255.0",
                "network": "192.168.1.0"
              }
            ],
            "ipv6": [],
            "macaddress": "aa:bb:cc:dd:ee:ff",
            "mtu": "1500",
            "type": "ether"
          },
          "interfaces": ["en0"]
        }
        JSON
    end

    it "returns empty network facts for empty command output" do
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", "", "")
      assert_facts_equal(actual, <<-JSON, "empty network output")
        {
          "all_ipv4_addresses": [],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {},
          "interfaces": []
        }
        JSON
    end

    it "merges an IPv6 default route into the interface" do
      route_v6 = <<-ROUTE
           route to: default
        destination: default
               mask: default
            gateway: fe80::1
          interface: lo0
        ROUTE
      ifconfig = <<-IFCONFIG
        lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
        \tinet 127.0.0.1 netmask 0xff000000
        \tinet6 ::1 prefixlen 128
        \tinet6 fe80::1%lo0 prefixlen 64 scopeid 0x1
        IFCONFIG
      actual = Krikri::PluginHelpers::DarwinFacts.network_facts("", route_v6, ifconfig)
      assert_facts_equal(actual, <<-JSON, "default ipv6")
        {
          "all_ipv4_addresses": [],
          "all_ipv6_addresses": [],
          "default_ipv4": {},
          "default_ipv6": {
            "address": "::1",
            "device": "lo0",
            "flags": ["UP", "LOOPBACK", "RUNNING", "MULTICAST"],
            "gateway": "fe80::1",
            "interface": "lo0",
            "macaddress": "unknown",
            "mtu": "16384",
            "prefix": "128",
            "type": "loopback"
          },
          "interfaces": ["lo0"],
          "lo0": {
            "device": "lo0",
            "flags": ["UP", "LOOPBACK", "RUNNING", "MULTICAST"],
            "ipv4": [
              {
                "address": "127.0.0.1",
                "broadcast": "127.255.255.255",
                "netmask": "255.0.0.0",
                "network": "127.0.0.0"
              }
            ],
            "ipv6": [
              {"address": "::1", "prefix": "128"},
              {"address": "fe80::1%lo0", "prefix": "64", "scope": "0x1"}
            ],
            "macaddress": "unknown",
            "mtu": "16384",
            "type": "loopback"
          }
        }
        JSON
    end
  end

  describe "Darwin stat fields" do
    it "appends flags and generation after device_type like ansible stat.py" do
      hash = Krikri::PluginHelpers::StatFields.build(
        "/tmp/f.txt", mode: LibC::S_IFREG | 0o644,
        size: 8_i64, uid: 501_i64, gid: 20_i64,
        pw_name: "runner", gr_name: "staff",
        atime: 1.0_f64, mtime: 1.0_f64, ctime: 1.0_f64,
        inode: 1_i64, dev: 1_i64, nlink: 2_i64,
        block_size: 4096_i64, blocks: 8_i64, device_type: 0_i64,
        flags: 0_i64, generation: 0_i64,
      )
      hash["flags"].as_i64.must_equal(0)
      hash["generation"].as_i64.must_equal(0)
      index = hash.keys.index!("device_type")
      hash.keys[index + 1].must_equal("flags")
      hash.keys[index + 2].must_equal("generation")
      hash.keys[index + 3].must_equal("pw_name")
    end

    it "omits flags and generation when they are not supplied" do
      hash = Krikri::PluginHelpers::StatFields.build(
        "/tmp/f.txt", mode: LibC::S_IFREG | 0o644,
        size: 8_i64, uid: 501_i64, gid: 20_i64,
        pw_name: "runner", gr_name: "staff",
        atime: 1.0_f64, mtime: 1.0_f64, ctime: 1.0_f64,
        inode: 1_i64, dev: 1_i64, nlink: 2_i64,
        block_size: 4096_i64, blocks: 8_i64, device_type: 0_i64,
      )
      hash.has_key?("flags").must_equal(false)
      hash.has_key?("generation").must_equal(false)
    end
  end
end
