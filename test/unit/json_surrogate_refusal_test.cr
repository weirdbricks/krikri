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
end
