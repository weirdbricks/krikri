require "../minitest_helper"
require "../../src/krikri/bigint_json"
require "../../src/krikri/param_sentinels"
require "../../src/krikri/py_dump"
require "../../src/krikri/python_repr"
require "../../src/krikri/yaml_user_data"

# Issue #3622: user-origin text must never be mistaken for one of the
# engine's in-band wire markers. These specs pin the escaping primitives
# and the parser/repr boundaries the divergence corpus exercises.
describe "Krikri wire sentinel escaping" do
  it "round-trips marker-namespace characters in user text" do
    ["\u{E000}nonstring:7", "\u{E000}quoted:\"abc\"", "a\u{E001}b\u{E002}c",
     "x\u{0}y", "\u{E000}varnamekey:7\u{E001}k"].each do |raw|
      escaped = Krikri.escape_user_markers(raw)
      escaped.wont_equal(raw)
      escaped.includes?('\u{E000}').must_equal(true)
      Krikri.unescape_user_markers(escaped).must_equal(raw)
    end
  end

  it "leaves ordinary user text and the old ASCII sentinel spellings untouched" do
    %w[hello __crystal_ansible_omit__ __crystal_ansible_none__].each do |raw|
      Krikri.escape_user_markers(raw).must_equal(raw)
      Krikri.unescape_user_markers(raw).must_equal(raw)
    end
  end

  # issue #3843: decoded string literals are user text too, so a NUL
  # decoded from `\x00` must not address ingress-escaped dict keys raw.
  it "escapes NUL decoded in a string literal and round-trips it" do
    escaped = Krikri.escape_decoded_user_text("\u{0}ix")
    escaped.must_equal("#{Krikri::USER_ESCAPE_NUL}ix")
    Krikri.unescape_user_markers(escaped).must_equal("\u{0}ix")
    Krikri.escape_decoded_user_text("plain").must_equal("plain")
  end

  it "preserves already-escaped wire tokens while escaping decoded NUL bytes" do
    wire = "#{Krikri::USER_ESCAPE_NUL}ix"
    Krikri.escape_decoded_user_text(wire).must_equal(wire)
    mixed = "a\u{0}b#{Krikri::USER_ESCAPE_NUL}c\u{E000}"
    escaped = Krikri.escape_decoded_user_text(mixed)
    escaped.must_equal("a#{Krikri::USER_ESCAPE_NUL}b#{Krikri::USER_ESCAPE_NUL}c#{Krikri::USER_ESCAPE_E000}")
    Krikri.unescape_user_markers(escaped).must_equal("a\u{0}b\u{0}c\u{E000}")
  end

  it "keeps the omit and none sentinels out of the user ASCII namespace" do
    Krikri::OMIT_SENTINEL.must_equal("\u{E000}omit:")
    Krikri::NONE_SENTINEL.must_equal("\u{E000}none:")
  end

  it "parses literal marker-shaped module result strings as user text" do
    parsed = Krikri::BigJson.parse(
      %({"big":"\\uE000bigint:123","inf":"\\uE000nonfinite:Infinity"}),
      escape_user_strings: true)
    parsed["big"].as_s.must_equal(Krikri.escape_user_markers("\u{E000}bigint:123"))
    parsed["inf"].as_s.must_equal(Krikri.escape_user_markers("\u{E000}nonfinite:Infinity"))
  end

  it "still recognizes real wide integers and non-finite floats in results" do
    parsed = Krikri::BigJson.parse(
      %({"wide":123456789012345678901234567890,"inf":Infinity}),
      escape_user_strings: true)
    parsed["wide"].as_s.must_equal(Krikri.bigint_sentinel("123456789012345678901234567890"))
    parsed["inf"].as_f.must_equal(Float64::INFINITY)
  end

  it "translates plugin-internal bigint markers to the wire sentinel" do
    raw = {"big" => JSON::Any.new(Krikri.plugin_bigint_sentinel("123456789012345678901234567890"))}.to_json
    parsed = Krikri::BigJson.parse(raw, escape_user_strings: true)
    parsed["big"].as_s.must_equal(Krikri.bigint_sentinel("123456789012345678901234567890"))
  end

  it "escapes YAML user strings and keys but keeps template delimiters" do
    doc = Krikri::YamlUserData.escape_tree(YAML.parse(%(msg: "{{ v }}\uE000nonstring:7"\n"\uE000varnamekey:7\uE001k": x\n)))
    hash = doc.as_h
    hash[YAML::Any.new(Krikri.escape_user_markers("\u{E000}varnamekey:7\u{E001}k"))].as_s.must_equal("x")
    msg = hash[YAML::Any.new("msg")].as_s
    msg.includes?("{{ v }}").must_equal(true)
    msg.includes?("\u{E000}nonstring:7").must_equal(false)
    Krikri.unescape_user_markers(msg).must_equal("{{ v }}\u{E000}nonstring:7")
  end

  it "reprs private-use marker characters the way CPython does" do
    Krikri::PythonRepr.string("\u{E000}x\u{E001}").must_equal("'\\ue000x\\ue001'")
  end

  # issue #3844: the to_nice_json registration serializes through
  # PyDump.json with unescape_user on; the plugin-wire callers keep it
  # off so the ingress tokens survive the wire.
  it "restores user tokens in PyDump.json only when asked" do
    key = Krikri.escape_user_markers("\u{0}i:123")
    value = JSON::Any.new({key => JSON::Any.new("present")})
    Krikri::PyDump.json(value).must_equal("{\"\\ue000\\ue000Ni:123\": \"present\"}")
    Krikri::PyDump.json(value, unescape_user: true).must_equal("{\"\\u0000i:123\": \"present\"}")
    marked = JSON::Any.new({"#{Krikri::KEY_MARKER}i:123" => JSON::Any.new("v")})
    Krikri::PyDump.json(marked, unescape_user: true).must_equal("{\"123\": \"v\"}")
  end
end
