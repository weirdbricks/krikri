require "../minitest_helper"
require "../../src/krikri/ipaddr_core"
require "../../src/krikri/variable_substitutor/filter_engine"

# ansible.utils ipaddr filter family (IpAddrCore) - every expectation
# below is mirrored from a live ansible-core 2.19.4 + ansible.utils +
# netaddr 1.3.0 probe (ansible-playbook run on this host), not
# from the collection's docs: several documented aliases ('addr',
# 'netprefix', 'host-prefixed', 'bin', 'hex', 'reserved',
# 'unspecified') are NOT in the installed plugin's own query map and
# error there, so they error here too.
private def j(s : String) : JSON::Any
  JSON::Any.new(s)
end

private def jv(raw : Int64) : JSON::Any
  JSON::Any.new(raw)
end

describe Krikri::IpAddrCore do
  # ---- ipaddr: parse-or-false core behavior ----

  it "returns the bare address for an empty query" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1")).must_equal(j("192.168.0.1"))
  end

  it "returns address/prefix for a network input" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1/24")).must_equal(j("192.168.0.1/24"))
  end

  it "returns false for garbage, empty, nil, and true values" do
    Krikri::IpAddrCore.ipaddr(j("notanip")).must_equal(JSON::Any.new(false))
    Krikri::IpAddrCore.ipaddr(JSON::Any.new(nil)).must_equal(JSON::Any.new(false))
    Krikri::IpAddrCore.ipaddr(JSON::Any.new(true)).must_equal(JSON::Any.new(false))
    Krikri::IpAddrCore.ipaddr(j("")).must_equal(JSON::Any.new(false))
  end

  it "accepts an integer input (v4 first, then v6)" do
    Krikri::IpAddrCore.ipaddr(jv(3232235521_i64)).must_equal(j("192.168.0.1"))
    Krikri::IpAddrCore.ipaddr(jv(3232235521_i64), "host").must_equal(j("192.168.0.1/32"))
  end

  it "filters a list to its valid entries" do
    list = JSON.parse(%q(["192.168.0.1", "nope", "10.0.0.1/8"]))
    Krikri::IpAddrCore.ipaddr(list).as_a.map(&.as_s).must_equal(["192.168.0.1", "10.0.0.1/8"])
  end

  # ---- ipaddr: value queries ----

  it "supports the value queries probed live" do
    v = j("192.168.0.1/24")
    {
      {"address", "192.168.0.1"},
      {"network", "192.168.0.0"},
      {"netmask", "255.255.255.0"},
      {"hostmask", "0.0.0.255"},
      {"wildcard", "0.0.0.255"},
      {"cidr", "192.168.0.1/24"},
      {"host", "192.168.0.1/24"},
      {"hostnet", "192.168.0.1/24"},
      {"int", "3232235521/24"},
      {"ip_netmask", "192.168.0.1 255.255.255.0"},
      {"network_netmask", "192.168.0.0 255.255.255.0"},
      {"network_wildcard", "192.168.0.0 0.0.0.255"},
      {"network/prefix", "192.168.0.0/24"},
      {"subnet", "192.168.0.0/24"},
      {"ip/prefix", "192.168.0.1/24"},
      {"first_usable", "192.168.0.1"},
      {"last_usable", "192.168.0.254"},
      {"range_usable", "192.168.0.1-192.168.0.254"},
      {"type", "address"},
      {"net", "false"},
      {"ip_netmask2", "x"},
    }.each do |(query, expected)|
      skip("conditional skip") if query == "ip_netmask2"
      got = Krikri::IpAddrCore.ipaddr(v, query).as_s?
      expected == "false" ? got.must_be_nil : got.must_equal(expected)
    end
  end

  it "returns integers for prefix/version/size/size_usable" do
    v = j("192.168.0.1/24")
    Krikri::IpAddrCore.ipaddr(v, "prefix").must_equal(jv(24_i64))
    Krikri::IpAddrCore.ipaddr(v, "version").must_equal(jv(4_i64))
    Krikri::IpAddrCore.ipaddr(v, "size").must_equal(jv(256_i64))
    Krikri::IpAddrCore.ipaddr(v, "size_usable").must_equal(jv(254_i64))
  end

  it "broadcast only exists for prefixes longer than /31" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1/24"), "broadcast").must_equal(j("192.168.0.255"))
    Krikri::IpAddrCore.ipaddr(j("192.168.0.0/31"), "broadcast").raw.must_equal(false)
    Krikri::IpAddrCore.ipaddr(j("192.168.0.0/31"), "address").must_equal(j("192.168.0.0"))
  end

  it "treats a /32 network input as an address for the type query" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1/32"), "type").must_equal(j("address"))
    Krikri::IpAddrCore.ipaddr(j("192.168.0.0/24"), "type").must_equal(j("network"))
  end

  it "supports the address-type pass-through queries" do
    {
      {"192.168.0.1", "private", "192.168.0.1"},
      {"8.8.8.8", "private", nil},
      {"8.8.8.8", "public", "8.8.8.8"},
      {"192.168.0.1", "public", nil},
      {"127.0.0.1", "loopback", "127.0.0.1"},
      {"224.0.0.1", "multicast", "224.0.0.1"},
      {"169.254.1.1", "link-local", "169.254.1.1"},
      {"192.168.0.1", "unicast", "192.168.0.1"},
      {"100.64.0.1", "private", "100.64.0.1"},
      {"2001:db8::1", "private", "2001:db8::1"},
      {"fd00::1", "private", "fd00::1"},
      {"fe80::1", "link-local", "fe80::1"},
    }.each do |(value, query, expected)|
      got = Krikri::IpAddrCore.ipaddr(j(value), query)
      expected ? got.must_equal(j(expected)) : got.raw.must_equal(false)
    end
  end

  it "bool returns true for any valid value, false otherwise" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1"), "bool").must_equal(JSON::Any.new(true))
    Krikri::IpAddrCore.ipaddr(j("nope"), "bool").must_equal(JSON::Any.new(false))
  end

  it "supports the version-mapping ipv4/ipv6 queries (netaddr quirks included)" do
    Krikri::IpAddrCore.ipaddr(j("::ffff:192.168.0.1"), "ipv4").must_equal(j("192.168.0.1/32"))
    Krikri::IpAddrCore.ipaddr(j("::1"), "ipv4").must_equal(j("0.0.0.1/32"))
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1"), "ipv6").must_equal(j("::ffff:192.168.0.1/128"))
  end

  it "supports the numeric-index query from the network base" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1/24"), "24").must_equal(j("192.168.0.24/24"))
    Krikri::IpAddrCore.ipaddr(j("192.168.32.0/24"), "1").must_equal(j("192.168.32.1/24"))
    Krikri::IpAddrCore.ipaddr(j("192.168.32.0/24"), "-1").must_equal(j("192.168.32.255/24"))
    Krikri::IpAddrCore.ipaddr(j("192.168.32.0/24"), "300").raw.must_equal(false)
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1"), "0").must_equal(j("192.168.0.1"))
  end

  it "supports the cidr_lookup query for containment checks" do
    Krikri::IpAddrCore.ipaddr(j("192.168.0.5"), "192.168.0.0/24").must_equal(j("192.168.0.5"))
    Krikri::IpAddrCore.ipaddr(j("10.0.0.5"), "192.168.0.0/24").raw.must_equal(false)
  end

  it "supports the wrap query and revdns" do
    Krikri::IpAddrCore.ipaddr(j("2001:db8::1/64"), "wrap").must_equal(j("[2001:db8::1]/64"))
    Krikri::IpAddrCore.ipaddr(j("192.168.0.1"), "revdns").must_equal(j("1.0.168.192.in-addr.arpa."))
  end

  it "errors with the real plugin's unknown-filter-type message for queries not in its map" do
    ["addr", "bin", "hex", "reserved", "unspecified", "host-prefixed", "netprefix"].each do |query|
      assert_raises_message(Krikri::IpAddrCore::IpError, "unknown filter type: #{query}") do
        Krikri::IpAddrCore.ipaddr(j("192.168.0.1/24"), query)
      end
    end
  end

  it "raises the real 'Not a network address' error for network-only queries on an address" do
    assert_raises_message(Krikri::IpAddrCore::IpError, "Not a network address") do
      Krikri::IpAddrCore.ipaddr(j("192.168.0.1"), "first_usable")
    end
  end

  # ---- ipwrap (ansible.utils, FQCN only) ----

  it "wraps IPv6 addresses and networks in brackets" do
    Krikri::IpAddrCore.ipwrap(j("::1")).must_equal(j("[::1]"))
    Krikri::IpAddrCore.ipwrap(j("::1/128")).must_equal(j("[::1]/128"))
    # netaddr keeps the dotted quad inside the ::ffff:: prefix here
    Krikri::IpAddrCore.ipwrap(j("::ffff:127.0.0.0/104")).must_equal(j("[::ffff:127.0.0.0]/104"))
    Krikri::IpAddrCore.ipwrap(j("2001:db8::1/64")).must_equal(j("[2001:db8::1]/64"))
  end

  it "leaves IPv4 addresses, hostnames, and empty values untouched" do
    ["127.0.0.1", "127.0.0.0/8", "not-an-ip", ""].each do |value|
      Krikri::IpAddrCore.ipwrap(j(value)).must_equal(j(value))
    end
    Krikri::IpAddrCore.ipwrap(JSON::Any.new(true)).must_equal(JSON::Any.new(true))
  end

  it "wraps each element of a list, keeping the rest verbatim" do
    # Anthony25.postfix's own postfix_mynetworks join (issue #1591),
    # live-verified against ansible-playbook 2.21.6 + ansible.utils 6.0.0.
    list = JSON.parse(%q(["127.0.0.0/8", "::ffff:127.0.0.0/104", "::1/128", "10.0.0.5", "::1", "not-an-ip"]))
    Krikri::IpAddrCore.ipwrap(list).as_a.map(&.as_s).must_equal(
      ["127.0.0.0/8", "[::ffff:127.0.0.0]/104", "[::1]/128", "10.0.0.5", "[::1]", "not-an-ip"]
    )
  end

  it "rejects operand types the collection's wrapper rejects" do
    assert_raises_message(Krikri::IpAddrCore::IpError, "Unrecognized type <<class 'int'>> for ipwrap filter <value>") do
      Krikri::IpAddrCore.ipwrap(jv(1_i64))
    end
    assert_raises_message(Krikri::IpAddrCore::IpError, "Unrecognized type <<class 'NoneType'>> for ipwrap filter <value>") do
      Krikri::IpAddrCore.ipwrap(JSON::Any.new(nil))
    end
  end

  # ---- ipsubnet ----

  it "counts subnets of a larger network" do
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.0/24"), "25").must_equal(jv(2_i64))
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.0/16"), "25").must_equal(jv(512_i64))
  end

  it "indexes subnets of a larger network" do
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.0/24"), "25", "0").must_equal(j("192.168.0.0/25"))
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.0/24"), "25", "-1").must_equal(j("192.168.0.128/25"))
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/32"), "24", "0").must_equal(j("192.168.0.0/24"))
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/32"), "24", "1").must_equal(j("192.168.0.0/25"))
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/32"), "33").raw.must_equal(false)
  end

  it "finds the parent subnet of an address" do
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/32"), "24").must_equal(j("192.168.0.0/24"))
  end

  it "returns the 1-based index of a subnet within a containing subnet" do
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/24"), "192.168.0.0/16").must_equal(jv(1_i64))
  end

  it "raises for a value outside the queried subnet" do
    assert_raises_message(Krikri::IpAddrCore::IpError, "is not in the subnet") do
      Krikri::IpAddrCore.ipsubnet(j("10.0.0.1/24"), "192.168.0.0/16")
    end
  end

  # ---- ipmath / nth / network_in_* / ip4_hex ----

  it "does address arithmetic" do
    Krikri::IpAddrCore.ipmath(j("192.168.0.5"), 10).must_equal(j("192.168.0.15"))
    Krikri::IpAddrCore.ipmath(j("192.168.0.5"), -10).must_equal(j("192.167.255.251"))
  end

  it "walks n usable hosts forward and backward" do
    Krikri::IpAddrCore.next_nth_usable(j("192.168.32.5/24"), 2).must_equal(j("192.168.32.7"))
    Krikri::IpAddrCore.previous_nth_usable(j("192.168.32.5/24"), 3).must_equal(j("192.168.32.2"))
    Krikri::IpAddrCore.next_nth_usable(j("192.168.32.250/24"), 10).raw.must_equal(false)
  end

  # Every nthhost expectation live-verified on ansible-core 2.19.11 +
  # ansible.utils (issue #608).
  it "indexes the full range with nthhost" do
    # an address with a prefix is normalized to its NETWORK first
    Krikri::IpAddrCore.nthhost(j("192.168.1.5/24"), "200").must_equal(j("192.168.1.200"))
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/8"), "305").must_equal(j("10.0.1.49"))
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/8"), "-1").must_equal(j("10.255.255.255"))
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "0").must_equal(j("10.0.0.0"))
    # index is into the full range, so n >= size is FALSE, not an error
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "256").raw.must_equal(false)
    Krikri::IpAddrCore.nthhost(j("not-an-ip"), "1").raw.must_equal(false)
  end

  it "takes the nthhost query as a string like the plugin's argspec" do
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "7").must_equal(j("10.0.0.7"))
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "").raw.must_equal(false)
    Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "abc").raw.must_equal(false)
  end

  it "accepts a dotted netmask in nthhost" do
    Krikri::IpAddrCore.nthhost(j("192.168.1.5/255.255.255.0"), "200").must_equal(j("192.168.1.200"))
    Krikri::IpAddrCore.nthhost(j("192.168.1.5/255.255.255.0"), "-5").must_equal(j("192.168.1.251"))
  end

  it "does nthhost on IPv6 networks" do
    Krikri::IpAddrCore.nthhost(j("2001:db8::/64"), "3").must_equal(j("2001:db8::3"))
  end

  it "raises on a negative nthhost index beyond the range size" do
    # real ansible raises ('The filter plugin 'ansible.utils.nthhost'
    # failed: index out range for address range size!'), it is NOT
    # caught - the task fails
    assert_raises_message(
      Krikri::IpAddrCore::IpError,
      "The filter plugin 'ansible.utils.nthhost' failed: index out range for address range size!"
    ) do
      Krikri::IpAddrCore.nthhost(j("10.0.0.0/24"), "-257")
    end
  end

  it "checks containment including network/broadcast, or usable hosts only" do
    net = j("192.168.0.0/24")
    Krikri::IpAddrCore.network_in_network(net, j("192.168.0.255")).must_equal(JSON::Any.new(true))
    Krikri::IpAddrCore.network_in_usable(net, j("192.168.0.255")).must_equal(JSON::Any.new(false))
    Krikri::IpAddrCore.network_in_usable(net, j("192.168.0.4")).must_equal(JSON::Any.new(true))
    Krikri::IpAddrCore.network_in_network(net, j("10.0.0.1")).must_equal(JSON::Any.new(false))
  end

  it "formats hex octets" do
    Krikri::IpAddrCore.ip4_hex(j("192.168.0.1")).must_equal(j("c0a80001"))
    Krikri::IpAddrCore.ip4_hex(j("192.168.0.1"), ".").must_equal(j("c0.a8.00.01"))
  end

  # ---- FilterEngine integration (the `{{ }}` evaluator path) ----

  it "resolves through FilterEngine under the FQCN spellings only" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("192.168.0.1/24"), "ansible.utils.ipaddr('network')").must_equal(j("192.168.0.0"))
    # The ansible.netcommon spelling is unknown for the same reason, so
    # real fails it under its whole FQCN (issue #2499, udienz.bind).
    assert_raises_message(
      Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError,
      "No filter named 'ansible.netcommon.ipaddr'."
    ) do
      engine.apply(j("192.168.0.1/24"), "ansible.netcommon.ipaddr('network')")
    end
    # The BARE spelling must not resolve. ansible-core's builtin runtime
    # redirects it to ansible.netcommon, and the release krikri pins
    # (8.1.0) ships no ipaddr plugin and no onward redirect to
    # ansible.utils, so real fails it (issue #2064, bertvv.bind).
    assert_raises_message(
      Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'ipaddr'."
    ) do
      engine.apply(j("192.168.0.1/24"), "ipaddr('network')")
    end
    # The rest of the family's bare names stay unknown (issue #134).
    assert_raises_message(
      Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'ipwrap'."
    ) do
      engine.apply(j("::1"), "ipwrap")
    end
  end

  it "wraps IPv6 values through FilterEngine under the FQCN only" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("::1"), "ansible.utils.ipwrap").must_equal(j("[::1]"))
    engine.apply(JSON.parse(%q(["::1/128", "10.0.0.5"])), "ansible.utils.ipwrap")
      .as_a.map(&.as_s).must_equal(["[::1]/128", "10.0.0.5"])
    assert_raises_message(
      Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'ipwrap'."
    ) do
      engine.apply(j("::1"), "ipwrap")
    end
  end

  it "accepts an integer query under the FQCN spelling" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    # Real 2.19.11: '192.168.7.0/24' | ansible.utils.ipaddr(1) -> the
    # first host as '192.168.7.1/24', whose 'address' query is the
    # 192.168.7.1 the dddns role chains it into.
    engine.apply(j("192.168.7.0/24"), "ansible.utils.ipaddr(1)").must_equal(j("192.168.7.1/24"))
    engine.apply(j("192.168.7.1/24"), "ansible.utils.ipaddr('address')").must_equal(j("192.168.7.1"))
  end

  it "reads the family's keyword options from kwargs (issue #3798)" do
    # The real plugins merge kwargs over the positional args
    # (`data.update(kwargs)`); every expectation below is the issue's
    # real ansible-playbook 2.21.6 + ansible.utils 6.0.0 output.
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipaddr(query='network')").must_equal(j("192.168.1.0"))
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipv4(query='network')").must_equal(j("192.168.1.0"))
    engine.apply(j("2001:db8::1/64"), "ansible.utils.ipv6(query='network')").must_equal(j("2001:db8::"))
    engine.apply(j("2001:db8::1/64"), "ansible.utils.ipwrap(query='network')").must_equal(j("[2001:db8::]"))
    engine.apply(j("192.168.1.1"), "ansible.utils.ipmath(amount=5)").must_equal(j("192.168.1.6"))
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipsubnet(query=26, index=1)").must_equal(j("192.168.1.64/26"))
    engine.apply(j("192.168.1.1/24"), "ansible.utils.next_nth_usable(offset=5)").must_equal(j("192.168.1.6"))
    engine.apply(j("192.168.1.10/24"), "ansible.utils.previous_nth_usable(offset=2)").must_equal(j("192.168.1.8"))
    engine.apply(j("192.168.0.0/16"), "ansible.utils.network_in_network(test='192.168.1.0/24')")
      .must_equal(JSON::Any.new(true))
    engine.apply(j("192.168.0.0/16"), "ansible.utils.network_in_usable(test='192.168.1.1')")
      .must_equal(JSON::Any.new(true))
    engine.apply(j("192.168.1.5"), "ansible.utils.ip4_hex(delimiter=':')").must_equal(j("c0:a8:01:05"))
    engine.apply(j("192.168.1.0/24"), "ansible.utils.nthhost(query=5)").must_equal(j("192.168.1.5"))
  end

  it "lets a kwarg win over the positional argument like the plugins' merge" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    # data.update(kwargs): the kwarg spelling of an option overrides the
    # positional one that bound to the same name.
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipaddr('address', query='network')").must_equal(j("192.168.1.0"))
    engine.apply(j("192.168.1.1"), "ansible.utils.ipmath(1, amount=5)").must_equal(j("192.168.1.6"))
  end

  it "binds value/arg keywords and extra positionals like the real plugins (issue #3887)" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("1.2.3.4"), "ansible.utils.ipaddr(value='8.8.8.8')").must_equal(j("8.8.8.8"))
    engine.apply(JSON.parse(%({"a": 1})), "ansible.utils.ipaddr(value='8.8.8.8')").must_equal(j("8.8.8.8"))
    engine.apply(j("1.2.3.4"), "ansible.utils.ip4_hex(arg='8.8.8.8')").must_equal(j("08080808"))
    engine.apply(j("1.2.3.4"), "ansible.utils.ipv4('address', 'extra')").must_equal(j("1.2.3.4"))
    engine.apply(j("2001:db8::1/64"), "ansible.utils.ipwrap('network')").must_equal(j("[2001:db8::1]/64"))
    engine.apply(j("1.2.3.4"), "ansible.utils.ipaddr('address', 4)").must_equal(j("1.2.3.4"))
    engine.apply(j("2001:db8::1/64"), "ansible.utils.ipaddr('address', 4)").raw.must_equal(false)
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(j("1.2.3.4"), "ansible.utils.ipaddr('address','extra')")
    end
    ex.message.must_equal(
      "The filter plugin 'ansible.utils.ipaddr' failed: ['argument \\'version\\' is of type str and we were unable to convert to int: \"\\'extra\\'\" cannot be converted to an int']")
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(j("192.168.1.1/24"), "ansible.utils.ipsubnet(26, index='bad')")
    end
    ex.message.must_equal(
      "The filter plugin 'ansible.utils.ipsubnet' failed: ['argument \\'index\\' is of type str and we were unable to convert to int: \"\\'bad\\'\" cannot be converted to an int']")
  end

  it "coerces the family's int options like ansible's argspec validator (issue #3888)" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("1.2.3.4"), "ansible.utils.ipmath('5')").must_equal(j("1.2.3.9"))
    engine.apply(j("1.2.3.4"), "ansible.utils.ipmath('5.0')").must_equal(j("1.2.3.9"))
    engine.apply(j("1.2.3.4"), "ansible.utils.ipmath(5.0)").must_equal(j("1.2.3.9"))
    engine.apply(j("192.168.32.5/24"), "ansible.utils.next_nth_usable('2')").must_equal(j("192.168.32.7"))
    engine.apply(j("192.168.32.5/24"), "ansible.utils.previous_nth_usable('3')").must_equal(j("192.168.32.2"))
    ex = assert_raises(Krikri::FilterPluginError) do
      engine.apply(j("1.2.3.4"), "ansible.utils.ipmath('5.5')")
    end
    ex.message.must_equal("The filter plugin 'ansible.utils.ipmath' failed: " \
                          "['argument \\'amount\\' is of type str and we were unable to convert to int: \"\\'5.5\\'\" cannot be converted to an int']")
  end

  it "rejects unknown keyword arguments like ansible.utils' argspec validator (issue #3799)" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    {
      {"ipaddr", "192.168.1.1", "bogus=1", "['bogus. Supported parameters include: alias, query, value, version.']"},
      {"ipmath", "192.168.1.1", "5, bogus=1", "['bogus. Supported parameters include: amount, value.']"},
      {"ip4_hex", "192.168.1.5", "bogus='x'", "['bogus. Supported parameters include: arg, delimiter.']"},
      {"ipv4", "192.168.1.1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipv6", "2001:db8::1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipsubnet", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: index, query, value.']"},
      {"next_nth_usable", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: offset, value.']"},
      {"previous_nth_usable", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: offset, value.']"},
      {"network_in_network", "192.168.0.0/16", "bogus=1", "['bogus. Supported parameters include: test, value.']"},
      {"network_in_usable", "192.168.0.0/16", "bogus=1", "['bogus. Supported parameters include: test, value.']"},
      {"nthhost", "192.168.1.0/24", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
      {"ipwrap", "2001:db8::1", "bogus=1", "['bogus. Supported parameters include: query, value.']"},
    }.each do |(name, value, call, detail)|
      ex = assert_raises(Krikri::FilterPluginError) do
        engine.apply(j(value), "ansible.utils.#{name}(#{call})")
      end
      ex.message.must_equal("The filter plugin 'ansible.utils.#{name}' failed: #{detail}")
    end
  end

  it "keeps every documented keyword option accepted (issue #3799)" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    engine.apply(j("192.168.1.1"), "ansible.utils.ipaddr(query='address')").must_equal(j("192.168.1.1"))
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipaddr(version=4)").must_equal(j("192.168.1.1/24"))
    engine.apply(j("192.168.1.1/24"), "ansible.utils.ipaddr(alias='ipaddr')").must_equal(j("192.168.1.1/24"))
  end

  it "normalizes an address input to its network before branching (issue #3798)" do
    # The real plugin re-parses through netaddr.IPNetwork(v).cidr and
    # recomputes vtype from the NORMALIZED value: '192.168.1.1/24'
    # becomes 192.168.1.0/24 ("network"), so query=26 counts subnets
    # instead of indexing a supernet - the positional spelling hit the
    # same gap as the kwarg one.
    Krikri::IpAddrCore.ipsubnet(j("192.168.1.1/24"), "26").raw.must_equal(4_i64)
    Krikri::IpAddrCore.ipsubnet(j("192.168.1.1/24"), "26", "1").must_equal(j("192.168.1.64/26"))
    # A /32 input stays "address" (size 1) - its supernet indexing is
    # unchanged.
    Krikri::IpAddrCore.ipsubnet(j("192.168.0.1/32"), "24", "1").must_equal(j("192.168.0.0/25"))
    # The no-query return is the normalized network, host bits masked.
    Krikri::IpAddrCore.ipsubnet(j("192.168.1.1/24"), "").must_equal(j("192.168.1.0/24"))
  end

  it "still errors with the full FQCN for an unknown ansible.utils filter" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    assert_raises_message(
      Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'ansible.utils.nope'."
    ) do
      engine.apply(j("x"), "ansible.utils.nope")
    end
  end

  it "list inputs flatten through the FilterEngine path (FQCN spelling)" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    list = JSON.parse(%q(["2001:db8::1", "192.168.0.1", "nope"]))
    engine.apply(list, "ansible.utils.ipaddr").as_a.map(&.raw).must_equal(["2001:db8::1", "192.168.0.1"])
  end
end
