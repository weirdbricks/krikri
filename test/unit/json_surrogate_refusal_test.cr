require "../minitest_helper"
require "../../src/krikri/json_surrogate_refusal"

# The lone-surrogate JSON scan shared by ansible-core 2.21's two refusal
# surfaces: the module/plugin wire result (PluginHelpers::StrictUtf8Response,
# issue #3630) and the `from_json` filter (Krikri::PyJson.from_json_error,
# issue #3801). ansible's profile JSON decoder refuses a decoded string
# carrying lone surrogates; CPython's own scanner parses such documents
# fine, so the scan finds the `\uXXXX` escapes itself and reports the
# position CPython's UnicodeEncodeError would (characters, not bytes).
describe Krikri::JsonSurrogateRefusal do
  it "reports the lone surrogate's escape and character position" do
    Krikri::JsonSurrogateRefusal.refusal_detail(%q("\ud800")).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed")
    # A character before the escape counts once (decoded characters, not
    # raw bytes).
    Krikri::JsonSurrogateRefusal.refusal_detail(%q({"a": "x\ud800y"})).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\ud800' in position 1: surrogates not allowed")
  end

  it "reports a consecutive surrogate run as a plain range" do
    Krikri::JsonSurrogateRefusal.refusal_detail(%q(["\ud800\ud801"])).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode characters in position 0-1: surrogates not allowed")
  end

  it "accepts a valid surrogate pair" do
    Krikri::JsonSurrogateRefusal.refusal_detail(%q("\ud83d\ude00")).must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail(%q({"emoji": "\ud83d\ude00"})).must_be_nil
  end

  it "reports a low surrogate with its own escape" do
    Krikri::JsonSurrogateRefusal.refusal_detail(%q("\udc00")).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\udc00' in position 0: surrogates not allowed")
  end

  it "stops the scan at the limit, so trailing data never decodes" do
    # ansible's decoder only checks the value scan_once returned: a
    # surrogate in the data after it (`123 "\ud800"`) never becomes a
    # string, so the refusal must not report it (live-verified vs
    # ansible-core 2.21.6, issue #3801).
    text = %q{123 "\ud800"}
    Krikri::JsonSurrogateRefusal.refusal_detail(text, 3).must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail(text).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\ud800' in position 0: surrogates not allowed")
  end

  it "reports a raw invalid byte or a surrogateescape twin as its lone surrogate" do
    # The from_json input's raw-bytes side (issue #3853, live-verified vs
    # ansible-core 2.21.6): a DataLoader-style decode - the file lookup -
    # parks each undecodable byte as the engine's surrogateescape twin
    # (U+F780+(b-0x80)), and other paths may hand the raw byte over as-is.
    # Both stand for CPython's lone surrogate U+DC80+(b-0x80), which the
    # profile decoder refuses with the same wording the escapes get.
    prefix = Krikri::JsonSurrogateRefusal::PREFIX
    # A raw invalid byte inside the string literal.
    Krikri::JsonSurrogateRefusal.refusal_detail(String.new(Bytes[0x22, 0xFF, 0x22])).must_equal(
      "#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
    # The twin the engine's decode parks for that byte.
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{F7FF}\"").must_equal(
      "#{prefix}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
    # A valid character before it counts once (decoded characters).
    Krikri::JsonSurrogateRefusal.refusal_detail(String.new(Bytes[0x22, 0xC3, 0xA9, 0xFF, 0x22])).must_equal(
      "#{prefix}'utf-8' codec can't encode character '\\udcff' in position 1: surrogates not allowed")
    # UTF-8-encoded surrogates (ED A0 80) are three invalid bytes to
    # CPython's decoder - a run of three, first one named.
    Krikri::JsonSurrogateRefusal.refusal_detail(String.new(Bytes[0x22, 0xED, 0xA0, 0x80, 0x22])).must_equal(
      "#{prefix}'utf-8' codec can't encode characters in position 0-2: surrogates not allowed")
    # A twin run is a plain range.
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{F7FF}\u{F7FE}\"").must_equal(
      "#{prefix}'utf-8' codec can't encode characters in position 0-1: surrogates not allowed")
    # An escape run and a twin merge into one range, the first surrogate
    # of the run naming it.
    Krikri::JsonSurrogateRefusal.refusal_detail(%q("\ud800) + "\u{F7FF}\"").must_equal(
      "#{prefix}'utf-8' codec can't encode characters in position 0-1: surrogates not allowed")
  end

  it "accepts private-use characters outside the twin range" do
    # U+F780..U+F7FF is the engine's surrogateescape twin range; the
    # private-use characters around it are plain characters real ansible
    # parses without a refusal.
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{F77F}\"").must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{F700}\"").must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{F800}\"").must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail("\"\u{E000}\"").must_be_nil
  end

  it "stops the raw-bytes scan at the limit too" do
    # The twin lives in the data after the first value: it never decodes,
    # so the refusal must not report it (the same limit semantics as the
    # escape side, issue #3801).
    text = %q{"ab"} + "\"\u{F7FF}\""
    Krikri::JsonSurrogateRefusal.refusal_detail(text, 5).must_be_nil
    Krikri::JsonSurrogateRefusal.refusal_detail(text).must_equal(
      "#{Krikri::JsonSurrogateRefusal::PREFIX}'utf-8' codec can't encode character '\\udcff' in position 0: surrogates not allowed")
  end
end
