require "../minitest_helper"
require "../../src/krikri/bigint_json"

# The bigint-aware plugin-output parse (Krikri::BigJson, issue #364): an
# integer wider than Int64 in a module's JSON wire result used to raise
# "Invalid Int64" out of plain JSON.parse; the helper stores it as the
# BIGINT_SENTINEL_PREFIX-marked decimal string instead, so every renderer
# taught about the marker prints it back as bare unquoted digits - the
# text Ansible's Python ints produce.
describe "Krikri::BigJson" do
  it "parses a huge positive integer into the marked string" do
    digits = "23800965703753858131193085529022479458634183690853911634056306445954070220687950718656"
    parsed = Krikri::BigJson.parse(%({"m": #{digits}}))
    parsed["m"].as_s.must_equal(Krikri.bigint_sentinel(digits))
  end

  it "parses a huge negative integer with its sign kept" do
    digits = "-170141183460469231731687303715884105728"
    parsed = Krikri::BigJson.parse(%({"m": #{digits}}))
    parsed["m"].as_s.must_equal(Krikri.bigint_sentinel(digits))
  end

  it "keeps the Int64 boundary values as real Int64s" do
    parsed = Krikri::BigJson.parse(%({"max": 9223372036854775807, "min": -9223372036854775808}))
    parsed["max"].as_i64.must_equal(9223372036854775807_i64)
    parsed["min"].as_i64.must_equal(-9223372036854775808_i64)
  end

  it "turns the first integer beyond Int64 into the marked string" do
    parsed = Krikri::BigJson.parse(%({"over": 9223372036854775808}))
    parsed["over"].as_s.must_equal(Krikri.bigint_sentinel("9223372036854775808"))
  end

  it "leaves the digits of a STRING untouched" do
    digits = "23800965703753858131193085529022479458634183690853911634056306445954070220687950718656"
    parsed = Krikri::BigJson.parse(%({"s": "#{digits}", "k": {"#{digits}": [ "#{digits}" ]}}))
    parsed["s"].as_s.must_equal(digits)
    parsed["k"].as_h[digits].as_a[0].as_s.must_equal(digits)
  end

  it "parses floats as floats" do
    parsed = Krikri::BigJson.parse(%({"f": 1.5, "e": 1e300}))
    parsed["f"].as_f.must_equal(1.5)
    parsed["e"].as_f.must_equal(1e300)
  end

  it "parses nested arrays and objects whole" do
    parsed = Krikri::BigJson.parse(%({"a": [1, [2, {"b": null}]], "o": {"x": {"y": true}}, "z": []}))
    parsed["a"].as_a[1].as_a[1].as_h["b"].raw.must_be_nil
    parsed["o"].as_h["x"].as_h["y"].as_bool.must_equal(true)
    parsed["z"].as_a.must_equal([] of JSON::Any)
  end

  it "matches JSON.parse on ordinary documents" do
    text = %({"changed": false, "rc": 0, "msg": "ok", "list": [1, 2.5, "x", null, true]})
    Krikri::BigJson.parse(text).to_json.must_equal(JSON.parse(text).to_json)
  end

  it "rejects trailing garbage like JSON.parse does" do
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"a": 1} trailing)) }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse("") }
  end

  it "parses JSON nested beyond Crystal's default 512-level cap" do
    # Python's json.loads accepts deeply nested documents (up to 9998),
    # and ansible's from_json translation must not rewrite a valid document
    # as a JSON syntax error (issue #3800).
    parsed = Krikri::BigJson.parse("[" * 513 + "]" * 513)
    parsed.as_a.size.must_equal(1)
    ex = assert_raises(Krikri::BigJson::NestingTooDeepError) do
      Krikri::BigJson.parse("[" * 9999 + "]" * 9999)
    end
    ex.message.to_s.must_include("Nesting of 9999 is too deep")
  end

  it "consumes a fraction-plus-exponent tail as ONE float token" do
    # The exponent digits after a fraction used to be re-scanned by the
    # main loop as a fresh number token, wrapping a long exponent into a
    # sentinel-quoted string and corrupting the document into invalid
    # JSON; now the whole tail is consumed in one go, and an overflowing
    # exponent yields infinity as Python's json.loads does.
    Krikri::BigJson.parse(%({"f": 1.5e12345678901234567890}))["f"].as_f.must_equal(Float64::INFINITY)
    Krikri::BigJson.parse(%({"f": 1.5e400}))["f"].as_f.must_equal(Float64::INFINITY)
    parsed = Krikri::BigJson.parse(%({"f": 1.5e10, "g": 2.5e-7, "h": 1e300}))
    parsed["f"].as_f.must_equal(1.5e10)
    parsed["g"].as_f.must_equal(2.5e-7)
    parsed["h"].as_f.must_equal(1e300)
  end

  it "parses out-of-range floats as infinity and signed zero like Python" do
    parsed = Krikri::BigJson.parse(%({"big": 1e999999, "neg": -1e999999, "tiny": 1e-999999, "ntiny": -1e-999999}))
    parsed["big"].as_f.must_equal(Float64::INFINITY)
    parsed["neg"].as_f.must_equal(-Float64::INFINITY)
    parsed["tiny"].as_f.must_equal(0.0)
    parsed["ntiny"].as_f.to_s.must_equal("-0.0")
    # The edge between normal span, subnormal range and rounding to zero.
    edges = Krikri::BigJson.parse(%({"over": 1.7976931348623159e308, "ok": 1.7976931348623157e308, "min": 5e-324, "zero": 1e-324}))
    edges["over"].as_f.must_equal(Float64::INFINITY)
    edges["ok"].as_f.must_equal(1.7976931348623157e308)
    edges["min"].as_f.must_equal(5e-324)
    edges["zero"].as_f.must_equal(0.0)
  end

  it "still rejects malformed float tokens" do
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"f": 1e})) }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"f": 01e999999})) }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"f": 1.e999999})) }
  end

  it "rejects a bare minus with no digits the way json.loads does" do
    # A lone `-` starts no JSON number; the rewrite scan - triggered here
    # by the exponent hint `1e2` and by the wide int - used to wrap it
    # into a bigint sentinel string, so the document parsed where
    # CPython's scanner refuses it with "Expecting value" (issue #3802).
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"a": -, "b": 1e2})) }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"a": -, "b": 9223372036854775808})) }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse("-") }
    assert_raises(JSON::ParseException) { Krikri::BigJson.parse(%({"a": -})) }
    # The minus passes through, but a wide int elsewhere in the same
    # document still gets its sentinel.
    parsed = Krikri::BigJson.parse(%({"a": 9223372036854775808, "b": 1e2}))
    parsed["a"].as_s.must_equal(Krikri.bigint_sentinel("9223372036854775808"))
    parsed["b"].as_f.must_equal(100.0)
  end

  it "orders a wide integer against a float exactly" do
    modulus = "23688257652569231524904892537921609541236628215987918620647196265444254471219156591869830489816504690519050309738252706082906790370102917250013129807758266102036883360127166136832204551631104600018667512152866155447082040452828229084282082666887141431193046290573892051314225817230079732316580520281882349855927157561531766920329152776188412700104203560881623485424031595287444870709234449503813475884970204145019343410169951496067118683377577690877581826204994621521701045839752511443311726408982371278248533694344325362281793968655068114590705165735570867322661989881649035151803040759774533128975731350221690748159"
    # Converting these digits to Float64 raises "Invalid Float64"; the
    # comparison must not, and must match Python's exact int/float
    # ordering (live-verified: `m >= 1.5` True, `1.5 >= m` False).
    Krikri::BigJson.bigint_cmp_float(modulus, 1.5).must_equal(1)
    Krikri::BigJson.bigint_cmp_float(modulus, 1e300).must_equal(1)
    Krikri::BigJson.bigint_cmp_float(modulus, -1e300).must_equal(1)
    Krikri::BigJson.bigint_cmp_float("-" + modulus, 1.5).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float("-" + modulus, -1e300).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float("-" + modulus, 0.0).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float(modulus, 0.0).must_equal(1)
    Krikri::BigJson.bigint_cmp_float("0", 0.0).must_equal(0)
    # In-range values compare exactly - no Float64 rounding.
    Krikri::BigJson.bigint_cmp_float("9007199254740993", 9007199254740992.0).must_equal(1)
    Krikri::BigJson.bigint_cmp_float("9007199254740992", 9007199254740992.0).must_equal(0)
    Krikri::BigJson.bigint_cmp_float("18446744073709551615", 1.8446744073709552e19).must_equal(-1)
    # 2^100 is exactly representable as a float; +-1 around it is not.
    Krikri::BigJson.bigint_cmp_float("1267650600228229401496703205377", 2.0**100).must_equal(1)
    Krikri::BigJson.bigint_cmp_float("1267650600228229401496703205376", 2.0**100).must_equal(0)
    Krikri::BigJson.bigint_cmp_float("1267650600228229401496703205375", 2.0**100).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float("1", 1.0).must_equal(0)
    Krikri::BigJson.bigint_cmp_float("2", 1.5).must_equal(1)
    Krikri::BigJson.bigint_cmp_float("1", 1.5).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float("1", Float64::INFINITY).must_equal(-1)
    Krikri::BigJson.bigint_cmp_float("1", -Float64::INFINITY).must_equal(1)
  end

  it "compares marked values exactly and by magnitude" do
    big = Krikri.bigint_sentinel("100000000000000000000000000000000")
    bigger = Krikri.bigint_sentinel("100000000000000000000000000000001")
    negative = Krikri.bigint_sentinel("-100000000000000000000000000000000")
    big_digits = "100000000000000000000000000000000"
    bigger_digits = "100000000000000000000000000000001"
    negative_digits = "-100000000000000000000000000000000"
    Krikri.bigint_digits(big).must_equal(big_digits)
    Krikri.bigint_digits(bigger).must_equal(bigger_digits)
    Krikri.bigint_digits(negative).must_equal(negative_digits)
    Krikri.bigint_cmp(big_digits, big_digits).must_equal(0)
    Krikri.bigint_cmp(bigger_digits, big_digits).must_equal(1)
    Krikri.bigint_cmp(big_digits, bigger_digits).must_equal(-1)
    Krikri.bigint_cmp(negative_digits, big_digits).must_equal(-1)
    Krikri.bigint_cmp(big_digits, "9223372036854775807").must_equal(1)
    Krikri.bigint_digits("plain string").must_be_nil
    Krikri.bigint_digits("#{Krikri::BIGINT_SENTINEL_PREFIX}not digits").must_be_nil
  end

  it "scans a large document containing non-ASCII text in linear time" do
    # String#[] indexes by char and walks from the start, so a 600 KB
    # async job file with any non-ASCII byte (apt output) made the rewrite
    # scan O(n^2) and pinned a worker's async_status plugin at 100% CPU.
    filler = "café " * 20_000
    doc = %({"pkg": "deb13u6", "msg": "#{filler}", "big": 9223372036854775808})
    started = Time.instant
    parsed = Krikri::BigJson.parse(doc)
    elapsed = Time.instant - started
    parsed["pkg"].as_s.must_equal("deb13u6")
    parsed["msg"].as_s.size.must_equal(filler.size)
    parsed["big"].as_s.must_equal(Krikri.bigint_sentinel("9223372036854775808"))
    (elapsed < 2.seconds).must_equal(true)
  end

  it "copies mixed-width multibyte text through the byte scan unchanged" do
    # The #3851 fix scans bytes, so 2-, 3- and 4-byte UTF-8 must come
    # back byte-identical (a char-based re-encoding would not).
    filler = "café 你好 🚀 " * 10_000
    doc = %({"pkg": "deb13u6", "msg": "#{filler}", "big": 9223372036854775808})
    parsed = Krikri::BigJson.parse(doc)
    parsed["pkg"].as_s.must_equal("deb13u6")
    parsed["msg"].as_s.must_equal(filler)
    parsed["big"].as_s.must_equal(Krikri.bigint_sentinel("9223372036854775808"))
  end
end
