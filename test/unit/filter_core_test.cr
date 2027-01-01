require "../minitest_helper"
require "../../src/krikri/variable_substitutor/filter_core"

# The ONE shared implementation for the string/path filter family (was
# two independently-maintained copies - Jinja-engine side in jinja_filters.cr,
# JSON::Any-side in filter_engine.cr - with regex_replace already
# drifted: the Jinja engine copy used Crystal's native gsub backref expansion,
# the engine copy a hand-rolled `\\d` substitution).
describe Krikri::VariableSubstitutor::FilterCore do
  # issue #3695: CPython's math.pow raises OverflowError (ansible's "math
  # range error") when the result overflows, where Crystal returns Infinity.
  it "pow raises math range error on float overflow" do
    core = Krikri::VariableSubstitutor::FilterCore
    ex = assert_raises(Exception) do
      core.pow(JSON::Any.new(10_i64), JSON::Any.new(1000_i64))
    end
    ex.message.must_equal("math range error")
    assert_raises_message(Exception, "math range error") do
      core.pow(JSON::Any.new(-10.0), JSON::Any.new(1001_i64))
    end
    core.pow(JSON::Any.new(2_i64), JSON::Any.new(10_i64)).must_equal(1024.0)
    core.pow(JSON::Any.new(10_i64), JSON::Any.new(-1000_i64)).must_equal(0.0)
  end

  # issue #3897: CPython's math_pow returns IEEE specials directly for
  # non-finite operands instead of applying the finite**finite checks.
  it "pow returns IEEE specials for non-finite operands" do
    core = Krikri::VariableSubstitutor::FilterCore
    inf = JSON::Any.new(Float64::INFINITY)
    neg_inf = JSON::Any.new(-Float64::INFINITY)
    nan = JSON::Any.new(Float64::NAN)

    core.pow(JSON::Any.new(2.0), inf).must_equal(Float64::INFINITY)
    core.pow(JSON::Any.new(-2.0), neg_inf).must_equal(0.0)
    core.pow(inf, JSON::Any.new(0_i64)).must_equal(1.0)
    core.pow(JSON::Any.new(1.0), nan).must_equal(1.0)
    core.pow(nan, JSON::Any.new(0_i64)).must_equal(1.0)
    core.pow(JSON::Any.new(0.5), neg_inf).must_equal(Float64::INFINITY)
    core.pow(neg_inf, JSON::Any.new(-1_i64)).must_equal(-0.0)
    Math.copysign(1.0, core.pow(neg_inf, JSON::Any.new(-1_i64))).must_equal(-1.0)
    core.pow(nan, JSON::Any.new(2_i64)).nan?.must_equal(true)
    core.pow(JSON::Any.new(2.0), nan).nan?.must_equal(true)

    assert_raises_message(Exception, "math domain error") do
      core.pow(JSON::Any.new(-2.0), JSON::Any.new(0.5))
    end
    assert_raises_message(Exception, "math domain error") do
      core.pow(JSON::Any.new(0.0), JSON::Any.new(-1.0))
    end
    assert_raises_message(Exception, "math range error") do
      core.pow(JSON::Any.new(10.0), JSON::Any.new(400.0))
    end
  end

  # issue #3556: LooseVersion.parse keeps unmatched spans as string
  # components (Python's re.split capturing group), so a leading control
  # character, newline, uppercase letter or space meets the leading int of
  # the other version and raises the TypeError real ansible reports instead
  # of being dropped. Trailing text only makes the list longer.
  it "keeps unmatched LooseVersion spans as string components" do
    core = Krikri::VariableSubstitutor::FilterCore
    ["\x01", "\n4.2.1", "V4.2.1", " 4.2.1"].each do |value|
      ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::VersionCompareError) do
        core.loose_version_cmp(value, "4.2.1")
      end
      ex.message.must_equal("'<' not supported between instances of 'str' and 'int'")
    end
    core.loose_version_cmp("4.2.1\n", "4.2.1").must_equal(1)
    ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::VersionCompareError) do
      core.loose_version_cmp("1.0", "1-0")
    end
    ex.message.must_equal("'<' not supported between instances of 'int' and 'str'")
  end

  # issue #3685: CPython lowercases only the text before an IPv6 zone
  # identifier, leaving the zone's case untouched.
  it "urlsplit preserves an IPv6 zone identifier's case" do
    Krikri::VariableSubstitutor::FilterCore.urlsplit("http://[FE80::1%tESt]/", "hostname")
      .as_s.must_equal("fe80::1%tESt")
  end

  it "regex_replace substitutes every match with backreferences" do
    Krikri::VariableSubstitutor::FilterCore.regex_replace("v1.12.1", "^v?([0-9.]+)$", "\\1")
      .must_equal("1.12.1")
    Krikri::VariableSubstitutor::FilterCore.regex_replace("a-b-c", "-", "+")
      .must_equal("a+b+c")
  end

  it "regex_replace renders a non-participating group as empty" do
    Krikri::VariableSubstitutor::FilterCore.regex_replace("abc", "(x)|(abc)", "\\1\\2")
      .must_equal("abc")
  end

  # Python's re.sub template, which Ansible's regex_replace hands straight to
  # it: named refs are as valid as indexed ones. rhel9_stig builds its
  # /etc/passwd parser out of a `uid: \g<uid>` template (issue #2312).
  it "regex_replace expands \\g<name> and \\g<number> references" do
    core = Krikri::VariableSubstitutor::FilterCore
    entry = "^(?<id>[^:]*):(?<pw>[^:]*):(?<uid>[^:]*)$"
    core.regex_replace("adm:x:3", entry, "uid: \\g<uid>").must_equal("uid: 3")
    core.regex_replace("adm:x:3", entry, "\\g<2>/\\g<3>").must_equal("x/3")
    # `\g<0>` is the whole match; a name the pattern lacks raises Python's
    # unknown-group-name error instead of rendering empty.
    core.regex_replace("ab", "ab", "\\g<0>").must_equal("ab")
    assert_raises_message(Exception, "unknown group name 'missing'") do
      core.regex_replace("ab", "ab", "\\g<0>\\g<missing>")
    end
  end

  it "regex_replace reads two-digit indices greedily and \\\\ as a literal backslash" do
    core = Krikri::VariableSubstitutor::FilterCore
    pattern = "^(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)"
    core.regex_replace("abcdefghijkl", pattern, "\\12").must_equal("l")
    core.regex_replace("a-b", "-", "\\\\").must_equal("a\\b")
  end

  it "regex_replace honors ignorecase/multiline options (Python re.I/re.M, NOT dotall)" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.regex_replace("a1\nb2", "^b(\\d)", "X\\1", Regex::Options::MULTILINE_ONLY)
      .must_equal("a1\nX2")
    # Python's re.M only moves ^/$ to line boundaries; `.` must NOT cross
    # newlines (Crystal's Regex::Options::MULTILINE would imply DOTALL).
    core.regex_replace("1\nb2", "1.b", "Z", Regex::Options::MULTILINE_ONLY)
      .must_equal("1\nb2")
    core.regex_replace("HELLO", "hello", "X", Regex::Options::IGNORE_CASE)
      .must_equal("X")
  end

  it "regex_escape escapes special characters" do
    Krikri::VariableSubstitutor::FilterCore.regex_escape("a.b*c")
      .must_equal(Regex.escape("a.b*c"))
  end

  it "normpath collapses . and .. without absolutizing" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.normpath("/a/./b//c").must_equal("/a/b/c")
    core.normpath("a/../b").must_equal("b")
    core.normpath("../a").must_equal("../a")
    core.normpath("").must_equal(".")
  end

  # issue #3682: os.path.realpath is non-strict, so it still follows a symlink
  # whose target does not exist instead of leaving the link name in place.
  it "realpath follows dangling symlinks" do
    core = Krikri::VariableSubstitutor::FilterCore
    dir = PluginSpecHelper.tmp_path("filter-core-realpath-dangling")
    Dir.mkdir_p(dir)
    absolute_link = File.join(dir, "absolute_link")
    File.symlink("/nonexistent_target", absolute_link)
    core.realpath("#{absolute_link}/foo").must_equal("/nonexistent_target/foo")

    relative_link = File.join(dir, "relative_link")
    File.symlink("missing_dir/target", relative_link)
    core.realpath("#{dir}/relative_link/foo").must_equal("#{dir}/missing_dir/target/foo")
  end

  it "splitext splits root and extension Python-style" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.splitext("/etc/nginx/nginx.conf").must_equal({"/etc/nginx/nginx", ".conf"})
    core.splitext("/etc/nginx/nginx").must_equal({"/etc/nginx/nginx", ""})
  end

  # ansible's win_* filters run Python's ntpath on the control node, so the
  # drive colon, both separators and the UNC grammar apply regardless of the
  # OS krikri runs on. Values live-verified against Python 3.13's ntpath.
  it "win_basename/win_dirname/win_splitdrive follow ntpath, not posixpath" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.win_basename("C:\\x\\y.txt").must_equal("y.txt")
    core.win_dirname("C:\\x\\y.txt").must_equal("C:\\x")
    core.win_splitdrive("C:\\x\\y.txt").must_equal({"C:", "\\x\\y.txt"})
    core.win_dirname("C:/x/y").must_equal("C:/x")
    core.win_splitdrive("C:x").must_equal({"C:", "x"})
    core.win_basename("\\\\server\\share\\d\\f").must_equal("f")
    core.win_dirname("\\\\server\\share\\d\\f").must_equal("\\\\server\\share\\d")
    core.win_splitdrive("\\\\server\\share\\d\\f").must_equal({"\\\\server\\share", "\\d\\f"})
    core.win_dirname("\\").must_equal("\\")
    core.win_basename("x\\y\\").must_equal("")
    core.win_dirname("x\\y\\").must_equal("x\\y")
  end

  it "urlsplit strips leading C0 controls and spaces and removes tab/CR/LF" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.urlsplit(" http://x/y", "scheme").as_s.must_equal("http")
    core.urlsplit("\u0001\t http://x/y", "scheme").as_s.must_equal("http")
    core.urlsplit("ht\ttp://x", "scheme").as_s.must_equal("http")
    core.urlsplit("h\rt\ntp://x:80/y", "netloc").as_s.must_equal("x:80")
  end

  it "commonpath finds the longest shared SEGMENT prefix" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.commonpath(["/var/log/nginx", "/var/log/redis"]).must_equal("/var/log")
    core.commonpath(["/var/log/a", "/var/lib/b"]).must_equal("/var")
    assert_raises_message(Exception, "commonpath() arg is an empty sequence") do
      core.commonpath([] of String)
    end
    assert_raises_message(Exception, "Can't mix absolute and relative paths") do
      core.commonpath(["/a", "b"])
    end
    # not a character prefix: "common" != "commondir" -> only the
    # root segment is shared
    core.commonpath(["/common", "/commondir"]).must_equal("/")
  end

  it "urlsplit rejects signed and spaced ports as cast failures" do
    core = Krikri::VariableSubstitutor::FilterCore
    ["http://host:+80/", "http://host:-1/", "http://host: 80/", "http://host:１２/"].each do |url|
      ex = assert_raises(Exception) { core.urlsplit(url, "port") }
      ex.message.to_s.must_include("Port could not be cast to integer value as")
    end
    core.urlsplit("http://host:00080/", "port").raw.must_equal(80_i64)
    core.urlsplit("http://host:/", "port").raw.must_be_nil
    ex = assert_raises(Exception) { core.urlsplit("http://host:99999999999999999999999/", "port") }
    ex.message.to_s.must_equal("Port out of range 0-65535")
  end

  it "urlsplit quotes port cast failures with Python repr" do
    core = Krikri::VariableSubstitutor::FilterCore
    ex = assert_raises(Exception) { core.urlsplit("http://host:a'b/", "port") }
    ex.message.to_s.must_equal("Port could not be cast to integer value as \"a'b\"")
    ex = assert_raises(Exception) { core.urlsplit("http://host:a\\b/", "port") }
    ex.message.to_s.must_equal("Port could not be cast to integer value as 'a\\\\b'")
  end

  it "commonpath drops dot segments like posixpath" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.commonpath(["/a/b", "/a/./b"]).must_equal("/a/b")
    core.commonpath(["./a/b", "a/b"]).must_equal("a/b")
    core.commonpath(["/a/./b/../c", "/a/b/../c"]).must_equal("/a/b/../c")
    core.commonpath([".", "./a"]).must_equal("")
  end

  it "path_join resets on absolute components" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.path_join(["a", "b", "c"]).must_equal("a/b/c")
    core.path_join(["a", "/etc", "c"]).must_equal("/etc/c")
  end

  it "expandvars leaves unset variables as-is" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.expandvars("no vars here").must_equal("no vars here")
    # $KRIKRI_SURELY_UNSET must survive untouched (Python's own behavior)
    core.expandvars("$KRIKRI_SURELY_UNSET/x").must_equal("$KRIKRI_SURELY_UNSET/x")
    core.expandvars("${KRIKRI_SURELY_UNSET}/x").must_equal("${KRIKRI_SURELY_UNSET}/x")
  end

  describe "expandvars unterminated braces" do
    serial!

    it "expandvars leaves an unterminated braced reference untouched" do
      core = Krikri::VariableSubstitutor::FilterCore
      ENV["KRIKRI_EXPANDVARS_TEST"] = "EXPANDED"
      begin
        # posixpath consumes the whole malformed `${...` token, so a $NAME
        # inside it must not be expanded (issue #3688).
        core.expandvars("${$KRIKRI_EXPANDVARS_TEST").must_equal("${$KRIKRI_EXPANDVARS_TEST")
        core.expandvars("${x$KRIKRI_EXPANDVARS_TEST} $KRIKRI_EXPANDVARS_TEST")
          .must_equal("${x$KRIKRI_EXPANDVARS_TEST} EXPANDED")
      ensure
        ENV.delete("KRIKRI_EXPANDVARS_TEST")
      end
    end
  end

  it "type_debug maps to Python type names" do
    core = Krikri::VariableSubstitutor::FilterCore
    core.type_debug(JSON.parse("[1,2]")).must_equal("list")
    core.type_debug(JSON.parse(%({"a": 1}))).must_equal("dict")
    core.type_debug(JSON.parse("3")).must_equal("int")
    core.type_debug(JSON.parse("3.5")).must_equal("float")
    core.type_debug(JSON.parse("true")).must_equal("bool")
    core.type_debug(JSON.parse("null")).must_equal("NoneType")
    core.type_debug(JSON.parse(%("s"))).must_equal("str")
  end

  describe "family 2: data/hash/encoding" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    it "hash defaults to sha1 and supports the hashlib algorithm set" do
      core.hash("abc", "sha1").must_equal("a9993e364706816aba3e25717850c26c9cd0d89d")
      core.hash("abc", "sha256").must_equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
      core.hash("abc", "SHA512").must_equal(core.hash("abc", "sha512"))
      core.hash("abc", "sha3-256").must_equal("3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532")
      core.hash("abc", "sha3_256").must_equal(core.hash("abc", "sha3-256"))
      core.hash("abc", "ripemd160").must_equal("8eb208f7e05d987a9b044a8e98c6b087f15a0bfc")
      core.hash("abc", "sm3").must_equal("66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0")
      core.hash("abc", "md5-sha1").must_equal("900150983cd24fb0d6963f7d28e17f72a9993e364706816aba3e25717850c26c9cd0d89d")
      core.hash("abc", "blake2b512").must_equal(core.hash("abc", "blake2b"))
      core.hash("abc", "sha512_224").must_equal("4634270f707b6a54daae7530460842e20e37ed265ceee9a43e8924aa")
      assert_raises_message(Exception, "hexdigest() missing required argument 'length' (pos 1)") do
        core.hash("abc", "shake_128")
      end
      assert_raises_message(Exception, "unsupported hash type nope") { core.hash("abc", "nope") }
      assert_raises_message(Exception, "unsupported hash type NOPE") { core.hash("abc", "NOPE") }
    end

    it "checksum/md5/sha1 produce known hex digests" do
      core.checksum("abc").must_equal("a9993e364706816aba3e25717850c26c9cd0d89d")
      core.md5("abc").must_equal("900150983cd24fb0d6963f7d28e17f72")
      core.sha1("abc").must_equal("a9993e364706816aba3e25717850c26c9cd0d89d")
    end

    # Every vector below is a real ansible-core 2.21.6 run on this host:
    # 2.21 hashes through libxcrypt, which re-encodes a user-supplied salt
    # with crypt's base64 ("mysalt" -> "hZrQ") and clamps rounds instead of
    # rejecting out-of-range ones.
    it "password_hash produces a salted crypt(3) hash of the right scheme" do
      result = core.password_hash("s3cret", "sha512", "salt1234")
      expect(str_starts_with?(result, "$6$rounds=656000$")).must_equal(true)
      # bcrypt is part of the 2.21 backend (it was passlib-only before).
      expect(str_starts_with?(core.password_hash("x", "bcrypt", "abcdefghijklmnopqrstuv"), "$2b$12$"))
        .must_equal(true)
    end

    it "password_hash omits the rounds marker only at exactly 5000" do
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(5000i64))
        .must_equal("$6$hZrQ$BbQdhpRdjnqFDPw4p5v843JM4Oin5nWjLVS6VPOVDpRbNui5p79Eip4Qdnht7WtEkbTE6JEU1sabIxihLQw9u0")
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(10000i64))
        .must_equal("$6$rounds=10000$hZrQ$/caPJpw5Tj89xY2U1yA7CtVdIcI4dUAvUr1ObcI40ZlzgT7Z/eur5OUBN5jM6M9sYG70BY.VqurKBTUF7wECL.")
      core.password_hash("hello", "sha256", "mysalt", rounds: JSON::Any.new(5000i64))
        .must_equal("$5$hZrQ$D1kKBg1ooKs2nIYKWen6hfMT0g5.QINPDEhORfmiVa8")
      core.password_hash("hello", "sha256", "mysalt", rounds: JSON::Any.new(535000i64))
        .must_equal("$5$rounds=535000$hZrQ$FmC/9WaSUo2gDz6P0EwAlh7lqHucptGCb6JFpEqMAk5")
    end

    it "password_hash skips falsy rounds like python truthiness" do
      default = core.password_hash("hello", "sha512", "mysalt")
      default.must_equal("$6$rounds=656000$hZrQ$pHtC7xLocYGK7GZJsMh2WFqgHywV.q6jHM3uHVKbOx9zJzm7QViLInfJ12Ji3j4tIiAhprbEFUW.0DhUaBSAp1")
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(0i64)).must_equal(default)
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(false)).must_equal(default)
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new("")).must_equal(default)
      # rounds=true counts as 1, which libxcrypt clamps up to its floor
      core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(true))
        .must_equal("$6$rounds=1000$hZrQ$VH6SoAIfITskeipS69u62BetwLydNb9B1ssl8uTUdxKrqNUGn0xitf4VcHtC3zb1m.Tw3yCLTQjStTcw5s1/k1")
    end

    it "password_hash rejects non-integer rounds with libxcrypt's binding errors" do
      assert_raises_message(Exception,
        "argument 2: TypeError: 'str' object cannot be interpreted as an integer") do
        core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new("10000"))
      end
      assert_raises_message(Exception,
        "argument 2: TypeError: 'float' object cannot be interpreted as an integer") do
        core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(10000.5))
      end
    end

    it "password_hash lets libxcrypt clamp rounds instead of rejecting them" do
      expect(str_starts_with?(core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(999i64)),
        "$6$rounds=1000$")).must_equal(true)
    end

    # The upper clamp only shows up at rounds >= 1e9, and sha512-crypt's cost is
    # linear in rounds: a real derivation there takes ~4 minutes of one core, which
    # made this ONE test the whole suite's critical path (scripts/minitest_stats.sh
    # ranked it first, far above everything else). Opt in to check it for real.
    it "password_hash clamps rounds above libxcrypt's maximum" do
      skip("set KRIKRI_SLOW_TESTS=1; a 1e9-round sha512-crypt costs ~4 minutes") unless ENV["KRIKRI_SLOW_TESTS"]? == "1"
      expect(str_starts_with?(core.password_hash("hello", "sha512", "mysalt", rounds: JSON::Any.new(1000000000i64)),
        "$6$rounds=999999999$")).must_equal(true)
    end

    it "password_hash's salt_size only sizes the generated salt" do
      # an explicit salt is re-encoded, never truncated
      core.password_hash("hello", "sha512", "mysalt", salt_size: JSON::Any.new(8i64))
        .must_equal(core.password_hash("hello", "sha512", "mysalt"))
      # generated salt length follows salt_size (default-rounds marker
      # is 17 chars: $6$ + rounds=656000 + $ + salt + $ + 86 hash chars)
      core.password_hash("hello", "sha512", salt_size: JSON::Any.new(8i64)).size.must_equal(112)
      core.password_hash("hello", "sha512").size.must_equal(120)
      # md5's own cap is 8; its generated salt defaults to 8, not 16
      core.password_hash("hello", "md5").size.must_equal(34)
      core.password_hash("hello", "md5", salt_size: JSON::Any.new(4i64)).size.must_equal(30)
    end

    it "password_hash validates salt_size type and range, salt length and charset" do
      assert_raises_message(Exception, "salt_size must be an integer") do
        core.password_hash("hello", "sha512", "mysalt", salt_size: JSON::Any.new("x"))
      end
      assert_raises_message(Exception, "invalid salt size supplied (32), expected at most 16") do
        core.password_hash("hello", "sha512", "mysalt", salt_size: JSON::Any.new(32i64))
      end
      assert_raises_message(Exception, "invalid salt size supplied (29), expected at most 16") do
        core.password_hash("hello", "sha512", "longsaltvalue0123456789abcdef")
      end
      assert_raises_message(Exception, "invalid salt size supplied (20), expected at most 8") do
        core.password_hash("hello", "md5", "longsaltvalue0123456")
      end
      assert_raises_message(Exception, "invalid characters in salt") do
        core.password_hash("hello", "sha512", "sal~t")
      end
    end

    it "password_hash is case-sensitive in hashtype and md5 takes no rounds" do
      assert_raises_message(Exception,
        "SHA512 is not in the list of supported passlib algorithms: md5, blowfish, sha256, sha512") do
        core.password_hash("hello", "SHA512", "mysalt")
      end
      # libxcrypt's $1$ gensalt refuses a rounds count entirely
      assert_raises_message(Exception,
        "Failed to generate salt for 'md5_crypt' algorithm: crypt_gensalt failed: unable to generate salt") do
        core.password_hash("hello", "md5", "mysalt", rounds: JSON::Any.new(5000i64))
      end
    end

    it "to_uuid is deterministic (Ansible's own namespace)" do
      core.to_uuid("app1").must_equal(core.to_uuid("app1"))
      core.to_uuid("app1").wont_equal(core.to_uuid("app2"))
    end

    it "b64 round-trips and b64decode discards non-alphabet characters" do
      encoded = core.b64encode("hello there")
      core.b64decode(encoded).must_equal("hello there")
      core.b64decode("!!!").must_equal("")
      core.b64decode("-_-_").must_equal("")
      core.b64decode("YWJj\n").must_equal("abc")
      assert_raises_message(Exception, "Incorrect padding") { core.b64decode("YWJ") }
      assert_raises_message(Exception, "number of data characters (9) cannot be 1 more than a multiple of 4") { core.b64decode("!!!not-base64!!!") }
    end

    it "from_json raises on invalid input" do
      core.from_json(%({"a": 1}))["a"].as_i.must_equal(1)
      assert_raises_message(Exception, "Expecting property name enclosed in double quotes") { core.from_json("{nope}") }
    end

    it "from_json parses JSON nested beyond Crystal's default 512-level cap" do
      # Real ansible parses 513 nested arrays; Crystal's JSON::Parser cap
      # used to fail the parse and PyJson rewrote it as "Expecting value"
      # (issue #3800).
      core = Krikri::VariableSubstitutor::FilterCore
      core.from_json("[" * 513 + "]" * 513).as_a.size.must_equal(1)
      ex = assert_raises(Exception) { core.from_json("[" * 9999 + "]" * 9999) }
      ex.message.to_s.must_include("Nesting of 9999 is too deep")
    end

    it "from_json reports json.loads' error text and position (ansible's own wording)" do
      # Real divergence found benchmarking kameshsampath.minikube: in
      # check mode its `command` result is skipped, so
      # profile_check_result.stdout is empty and the role's
      # `{{ profile_check_result.stdout | from_json }}` set_fact fails.
      # ansible fails it with json.loads' own message, which krikri
      # replaced with a generic invalid-JSON text - the only check-mode
      # output difference in the role. Every case below was verified
      # against CPython 3.13's json.loads (the C scanner, whose escape
      # positions differ from the pure-Python decoder's).
      core = Krikri::VariableSubstitutor::FilterCore
      {
        ""                    => "Expecting value: line 1 column 1 (char 0)",
        "\ufeff{}"            => "Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)",
        " "                   => "Expecting value: line 1 column 2 (char 1)",
        "{"                   => "Expecting property name enclosed in double quotes: line 1 column 2 (char 1)",
        "[1"                  => "Expecting ',' delimiter: line 1 column 3 (char 2)",
        "{}x"                 => "Extra data: line 1 column 3 (char 2)",
        %({"a":1,})           => "Illegal trailing comma before end of object: line 1 column 7 (char 6)",
        "[1,]"                => "Illegal trailing comma before end of array: line 1 column 3 (char 2)",
        %("abc)               => "Unterminated string starting at: line 1 column 1 (char 0)",
        %({"a" 1})            => "Expecting ':' delimiter: line 1 column 6 (char 5)",
        "[1 2]"               => "Expecting ',' delimiter: line 1 column 4 (char 3)",
        %({"a": tru})         => "Expecting value: line 1 column 7 (char 6)",
        %("a\\qb")            => "Invalid \\escape: line 1 column 3 (char 2)",
        %("\\u12")            => "Invalid \\uXXXX escape: line 1 column 3 (char 2)",
        %("\\u0041)           => "Invalid \\uXXXX escape: line 1 column 3 (char 2)",
        %("\\ud83d\\ude0)     => "Invalid \\uXXXX escape: line 1 column 9 (char 8)",
        "01"                  => "Extra data: line 1 column 2 (char 1)",
        %({"a": -, "b": 1e2}) => "Expecting value: line 1 column 7 (char 6)",
        "\n\n{"               => "Expecting property name enclosed in double quotes: line 3 column 2 (char 3)",
        %({\n"a" 1})          => "Expecting ':' delimiter: line 2 column 5 (char 6)",
      }.each do |text, expected|
        ex = assert_raises(Exception) { core.from_json(text) }
        ex.message.must_equal(expected)
      end
    end

    it "from_json refuses lone-surrogate escapes the way ansible's decoder does" do
      # Crystal's JSON parser fails its own "Unterminated UTF-16 sequence"
      # on a `\ud800` escape, which used to fall into PyJson's scan-clean
      # "Expecting value" fallback; real ansible's scanner ACCEPTS the
      # escape and its profile decoder refuses the decoded string with the
      # UTF-8 wording (issue #3801, live-verified vs 2.21.6). Every case
      # below was checked against CPython 3.13's json.loads plus the
      # decoder's encode check, in ansible's stage order: the scanner's
      # syntax errors first, then the refusal (which beats "Extra data",
      # checked only after the decoder stage), then trailing data.
      core = Krikri::VariableSubstitutor::FilterCore
      prefix = "Refusing to deserialize an invalid UTF8 string value: "
      {
        %q("\ud800")          => "#{prefix}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed",
        %q({"a": "x\ud800y"}) => "#{prefix}'utf-8' codec can't encode character '\\ud800' in position 1: surrogates not allowed",
        %q(["\ud800\ud801"])  => "#{prefix}'utf-8' codec can't encode characters in position 0-1: surrogates not allowed",
        %q({"\ud800": 1})     => "#{prefix}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed",
        %q("\udc00")          => "#{prefix}'utf-8' codec can't encode character '\\udc00' in position 0: surrogates not allowed",
        %q("\ud800\u0041")    => "#{prefix}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed",
        # A syntax error inside the first value beats the refusal, and a
        # surrogate in the trailing data after it never decodes at all.
        %q({"a": "\ud800", }) => "Illegal trailing comma before end of object: line 1 column 15 (char 14)",
        %q{123 "\ud800"}      => "Extra data: line 1 column 5 (char 4)",
      }.each do |text, expected|
        ex = assert_raises(Exception) { core.from_json(text) }
        ex.message.must_equal(expected)
      end
      # The refusal beats "Extra data" when the surrogate IS in the first
      # value: ansible's decoder checks encodability inside raw_decode,
      # before decode() notices the trailing data.
      ex = assert_raises(Exception) { core.from_json(%q("\ud800" xyz)) }
      ex.message.must_equal("#{prefix}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed")
      # A valid surrogate pair parses to the combined code point.
      core.from_json(%q("\ud83d\ude00")).as_s.must_equal("\u{1F600}")
    end

    it "from_json refuses raw invalid-UTF-8 bytes the way ansible's decoder does" do
      # The escape side (#3801) fails Crystal's parse, but RAW invalid-UTF-8
      # bytes - and the surrogateescape twins a DataLoader-style decode
      # (the file lookup) parks them as - scan through any JSON parser, so
      # the refusal has to run on the SUCCESS path: real ansible's scanner
      # accepts them and its profile decoder refuses the lone surrogates
      # CPython's surrogateescape decode stands them as (issue #3853,
      # live-verified vs 2.21.6: `lookup('file', ...)` over a `"\xff"`
      # file fails `| from_json` with exactly this wording).
      core = Krikri::VariableSubstitutor::FilterCore
      prefix = "Refusing to deserialize an invalid UTF8 string value: "
      # A raw invalid byte inside the string literal: CPython's
      # surrogateescape decode stands it as the lone surrogate U+DCFF.
      ex = assert_raises(Exception) { core.from_json(String.new(Bytes[0x22, 0xFF, 0x22])) }
      ex.message.must_equal("#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
      # The twin the engine's decode parks for that byte - the character
      # the file lookup's result actually carries into from_json.
      ex = assert_raises(Exception) { core.from_json("\"\u{F7FF}\"") }
      ex.message.must_equal("#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
      # A valid character before it counts once (decoded characters).
      ex = assert_raises(Exception) do
        core.from_json(String.new(Bytes[0x22, 0xC3, 0xA9, 0xFF, 0x22]))
      end
      ex.message.must_equal("#{prefix}'utf-8' codec can't encode character '\\udcff' in position 1: surrogates not allowed")
      # UTF-8-encoded surrogates (ED A0 80) are three invalid bytes to
      # CPython's decoder - a run of three.
      ex = assert_raises(Exception) do
        core.from_json(String.new(Bytes[0x22, 0xED, 0xA0, 0x80, 0x22]))
      end
      ex.message.must_equal("#{prefix}'utf-8' codec can't encode characters in position 0-2: surrogates not allowed")
      # A private-use character OUTSIDE the twin range is a plain
      # character: real ansible parses it without a refusal.
      core.from_json("\"\u{F700}\"").as_s.must_equal("\u{F700}")
      core.from_json("\"\u{F800}\"").as_s.must_equal("\u{F800}")
    end

    it "from_yaml passes non-string values through unchanged (Ansible behavior)" do
      list_value = JSON.parse("[1,2]")
      core.from_yaml(list_value).must_equal(list_value)
      str_value = JSON.parse("\"a: 1\\nb: 2\"")
      result = core.from_yaml(str_value)
      result["b"].as_i.must_equal(2)
      # Real reports PyYAML's MarkedYAMLError text, marks included
      # (issue #2773), not a generic "invalid YAML" label.
      assert_raises_message(Exception, "while scanning a directive") { core.from_yaml(JSON.parse("\"%nope: [\"")) }
    end

    it "from_yaml/from_yaml_all return a marked bigint untouched" do
      bigint = JSON::Any.new(Krikri.bigint_sentinel("999999999999999999999999"))
      core.from_yaml(bigint).must_equal(bigint)
      core.from_yaml_all(bigint).must_equal(bigint)
      # A plain string is still parsed as a document stream.
      result = core.from_yaml_all(JSON::Any.new("a: 1\n---\nb: 2\n"))
      result.as_a.size.must_equal(2)
    end

    it "to_json uses Python json.dumps separators" do
      value = JSON.parse(%({"a": 1, "b": [1, 2]}))
      core.to_json(value).must_equal(%({"a": 1, "b": [1, 2]}))
    end

    # issue #3844: an ingress-escaped NUL dict key must round-trip through
    # to_json as the original character - json.dumps writes it as the
    # \u0000 escape - and never leak the \uE000\uE000N token. The restored
    # bytes (NUL + "i:123") are exactly a KEY_MARKER-marked int key's
    # spelling, so the marker check must run on the still-escaped original:
    # a marked key still stringifies, a user key still restores.
    it "to_json restores user-marker tokens in NUL dict keys" do
      key = Krikri.escape_user_markers("\u{0}i:123")
      value = JSON::Any.new({key => JSON::Any.new("present")})
      core.to_json(value).must_equal("{\"\\u0000i:123\": \"present\"}")
      core.to_json(value, nil, false, false).must_equal("{\"\\u0000i:123\": \"present\"}")
    end

    it "to_json sorts a restored NUL key by its original text" do
      key = Krikri.escape_user_markers("\u{0}i:123")
      value = JSON::Any.new({key => JSON::Any.new("present"), "plain" => JSON::Any.new("val")})
      core.to_json(value, nil, true).must_equal("{\"\\u0000i:123\": \"present\", \"plain\": \"val\"}")
    end

    it "to_json still stringifies KEY_MARKER-marked keys" do
      value = JSON::Any.new({"#{Krikri::KEY_MARKER}i:123" => JSON::Any.new("intkey")})
      core.to_json(value).must_equal("{\"123\": \"intkey\"}")
    end

    it "to_nice_json sorts keys by default" do
      value = JSON.parse(%({"b": 1, "a": {"d": 2, "c": 3}}))
      result = core.to_nice_json(value)
      first_a = result.index("\"a\"")
      first_b = result.index("\"b\"")
      first_a.wont_be_nil
      first_b.wont_be_nil
      first_a.must_equal(first_a) # nil-guard: both indexes must exist
      expect((first_a.as(Int32)) < (first_b.as(Int32))).must_equal(true)
    end

    it "to_yaml sorts keys and strips the leading document marker" do
      value = JSON.parse(%({"b": 1, "a": 2}))
      yaml_text = core.to_yaml(value)
      expect(str_starts_with?(yaml_text, "---")).must_equal(false)
      first_a = yaml_text.index("a: 2")
      first_b = yaml_text.index("b: 1")
      first_a.wont_be_nil
      first_b.wont_be_nil
      first_a.must_equal(first_a) # nil-guard: both indexes must exist
      expect((first_a.as(Int32)) < (first_b.as(Int32))).must_equal(true)
    end
  end

  describe "family 3: set operations" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    private def a
      JSON.parse(%([1, 2, 3]))
    end

    private def b
      JSON.parse(%([3, 4]))
    end

    private def list
      JSON.parse(%([{"n": 1}, {"n": 2}]))
    end

    it "union dedupes across and within both lists, first-seen order" do
      core.union(a.as_a, b.as_a).map(&.as_i).must_equal([1, 2, 3, 4])
      core.union(a.as_a, a.as_a).map(&.as_i).must_equal([1, 2, 3])
    end

    it "intersect takes value-side order, deduplicated" do
      core.intersect(a.as_a, b.as_a).map(&.as_i).must_equal([3])
      core.intersect(JSON.parse(%([2, 2, 3])).as_a, JSON.parse(%([2, 3])).as_a).map(&.as_i).must_equal([2, 3])
    end

    it "difference removes other's elements from value" do
      core.difference(a.as_a, b.as_a).map(&.as_i).must_equal([1, 2])
      core.difference(b.as_a, a.as_a).map(&.as_i).must_equal([4])
    end

    it "symmetric_difference is elements in exactly one list" do
      core.symmetric_difference(a.as_a, b.as_a).map(&.as_i).must_equal([1, 2, 4])
    end

    it "set ops compare nested structures structurally" do
      other = JSON.parse(%([{"n": 1}]))
      core.intersect(list.as_a, other.as_a).map(&.to_json).must_equal([JSON.parse(%({"n": 1})).to_json])
      core.difference(list.as_a, other.as_a).map(&.to_json).must_equal([JSON.parse(%({"n": 2})).to_json])
    end

    it "words non-iterable set operands like real's set-filter fallbacks" do
      int = JSON.parse("5")
      assert_raises_message(Exception, "'int' object is not iterable") do
        core.set_operand_items(int, true)
      end
      assert_raises_message(Exception, "argument of type 'int' is not iterable") do
        core.set_operand_items(int, false)
      end
    end

    it "words union operand TypeError from Python's a + b over both sides" do
      int = JSON.parse("5")
      float = JSON.parse("5.0")
      str = JSON.parse(%("x"))
      none = JSON.parse("null")
      list = JSON.parse("[1]")
      dict = JSON.parse(%({"a": 1}))

      assert_raises_message(Exception, "'int' object is not iterable") do
        core.union_operand_items(int, int)
      end
      assert_raises_message(Exception, "'float' object is not iterable") do
        core.union_operand_items(float, int)
      end
      assert_raises_message(Exception, "'NotImplementedType' object is not iterable") do
        core.union_operand_items(int, list)
      end
      assert_raises_message(Exception, %(can only concatenate str (not "int") to str)) do
        core.union_operand_items(str, int)
      end
      assert_raises_message(Exception, "unsupported operand type(s) for +: 'NoneType' and 'int'") do
        core.union_operand_items(none, int)
      end
      assert_raises_message(Exception, "unsupported operand type(s) for +: 'NoneType' and '_AnsibleLazyTemplateList'") do
        core.union_operand_items(none, list)
      end
      assert_raises_message(Exception, %(can only concatenate list (not "int") to list)) do
        core.union_operand_items(list, int)
      end
      assert_raises_message(Exception, "unsupported operand type(s) for +: '_AnsibleLazyTemplateDict' and 'int'") do
        core.union_operand_items(dict, int)
      end
      assert_raises_message(Exception, "unsupported operand type(s) for +: 'int' and '_AnsibleLazyTemplateDict'") do
        core.union_operand_items(int, dict)
      end
      assert_raises_message(Exception, "unsupported operand type(s) for +: '_AnsibleTaggedInt' and '_AnsibleTaggedStr'") do
        core.union_operand_items(int, str, true, true)
      end
    end

    it "names tagged set operands with their datatag class (issue #3895)" do
      int = JSON.parse("5")
      float = JSON.parse("1.5")
      assert_raises_message(Exception, "'_AnsibleTaggedInt' object is not iterable") do
        core.set_operand_items(int, true, true)
      end
      assert_raises_message(Exception, "argument of type '_AnsibleTaggedInt' is not iterable") do
        core.set_operand_items(int, false, true)
      end
      assert_raises_message(Exception, "'_AnsibleTaggedFloat' object is not iterable") do
        core.set_operand_items(float, true, true)
      end
      assert_raises_message(Exception, %(can only concatenate list (not "_AnsibleTaggedInt") to list)) do
        core.union_operand_items(JSON.parse("[1]"), int, false, true)
      end
    end

    it "set ops use Python equality for bool, int and float" do
      bools = JSON.parse(%([true])).as_a
      ints = JSON.parse(%([1])).as_a
      floats = JSON.parse(%([1.0])).as_a
      core.union(bools, ints).map(&.raw).must_equal([true])
      core.union(ints, bools).map(&.raw).must_equal([1])
      core.union(ints, floats).map(&.raw).must_equal([1])
      core.intersect(ints, bools).map(&.raw).must_equal([1])
      core.intersect(bools, floats).map(&.raw).must_equal([true])
      core.difference(ints, bools).must_equal([] of JSON::Any)
      core.symmetric_difference(bools, ints).must_equal([] of JSON::Any)
      core.symmetric_difference(bools, JSON.parse(%([false, 2])).as_a).map(&.raw).must_equal([true, false, 2])
    end

    it "set filters treat a dict operand as its keys" do
      packages = JSON.parse(%({"podman": ["5.0"], "podman-plugins": ["5.0"]}))
      core.to_set_items(packages).map(&.as_s).must_equal(["podman", "podman-plugins"])
      core.difference(core.to_set_items(a), core.to_set_items(packages)).map(&.raw).must_equal([1, 2, 3])
      core.difference(core.to_set_items(packages), core.to_set_items(b)).map(&.as_s).must_equal(["podman", "podman-plugins"])
      core.intersect(core.to_set_items(a), core.to_set_items(packages)).must_equal([] of JSON::Any)
      core.union(core.to_set_items(packages), core.to_set_items(b)).map(&.raw).must_equal(["podman", "podman-plugins", 3, 4])
      core.symmetric_difference(core.to_set_items(packages), core.to_set_items(b)).map(&.raw)
        .must_equal(["podman", "podman-plugins", 3, 4])
    end
  end

  describe "family 4: byte formatting" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    # ansible-core 2.21.6's formatters.bytes_to_human: always two
    # decimals, isbits only swaps the suffix, and unit forces a 1024 power
    # (a two-letter unit never matches real's single-character compare and
    # falls through to Bytes). Issue #2725.
    it "human_readable always formats two decimals, Bytes included" do
      core.format_human_readable(1_i64, false).must_equal("1.00 Bytes")
      core.format_human_readable(100_i64, false).must_equal("100.00 Bytes")
      core.format_human_readable(0_i64, false).must_equal("0.00 Bytes")
      core.format_human_readable(-1024_i64, false).must_equal("-1024.00 Bytes")
      core.format_human_readable(1024_i64, false).must_equal("1.00 KB")
      core.format_human_readable(1_i64 * 1024 * 1024 * 1024, false).must_equal("1.00 GB")
      core.format_human_readable(1536_i64, false).must_equal("1.50 KB")
      core.format_human_readable(1.5, false).must_equal("1.50 Bytes")
    end

    it "human_readable isbits only changes the suffix" do
      core.format_human_readable(1_i64, true).must_equal("1.00 bits")
      core.format_human_readable(1024_i64, true).must_equal("1.00 Kb")
    end

    it "human_readable unit= forces the 1024 power" do
      core.format_human_readable(1024_i64, false, "M").must_equal("0.00 MB")
      core.format_human_readable(100_i64, false, "K").must_equal("0.10 KB")
      core.format_human_readable(1024_i64, false, "MB").must_equal("1024.00 Bytes")
    end

    it "human_to_bytes keys the unit off its first letter and returns an int" do
      core.human_to_bytes("1").as_i64.must_equal(1)
      core.human_to_bytes("1K").as_i64.must_equal(1024)
      core.human_to_bytes("12M ").as_i64.must_equal(12582912)
      core.human_to_bytes("10GB").as_i64.must_equal(10_i64 * 1024 ** 3)
      core.human_to_bytes("1.5 MB").as_i64.must_equal(1572864)
      core.human_to_bytes("1KB").as_i64.must_equal(1024)
      core.human_to_bytes("12Megabyte").as_i64.must_equal(12582912)
      core.human_to_bytes("1.15", "G").as_i64.must_equal(1234803098)
      core.human_to_bytes("1Mb", nil, true).as_i64.must_equal(1048576)
      core.human_to_bytes("12b", nil, true).as_i64.must_equal(12)
    end

    it "human_to_bytes rounds like Python's round()" do
      core.human_to_bytes("0.5").as_i64.must_equal(0)
      core.human_to_bytes("1.5").as_i64.must_equal(2)
      core.human_to_bytes("2.5").as_i64.must_equal(2)
    end

    it "human_to_bytes raises the formatters ValueError text" do
      assert_raises_message(ArgumentError, "human_to_bytes() can't interpret following string: abc") do
        core.human_to_bytes("abc")
      end
      assert_raises_message(ArgumentError, "The suffix must be one of Y, Z, E, P, T, G, M, K, B") do
        core.human_to_bytes("12X")
      end
      assert_raises_message(ArgumentError, "Value is not a valid string (expect B or byte)") do
        core.human_to_bytes("12 bytes")
      end
      assert_raises_message(ArgumentError, "Value is not a valid string (expect MB or M)") do
        core.human_to_bytes("12Mb")
      end
      assert_raises_message(ArgumentError, "string index out of range") do
        core.human_to_bytes("1", "")
      end
    end

    it "human_to_bytes is the inverse of human_readable" do
      core.human_to_bytes(core.format_human_readable(1536_i64, false)).as_i64.must_equal(1536)
    end
  end

  describe "log and pow big integers" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    # CPython's math.log keeps full int precision (loghelper's _PyLong_Frexp),
    # while math.pow converts through float() and raises OverflowError once the
    # int passes the double rounding midpoint. Real 2.21.6 renders
    # (10 ** 400) | log as 921.0340371976182 and fails pow with
    # "int too large to convert to float" (issue #3768).
    it "log handles big integers wider than Float64" do
      huge = JSON::Any.new(Krikri.bigint_sentinel((BigInt.new(10) ** 400).to_s))
      core.log(huge).must_equal(921.0340371976182)
      core.log(huge, JSON::Any.new(10_i64)).must_equal(400.0)
    end

    # _PyLong_Frexp rounds the mantissa to nearest-even, so truncating the low
    # bits drifts one ulp (issue #3896). Real 2.21.6 renders these exact values.
    it "rounds the big integer log mantissa to nearest like _PyLong_Frexp" do
      value = (BigInt.new(2) ** 1329) - 1
      number = JSON::Any.new(Krikri.bigint_sentinel(value.to_s))
      core.log(number).must_equal(921.1926029641673)
      core.log(number, JSON::Any.new(10_i64)).must_equal(400.06886423743106)
    end

    it "pow rejects big integers wider than Float64 with CPython's OverflowError text" do
      huge = JSON::Any.new(Krikri.bigint_sentinel((BigInt.new(10) ** 400).to_s))
      assert_raises_message(Exception, "int too large to convert to float") do
        core.pow(huge, JSON::Any.new(2_i64))
      end
      assert_raises_message(Exception, "int too large to convert to float") do
        core.pow(JSON::Any.new(2_i64), huge)
      end
    end
  end

  describe "combine" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    # philnewm.gnome builds its system-wide dconf defaults with
    # `[per-extension dconf dicts] | combine` and templates `| dictsort`
    # over the fact. Ansible flattens the piped list one level, so the
    # list of dicts merges into ONE mapping (issue #2516).
    it "merges a piped LIST of dicts into one mapping" do
      terms = [JSON.parse(%([{"a": 1, "b": [1, 2]}, {"b": [3], "c": 3}]))]
      core.combine(terms, false, "replace")
        .must_equal(JSON.parse(%({"a": 1, "b": [3], "c": 3})))
    end

    it "flattens a list positional argument the same way" do
      terms = [JSON.parse(%({"a": 1})), JSON.parse(%([{"b": 2}, {"c": 3}]))]
      core.combine(terms, false, "replace")
        .must_equal(JSON.parse(%({"a": 1, "b": 2, "c": 3})))
    end

    it "returns an empty mapping when every term flattens away" do
      core.combine([JSON.parse("[]")], false, "replace").must_equal(JSON.parse("{}"))
      core.combine([JSON.parse("null")], false, "replace").must_equal(JSON.parse("{}"))
      # Ansible's flatten() also drops the string spellings of null.
      core.combine([JSON.parse(%([null, "None", "null"]))], false, "replace")
        .must_equal(JSON.parse("{}"))
    end

    it "returns the single surviving term untouched" do
      terms = [JSON.parse(%([null, {"a": 1}]))]
      core.combine(terms, false, "replace").must_equal(JSON.parse(%({"a": 1})))
    end

    it "still deep-merges with recursive=True across a piped list" do
      terms = [JSON.parse(%([{"nest": {"x": 1}}])), JSON.parse(%({"nest": {"y": 2}}))]
      core.combine(terms, true, "replace").must_equal(JSON.parse(%({"nest": {"x": 1, "y": 2}})))
    end
  end

  # issue #3769: ansible templates task arguments into lazy containers, so
  # pow/log on a list or dict name that lazy class in the TypeError rather
  # than the plain Python collection type.
  describe "real_number container type names" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    it "names the lazy container for list and dict operands" do
      list = JSON.parse("[2]")
      dict = JSON.parse(%({"a": 1}))
      ex = assert_raises(Exception) { core.pow(list, JSON::Any.new(2_i64)) }
      ex.message.must_equal("pow() can only be used on numbers: must be real number, not _AnsibleLazyTemplateList")
      ex = assert_raises(Exception) { core.pow(dict, JSON::Any.new(2_i64)) }
      ex.message.must_equal("pow() can only be used on numbers: must be real number, not _AnsibleLazyTemplateDict")
      ex = assert_raises(Exception) { core.log(list) }
      ex.message.must_equal("log() can only be used on numbers: must be real number, not _AnsibleLazyTemplateList")
      ex = assert_raises(Exception) { core.log(dict) }
      ex.message.must_equal("log() can only be used on numbers: must be real number, not _AnsibleLazyTemplateDict")
    end
  end

  # issue #3684: CPython's urllib.parse calls _check_bracketed_host on a
  # bracketed host, so [abc], an IPv4 literal in brackets and a malformed
  # IPvFuture literal all raise instead of yielding a hostname.
  describe "urlsplit bracketed host validation" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    it "rejects a bracketed host that is not an IPv4 or IPv6 address" do
      ["abc", ""].each do |host|
        ex = assert_raises(ArgumentError) { core.urlsplit("http://[#{host}]/") }
        ex.message.must_equal("'#{host}' does not appear to be an IPv4 or IPv6 address")
      end
    end

    it "rejects an IPv4 address in brackets" do
      ex = assert_raises(ArgumentError) { core.urlsplit("http://[127.0.0.1]/") }
      ex.message.must_equal("An IPv4 address cannot be in brackets")
    end

    it "rejects a malformed IPvFuture literal" do
      ["v1", "vG.abc", "v1."].each do |host|
        ex = assert_raises(ArgumentError) { core.urlsplit("http://[#{host}]/") }
        ex.message.must_equal("IPvFuture address is invalid")
      end
    end

    it "accepts a valid IPv6 or IPvFuture bracketed host" do
      core.urlsplit("http://[::1]/")["hostname"].as_s.must_equal("::1")
      core.urlsplit("http://[::ffff:1.2.3.4]/")["hostname"].as_s.must_equal("::ffff:1.2.3.4")
      core.urlsplit("http://[fe80::1%25en0]/")["hostname"].as_s.must_equal("fe80::1%25en0")
      core.urlsplit("http://[v1.abc]/")["hostname"].as_s.must_equal("v1.abc")
    end

    it "reports a stray bracket inside the host as a host error" do
      ex = assert_raises(ArgumentError) { core.urlsplit("http://[a[b]/") }
      ex.message.must_equal("'a[b' does not appear to be an IPv4 or IPv6 address")
    end

    it "validates the host after stripping userinfo even when brackets are in userinfo" do
      ex = assert_raises(ArgumentError) { core.urlsplit("http://[v1.@]/") }
      ex.message.must_equal("']' does not appear to be an IPv4 or IPv6 address")
    end

    it "quotes bracketed host errors with Python repr" do
      ex = assert_raises(ArgumentError) { core.urlsplit("http://[it's]/") }
      ex.message.must_equal("\"it's\" does not appear to be an IPv4 or IPv6 address")
      ex = assert_raises(ArgumentError) { core.urlsplit("http://[a\\b]/") }
      ex.message.must_equal("'a\\\\b' does not appear to be an IPv4 or IPv6 address")
    end
  end

  describe "rekey_on_member" do
    private def core
      Krikri::VariableSubstitutor::FilterCore
    end

    it "raises unhashable type for a list member key" do
      ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::RekeyOnMemberError) do
        core.rekey_on_member(JSON.parse(%([{"k": [1]}])), "k")
      end
      ex.message.must_equal("unhashable type: '_AnsibleLazyTemplateList'")
    end

    it "raises unhashable type for a dict member key" do
      ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::RekeyOnMemberError) do
        core.rekey_on_member(JSON.parse(%([{"k": {"x": 1}}])), "k")
      end
      ex.message.must_equal("unhashable type: '_AnsibleLazyTemplateDict'")
    end

    it "reports bool and int member keys as a duplicate" do
      ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::RekeyOnMemberError) do
        core.rekey_on_member(JSON.parse(%([{"k": true}, {"k": 1}])), "k")
      end
      ex.message.must_equal("Key 1 is not unique, cannot convert to dict.")
    end

    it "reports bool and integral float member keys as a duplicate" do
      ex = assert_raises(Krikri::VariableSubstitutor::FilterCore::RekeyOnMemberError) do
        core.rekey_on_member(JSON.parse(%([{"k": true}, {"k": 1.0}])), "k")
      end
      ex.message.must_equal("Key 1.0 is not unique, cannot convert to dict.")
    end

    it "keeps the first member key type when overwriting an equal bool/int key" do
      result = core.rekey_on_member(
        JSON.parse(%([{"k": true, "v": 1}, {"k": 1, "v": 2}])), "k", "overwrite").as_h
      result.keys.must_equal(["\u0000b:true"])
      result["\u0000b:true"].as_h["v"].as_i.must_equal(2)
    end
  end
end
