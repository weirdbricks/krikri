require "../minitest_helper"

# Pins plugins/nsupdate.cr's argument-validation surface against real
# community.general.nsupdate (confirmed via
# testing/podman-diff/cases/nsupdate_edge_cases.yml cases N10/N11/N14-N16):
#
# - port/ttl/timeout are AnsibleModule type-converted (int/int/float)
#   BEFORE the choices checks, failing with parameters.py's wording
# - key_algorithm=gss-tsig + key_name fails with the Ansible module's
#   incompatibility check, which runs before any gssapi import
# - the record type is parsed only at record_exists time (dnspython's
#   UnknownRdatatype wording, after TSIG/zone setup, pre-network)
# - value validation is moment-of-use: it happens after the first probe
#   round trip, so with an unreachable server a missing or malformed
#   value fails with the connection error first, not the value error
#   (port 1 - nothing listens there, so the refused connection is
#   deterministic on any dev host)
describe "nsupdate plugin validation surface" do
  it "fails a non-integer port with the type-conversion wording" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1",
      "record" => "a.example.org.",
      "zone"   => "example.org.",
      "port"   => "not-a-port",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'port' is of type str and we were unable to convert to int: " \
      "\"'not-a-port'\" cannot be converted to an int"
    )
  end

  it "fails a non-integer ttl with the type-conversion wording" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1",
      "record" => "a.example.org.",
      "zone"   => "example.org.",
      "ttl"    => "not-a-ttl",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'ttl' is of type str and we were unable to convert to int: " \
      "\"'not-a-ttl'\" cannot be converted to an int"
    )
  end

  it "fails a non-float timeout with the type-conversion wording" do
    result = PluginSpecHelper.run("nsupdate", {
      "server"  => "127.0.0.1",
      "record"  => "a.example.org.",
      "zone"    => "example.org.",
      "timeout" => "not-a-timeout",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'timeout' is of type str and we were unable to convert to float: " \
      "<class 'str'> cannot be converted to a float"
    )
  end

  it "fails gss-tsig + key_name with the real incompatibility check" do
    result = PluginSpecHelper.run("nsupdate", {
      "server"        => "127.0.0.1",
      "record"        => "a.example.org.",
      "zone"          => "example.org.",
      "key_algorithm" => "gss-tsig",
      "key_name"      => "nsupdate",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("key_name cannot be used with GSS-TSIG")
  end

  # community.general declares its gssapi import with a reason and a URL, and
  # the module runs under the task's interpreter (issue #2954). A stand-in
  # interpreter without gssapi keeps this independent of the host's packages.
  it "reports a missing gssapi with the module's reason, URL and pinned interpreter" do
    python = PluginSpecHelper.tmp_path("python-without-gssapi")
    File.write(python, <<-SH)
      #!/bin/sh
      case "$2" in
        "import gssapi") echo "ModuleNotFoundError: No module named 'gssapi'" >&2; exit 1 ;;
        *sys.executable*) echo /opt/fake/python3 ;;
      esac
      SH
    File.chmod(python, 0o755)

    result = PluginSpecHelper.run("nsupdate", {
      "server"        => "127.0.0.1",
      "record"        => "a.example.org.",
      "zone"          => "example.org.",
      "key_algorithm" => "gss-tsig",
    }, vars: {"ansible_python_interpreter" => python})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to import the required Python library (gssapi) on #{System.hostname}'s Python /opt/fake/python3. " \
      "This is required for gss-tsig keys. " \
      "See https://github.com/pythongssapi/python-gssapi for more info. " \
      "Please read the module documentation and install it in the appropriate location. " \
      "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
      "please consult the documentation on ansible_python_interpreter"
    )
  end

  it "fails an unknown record type with dnspython's wording" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1",
      "record" => "a.example.org.",
      "zone"   => "example.org.",
      "type"   => "NOTATYPE",
      "value"  => "192.0.2.1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Record error: DNS resource record type is unknown.")
  end

  it "reports the connection error before a missing value (moment-of-use)" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1",
      "port"   => "1",
      "record" => "a.example.org.",
      "zone"   => "example.org.",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("DNS server error")
  end

  it "reports the connection error before a malformed value (moment-of-use)" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1",
      "port"   => "1",
      "record" => "a.example.org.",
      "zone"   => "example.org.",
      "type"   => "A",
      "value"  => "not-an-ip",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("DNS server error")
  end

  # community.general 12.3.0 added server FQDN support: from that release
  # the module resolves the server parameter (AAAA first, then A) before
  # TSIG, zone and record work, so a NAME with no answer fails ahead of
  # those checks. Confirmed against ansible-playbook (13.x) for the issue
  # #1381 playbook, where server: 19 is not an IPv4/IPv6 literal and is
  # therefore asked of DNS as a name, and for the same playbook with a
  # key_name but no key_secret, where the resolution failure still wins.
  #
  # On a host whose resolver ANSWERS (NXDOMAIN here, the #1378 family)
  # that is the module's own "Failed to resolve server" line; on a host
  # whose resolver ERRORS (timeout/REFUSED, issue #2664) the module
  # surfaces dnspython's NoNameservers text instead. Which of the two a
  # given dev host produces is its resolv.conf's business, so this case
  # pins the SHAPE both engines share - the key_secret check losing to
  # resolution - and accepts either line, byte-pinned per shape. The
  # shapes are pinned byte for byte by the 127.0.1 and '' cases below
  # (NXDOMAIN / root on every sane resolver) and, for the error shape,
  # by the live replay: on this box both engines print the identical
  # "All nameservers failed ... 19. IN A: Server Do53:... answered ..."
  # line (see test/fixtures/divergence/live/cases.txt, issue 2664).
  it "fails a numeric non-address server before any TSIG work on 12.3.0+" do
    result = PluginSpecHelper.run("nsupdate", {
      "server"   => "19",
      "record"   => "33",
      "zone"     => "kpg-test.zone",
      "state"    => "absent",
      "key_name" => "key-without-secret",
    }, collection_version: "13.2.0")

    result["failed"].as_bool.must_equal(true)
    msg = result["msg"].as_s
    assert(msg == "Failed to resolve server '19' to an IP address" ||
           msg.starts_with?("DNS resolution error for server '19': All nameservers failed to answer the query 19. IN "),
      "expected the unresolvable or DNS-resolution-error line for '19', got: #{msg}")
  end

  # Python's ipaddress accepts only a four-strict-octet IPv4 literal, so
  # 127.0.1 is asked of DNS as a name and fails there; getaddrinfo would
  # read it as 127.0.0.1 and go on to query (confirmed against
  # ansible-playbook on the same host).
  it "fails an IPv4 shorthand server as unresolvable instead of querying 127.0.0.1" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.1",
      "record" => "33",
      "zone"   => "kpg-test.zone",
      "state"  => "absent",
    }, collection_version: "13.2.0")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to resolve server '127.0.1' to an IP address")
  end

  it "fails an empty server as unresolvable" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "",
      "record" => "33",
      "zone"   => "kpg-test.zone",
      "state"  => "absent",
    }, collection_version: "13.2.0")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to resolve server '' to an IP address")
  end

  # Before 12.3.0 there is no resolution at all: the raw server string goes
  # to dnspython, whose address-family probe raises a bare ValueError for
  # any non-literal. Ansible reports that uncaught crash as a message-less
  # module failure ("Task failed: Module failed."), and it happens at the
  # first network call - not up front - so the key/TSIG checks still run
  # first and the record type is still validated ahead of it (both
  # confirmed against ansible-playbook with Debian's community.general
  # 11.2.1, the release its ansible package ships).
  it "reports a non-literal server as a message-less module crash on 11.2.1" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "19",
      "record" => "33",
      "zone"   => "kpg-test.zone",
      "state"  => "absent",
    }, collection_version: "11.2.1")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed.")
  end

  it "keeps the key_secret check ahead of the 11.2.1 crash" do
    result = PluginSpecHelper.run("nsupdate", {
      "server"   => "19",
      "record"   => "33",
      "zone"     => "kpg-test.zone",
      "state"    => "absent",
      "key_name" => "key-without-secret",
    }, collection_version: "11.2.1")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Missing key_secret")
  end

  it "keeps the unknown record type check ahead of the 11.2.1 crash" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "19",
      "record" => "33",
      "zone"   => "kpg-test.zone",
      "state"  => "absent",
      "type"   => "NOTATYPE",
    }, collection_version: "11.2.1")

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Record error: DNS resource record type is unknown.")
  end

  it "fails a float port string with the str wording" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "53.5",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'port' is of type str and we were unable to convert to int: \"'53.5'\" cannot be converted to an int")
  end

  it "rejects an out-of-range port at connect time" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "70000",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: connect_ex(): port must be 0-65535.")
  end

  it "rejects a negative port at connect time" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "-1",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: connect_ex(): port must be 0-65535.")
  end

  it "crashes on an empty zone the way the module indexes it" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a.example.org.", "zone" => "", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: string index out of range")
  end

  it "crashes on an empty DNS label in the record" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a..b.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: A DNS label is empty.")
  end

  it "crashes on an over-long DNS label" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "#{"a" * 64}.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: A DNS label is > 63 octets long.")
  end

  it "crashes on a TYPE<n> type out of range" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a.example.org.", "zone" => "example.org.", "type" => "TYPE65536", "value" => "x",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: type must be an int between >= 0 and <= 65535")
  end

  it "wraps an empty server label as a resolution error" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "a..b", "collection_version" => "12.5.0",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    }, collection_version: "12.5.0")
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("DNS resolution error for server 'a..b': A DNS label is empty.")
  end

  it "fails gss-tsig with an IP server as not-an-FQDN" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "record" => "a.example.org.", "zone" => "example.org.",
      "key_algorithm" => "gss-tsig", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("server must be a FQDN")
  end

  it "treats an empty key_name as no key_name" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a.example.org.", "zone" => "example.org.", "key_name" => "", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("DNS server error")
  end

  it "names both missing required arguments" do
    result = PluginSpecHelper.run("nsupdate", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: record, server")
  end

  it "converts native bool/float int params like Ansible does" do
    marked_bool = Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(true).to_json
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => marked_bool,
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("DNS server error")

    marked_float = Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(53.0).to_json
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => marked_float,
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("DNS server error")
  end

  # dnspython decodes key_secret with Python's base64.decodebytes(secret.encode()),
  # so the UTF-8 bytes of a non-ASCII character are discarded like any other
  # byte outside the base64 alphabet instead of counting as data characters
  # (issue #3391).
  it "ignores non-ASCII bytes in key_secret like Python's binascii" do
    ["AAAAé", "é", "aaaaé", "abc==d"].each do |secret|
      result = PluginSpecHelper.run("nsupdate", {
        "server" => "127.0.0.1", "port" => "1",
        "record" => "a.example.org.", "zone" => "example.org.",
        "key_name" => "nsupdate", "key_secret" => secret, "value" => "192.0.2.1",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("DNS server error")
    end
  end

  it "reports binascii's padding error for non-ASCII secrets whose data characters are short" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a.example.org.", "zone" => "example.org.",
      "key_name" => "nsupdate", "key_secret" => "aaaé", "value" => "192.0.2.1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("TSIG key error: Incorrect padding")
  end

  it "rejects an integer literal beyond Int64 in a port" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "99999999999999999999",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: connect_ex(): port must be 0-65535.")
  end

  # The module's own deps.declare("dnspython") block imports these six
  # submodules at import time, so a target whose interpreter cannot import
  # them fails deps.validate before RecordManager exists and before a single
  # DNS packet is sent (issue #2915). Port 1 is the discriminator: without
  # the gate the plugin reaches connect_ex and reports the refusal instead.
  it "fails with real's dnspython gate instead of querying the server" do
    python = python_without_dnspython
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "1",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    }, {"ansible_python_interpreter" => python})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal(
      "Failed to import the required Python library (dnspython) on #{System.hostname}'s Python #{python}. " \
      "See https://github.com/rthalley/dnspython for more info. " \
      "Please read the module documentation and install it in the appropriate location. " \
      "If the required library is installed, but Ansible is using the wrong Python interpreter, " \
      "please consult the documentation on ansible_python_interpreter")
  end

  # AnsibleModule's argument checks run before deps.validate, so a bad port
  # still fails with parameters.py's wording on a target without the library.
  it "keeps the dnspython gate behind AnsibleModule's argument checks" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "port" => "not-a-port",
      "record" => "a.example.org.", "zone" => "example.org.", "value" => "192.0.2.1",
    }, {"ansible_python_interpreter" => python_without_dnspython})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to convert to int")
  end

  # deps.validate also runs before the module body's own empty-record check.
  it "keeps the dnspython gate ahead of the empty-record check" do
    result = PluginSpecHelper.run("nsupdate", {
      "server" => "127.0.0.1", "record" => "",
      "zone" => "example.org.", "value" => "192.0.2.1",
    }, {"ansible_python_interpreter" => python_without_dnspython})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Failed to import the required Python library (dnspython)")
  end
end

# A stand-in interpreter that fails every dns import, the state a target
# without dnspython is in, while still reporting its own sys.executable the
# way missing_required_lib names the interpreter.
private def python_without_dnspython : String
  path = PluginSpecHelper.tmp_path("python-without-dnspython")
  File.write(path, <<-SHIM)
    #!/bin/sh
    case "$*" in
      *"print(sys.executable)"*) echo "#{path}" ;;
      *"import dns."*) echo "ModuleNotFoundError: No module named 'dns'" >&2; exit 1 ;;
      *) exit 0 ;;
    esac
    SHIM
  File.chmod(path, 0o755)
  path
end
