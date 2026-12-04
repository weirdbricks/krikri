require "../minitest_helper"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Round 5300009 (ktechmidas.openvpn recurrence of round 5210000's pending
# bug): the warm run of a role whose cold run had enabled ufw and added
# MASQUERADE/forwarding state died with a bare "Index out of bounds"
# during facts gathering - pinpointed to the network section only by the
# new "(while gathering network)" annotation. The laptop's normal
# network state never reproduced it, so the trigger was one `ip addr`
# line shape the changed host produced; the unguarded spot the audit
# found was the octet indexing behind the per-"inet"-line address
# parsing, now `ipv4_quad_octets?` + `parse_ipv4_addr_output`. These
# pins feed suspicious line shapes through the parser directly: every
# shape must come back as a parsed entry or a SKIP, never a crash.
describe "Krikri::FactsGatherer (facts_network_addr_parse_test.cr)" do
  describe "#parse_ipv4_addr_output" do
    it "parses a normal inet line into address/netmask/network" do
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "2: eth0    inet 10.0.0.1/24 scope global eth0\n"
      )

      entries.size.must_equal(1)
      entries[0]["address"].as_s.must_equal("10.0.0.1")
      entries[0]["netmask"].as_s.must_equal("255.255.255.0")
      entries[0]["network"].as_s.must_equal("10.0.0.0")
      # real's parse_ip_output always emits broadcast (the empty string when
      # the line has no `brd`) and prefix (issue #2290).
      entries[0]["broadcast"].as_s.must_equal("")
      entries[0]["prefix"].as_s.must_equal("24")
    end

    it "keeps the broadcast of a brd line, including the ufw-era dynamic/secondary shapes" do
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "3: eth0    inet 10.8.0.2/24 brd 10.8.0.255 scope global dynamic eth0\n" \
        "2: eth0    inet 192.168.1.5/16 brd 192.168.255.255 scope global secondary eth0\n"
      )

      entries.size.must_equal(2)
      entries[0]["address"].as_s.must_equal("10.8.0.2")
      entries[0]["broadcast"].as_s.must_equal("10.8.0.255")
      entries[1]["netmask"].as_s.must_equal("255.255.0.0")
      entries[1]["network"].as_s.must_equal("192.168.0.0")
    end

    it "skips an inet line whose address has no /prefix, without crashing" do
      # The visible crash was lost inside the annotation wrapper, so the
      # exact on-host shape is unknown; a peer-addressed (point-to-point)
      # line like openvpn's presents the local address WITHOUT the / -
      # per Ansible this is no parsed entry at all.
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "2: tun0    inet 10.8.0.2 peer 10.8.0.1\n"
      )

      entries.must_be_empty
    end

    it "skips an inet line whose address is the suspected no-inet / fewer-octet shape instead of indexing out of bounds" do
      # The literal regression: the previous parse split the address on
      # dots and indexed octets unguarded, so ANY "inet" whose address
      # is not exactly four octets raised "Index out of bounds" (or an
      # ArgumentError from a numeric conversion); only the first three
      # shapes could even reach that indexing, all four are pinned now.
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "2: tun0    inet 10.0.0/24\n" \
        "3: tun0    inet 10/8\n" \
        "4: tun0    inet 10.8.0.1.2/24\n" \
        "5: tun0    inet 10.eight.0.1/24\n" \
        "6: tun0    inet 10.300.0.1/24\n"
      )

      entries.must_be_empty
    end

    it "skips inet lines with no address field at all" do
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "2: lo    inet\n"
      )

      entries.must_be_empty
    end

    it "skips `ip`'s continuation and non-inet lines (empty-proc-net-dev-shaped input)" do
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "       valid_lft forever preferred_lft forever\n" \
        "2: eth0    inet6 fe80::5054:ff:fe39:9d31/64 scope link\n" \
        "\n"
      )

      entries.must_be_empty
    end

    it "returns no entries for empty output (an interface with no IPv4 address)" do
      Krikri::FactsGatherer.parse_ipv4_addr_output("").must_be_empty
    end

    it "still skips a truncated brd line rather than crashing on a missing broadcast field" do
      entries = Krikri::FactsGatherer.parse_ipv4_addr_output(
        "2: eth0    inet 10.0.0.1/24 brd\n"
      )

      entries.size.must_equal(1)
      entries[0]["broadcast"].as_s.must_equal("")
    end
  end

  describe "#parse_ipv6_addr_output" do
    it "parses an inet6 line with scope into address/prefix/scope" do
      entries = Krikri::FactsGatherer.parse_ipv6_addr_output(
        "2: eth0    inet6 fe80::5054:ff:fe39:9d31/64 scope link\n"
      )

      entries.size.must_equal(1)
      entries[0]["address"].as_s.must_equal("fe80::5054:ff:fe39:9d31")
      entries[0]["prefix"].as_s.must_equal("64")
      entries[0]["scope"].as_s.must_equal("link")
    end

    it "keeps an inet6 line that has no scope field, without crashing" do
      entries = Krikri::FactsGatherer.parse_ipv6_addr_output(
        "2: wg0    inet6 fd00::5/64\n"
      )

      entries.size.must_equal(1)
      entries[0]["scope"]?.must_be_nil
    end

    it "skips non-inet6 and bare-continuation lines" do
      entries = Krikri::FactsGatherer.parse_ipv6_addr_output(
        "       valid_lft forever preferred_lft forever\n" \
        "2: eth0    inet 10.0.0.1/24 scope global eth0\n" \
        "\n"
      )

      entries.must_be_empty
    end

    it "skips a prefix-less inet6 line instead of crashing on the one-element split" do
      entries = Krikri::FactsGatherer.parse_ipv6_addr_output(
        "2: wg0    inet6 fe80::5\n"
      )

      entries.must_be_empty
    end

    it "returns no entries for empty output" do
      Krikri::FactsGatherer.parse_ipv6_addr_output("").must_be_empty
    end
  end

  # Issue #2142: GROG.fqdn gates its /etc/hosts IPv6 line on
  # `ansible_default_ipv6.address is defined`, and on the round's
  # IPv6-routed ubuntu host real ansible wrote the line while krikri
  # skipped the task - ansible_default_ipv6 was hardcoded to `{}` for every
  # host. Ansible's LinuxNetwork only fills it when its `ip -6 route get
  # 2404:6800:400a:800::1012` probe prints a route, then adds prefix/scope
  # from the address's own inet6 line and macaddress/mtu/type from that
  # device's sysfs files.
  describe "#parse_default_ipv6" do
    private def routed_ipv6_probe : String
      "2404:6800:400a:800::1012 from :: via fe80::1 dev eth0 proto ra src 2001:db8::5 metric 100 pref medium"
    end

    private def eth0_ipv6_lines : Hash(String, Array(String))
      {"eth0" => ["2: eth0    inet6 2001:db8::5/64 scope global dynamic eth0"]}
    end

    # Every test below proves the fact IS built, so a nil is the failure the
    # assertion reports rather than a whole test dying on a Nil assertion.
    private def filled(fact : Hash(String, Int64 | String)?) : Hash(String, Int64 | String)
      fact || raise "ansible_default_ipv6 was not built"
    end

    private def ipv6_sysfs(name : String, address : String, mtu : String, type : String) : String
      root = PluginSpecHelper.tmp_path("facts-default-ipv6", name)
      dir = File.join(root, "eth0")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "address"), "#{address}\n")
      File.write(File.join(dir, "mtu"), "#{mtu}\n")
      File.write(File.join(dir, "type"), "#{type}\n")
      root
    end

    it "fills every field LinuxNetwork fills, in its insertion order" do
      sysfs = ipv6_sysfs("routed", "c0:bf:be:ca:61:fa", "1500", "1")

      fact = Krikri::FactsGatherer.parse_default_ipv6(routed_ipv6_probe, eth0_ipv6_lines, sysfs)

      # Insertion order is observable: a debug task prints the dict as is.
      filled(fact).keys.must_equal(
        %w[gateway interface address prefix scope macaddress mtu type])
      filled(fact).must_equal({
        "gateway"    => "fe80::1",
        "interface"  => "eth0",
        "address"    => "2001:db8::5",
        "prefix"     => "64",
        "scope"      => "global",
        "macaddress" => "c0:bf:be:ca:61:fa",
        "mtu"        => 1500_i64,
        "type"       => "ether",
      } of String => Int64 | String)
    end

    it "is nil (the empty-dict host) when the probe printed no route" do
      Krikri::FactsGatherer.parse_default_ipv6("", {} of String => Array(String)).must_be_nil
    end

    it "is nil when the output is not the probed destination's own route" do
      # `RTNETLINK answers: Network is unreachable` lands on stderr, but a
      # route for some other destination must not become the fact either.
      Krikri::FactsGatherer.parse_default_ipv6(
        "2404:6800:400a:800::1013 from :: via fe80::1 dev eth0 src 2001:db8::5",
        {} of String => Array(String)
      ).must_be_nil
    end

    it "omits gateway when the route's via repeats the probe destination" do
      sysfs = ipv6_sysfs("direct", "c0:bf:be:ca:61:fa", "1500", "1")

      fact = Krikri::FactsGatherer.parse_default_ipv6(
        "2404:6800:400a:800::1012 from :: via 2404:6800:400a:800::1012 dev eth0 src 2001:db8::5",
        eth0_ipv6_lines, sysfs
      )

      filled(fact).has_key?("gateway").must_equal(false)
      filled(fact)["address"].must_equal("2001:db8::5")
    end

    it "keeps the route's own fields when no inet6 line carries the source address" do
      # A route whose src the address listing does not show (an address
      # already removed, or a namespace difference) still reaches the role
      # as a defined address - Ansible sets default_ipv6 before its addr pass.
      fact = Krikri::FactsGatherer.parse_default_ipv6(routed_ipv6_probe, {} of String => Array(String))

      filled(fact).must_equal({
        "gateway"   => "fe80::1",
        "interface" => "eth0",
        "address"   => "2001:db8::5",
      } of String => Int64 | String)
    end

    it "reports an unmapped sysfs type as unknown, like INTERFACE_TYPE" do
      sysfs = ipv6_sysfs("unknown-type", "c0:bf:be:ca:61:fa", "1500", "803")

      fact = Krikri::FactsGatherer.parse_default_ipv6(routed_ipv6_probe, eth0_ipv6_lines, sysfs)

      filled(fact)["type"].must_equal("unknown")
    end
  end
end
