require "../minitest_helper"
require "../support/jinja_render_helper"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/variable_substitutor/jinja_renderer"

# P2.4-P2.7 (FINDINGS_CHECKLIST.md / PATTERN2_AUDIT.md): the remaining
# core test spellings.
#
# - `true`/`false` are BOOLEAN IDENTITY tests (only real True/False
#   pass - NOT truthiness: "yes", 1, [] must all fail them).
# - `falsy` is !truthy (null, false, 0, "", empty list/dict).
# - `uri`/`url` URL-shape tests; `abs`-as-test; `isnan`/`nan`.
# - `filter`/`test` meta-tests: registry lookups (Jinja engine path only -
#   documented parity difference: the hand-rolled evaluator has no
#   filter-registry notion, and P2.7 is explicitly low priority).
#
# JSON::Any vars work with pure Jinja engine only after its JSON shim is
# loaded (defines KrikriJinja.from_json_any(JSON::Any) + KrikriJinja::Object support).

# Parity contract: every value-level test is exercised through BOTH the
# hand-rolled ConditionalEvaluator AND a pure Jinja engine render.
# Pure Jinja engine renders take native Crystal containers, not JSON::Any -
# convert the fixture vars so the same data feeds both engines.
private def jinja_render(tpl : String, vars : NamedTuple | Hash(String, JSON::Any) | Nil = nil) : String
  krikri_jinja_render(tpl, vars)
end

describe "boolean-identity / URL / NaN / meta tests (P2.4-P2.7)" do
  private def vars
    {
      "yes_str"           => JSON::Any.new("yes"),
      "flag_true"         => JSON::Any.new(true),
      "flag_false"        => JSON::Any.new(false),
      "num_zero"          => JSON::Any.new(0_i64),
      "num_one"           => JSON::Any.new(1_i64),
      "float_zero"        => JSON::Any.new(0.0),
      "empty_str"         => JSON::Any.new(""),
      "empty_list"        => JSON.parse(%([])),
      "empty_dict"        => JSON.parse(%({})),
      "url_str"           => JSON::Any.new("https://example.com/a?b=1"),
      "not_url"           => JSON::Any.new("example.com/a"),
      "float_nan"         => JSON::Any.new(Float64::NAN),
      "float_num"         => JSON::Any.new(3.5),
      "lead_space_url"    => JSON::Any.new(" http://x"),
      "lead_space_urn"    => JSON::Any.new(" urn:x"),
      "lead_nul_url"      => JSON::Any.new("\u{0}http://x"),
      "rbracket_url"      => JSON::Any.new("http://]x/"),
      "junk_bracket_url"  => JSON::Any.new("http://[::1]x/"),
      "valid_bracket_url" => JSON::Any.new("http://[::1]:80/"),
      "nfkc_url"          => JSON::Any.new("http://ａ.com/"),
      "nfkc_delim_url"    => JSON::Any.new("http://ａ／b/"),
      "nfkc_expand_url"   => JSON::Any.new("http://x℀y/"),
    }
  end

  describe "true / false boolean-identity tests (P2.4)" do
    it "passes only for the actual booleans (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("flag_true is true", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("flag_false is true", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("flag_true is false", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("flag_false is false", vars).must_equal(true)
    end

    it "rejects truthy/falsy NON-booleans (identity, not truthiness)" do
      # These are the cases a truthiness implementation gets wrong.
      Krikri::ConditionalEvaluator.evaluate("yes_str is true", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("num_one is true", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("num_zero is false", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("empty_list is false", vars).must_equal(false)
    end

    it "supports the is not negation (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("flag_false is not true", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("flag_true is not false", vars).must_equal(true)
    end
  end

  describe "falsy test (P2.4)" do
    it "is !truthy: null/false/0/empty-string/empty-list pass (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("flag_false is falsy", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("num_zero is falsy", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("empty_str is falsy", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("empty_list is falsy", vars).must_equal(true)
    end

    it "rejects truthy values (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("yes_str is falsy", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("num_one is falsy", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("flag_true is falsy", vars).must_equal(false)
    end
  end

  describe "uri / url tests (P2.5)" do
    it "accepts scheme://rest strings (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("url_str is uri", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("url_str is url", vars).must_equal(true)
    end

    it "accepts scheme-less strings as URIs but not URLs (hand-rolled evaluator)" do
      # uri.py wraps urllib.parse.urlparse, which accepts EVERY string -
      # `example.com/a` parses (empty scheme, path 'example.com/a'), so it
      # is a URI; only a non-empty netloc or a file scheme makes it a URL.
      # live-verified vs ansible-core 2.21.6 (issue #3108: the old
      # scheme://regex answered the opposite for `is uri`).
      Krikri::ConditionalEvaluator.evaluate("not_url is uri", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("not_url is url", vars).must_equal(false)
    end

    it "supports the is not negation (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("url_str is not uri", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("not_url is not url", vars).must_equal(true)
    end

    it "accepts falsy non-string operands as uri (hand-rolled evaluator)" do
      # urlparse's _decode_args turns every falsy non-string into ''.
      %w[num_zero float_zero flag_false empty_list empty_dict].each do |name|
        Krikri::ConditionalEvaluator.evaluate("#{name} is uri", vars).must_equal(true)
        Krikri::ConditionalEvaluator.evaluate("#{name} is url", vars).must_equal(false)
        Krikri::ConditionalEvaluator.evaluate("#{name} is urn", vars).must_equal(false)
      end
    end

    it "tests a mapping schemes argument by key membership (issue #3842)" do
      # Real ansible evaluates `x.scheme in schemes`, so a mapping argument
      # tests the parsed (lowercased) scheme among the keys, values ignored.
      # Only the Jinja-engine path takes test arguments; live-verified vs
      # ansible-core 2.21.6.
      jinja_render(%({{ 'http://x' is uri({'http': 1}) }})).must_equal("True")
      jinja_render(%({{ 'http://x' is uri({'https': 1}) }})).must_equal("False")
      jinja_render(%({{ 'ftp://x' is uri({'http': 1, 'ftp': 0}) }})).must_equal("True")
      jinja_render(%({{ 'HTTP://x' is uri({'http': 1}) }})).must_equal("True")
      # A marked (non-string) key stands for a non-string value, which never
      # equals the scheme - same as Python's `in` on a dict with int keys.
      jinja_render(%({{ '1' is uri({1: 'a'}) }})).must_equal("False")
    end

    it "treats a falsy schemes argument as absent (issue #3841)" do
      # uri.py's is_uri is `not schemes or x.scheme in schemes`, so any
      # falsy argument (empty list/dict/string, false, 0) skips the
      # membership check and every parseable URI passes. Live-verified vs
      # ansible-core 2.21.6. An EMPTY mapping is falsy, so it belongs
      # here, not in the #3842 key-membership test above.
      jinja_render(%({{ 'http://x' is uri([]) }})).must_equal("True")
      jinja_render(%({{ 'http://x' is uri({}) }})).must_equal("True")
      jinja_render(%({{ 'http://x' is uri('') }})).must_equal("True")
      jinja_render(%({{ 'http://x' is uri(false) }})).must_equal("True")
      jinja_render(%({{ 'http://x' is uri(0) }})).must_equal("True")
      jinja_render(%({{ 'https://x' is uri([]) }})).must_equal("True")
      # A truthy schemes argument still filters.
      jinja_render(%({{ 'http://x' is uri(['ftp']) }})).must_equal("False")
      jinja_render(%({{ 'urn:x' is urn }})).must_equal("True")
    end

    it "strips leading C0-control and space characters before parsing (issue #3838)" do
      # urlsplit lstrips WHATWG C0-control-or-space characters (0x00-0x20)
      # before parsing, so a leading space does not change the scheme/netloc
      # verdict. Live-verified vs ansible-core 2.21.6.
      Krikri::ConditionalEvaluator.evaluate("lead_space_url is url", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("lead_space_url is uri", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("lead_space_urn is urn", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("lead_nul_url is url", vars).must_equal(true)
      jinja_render(%({{ ' http://x' is url }})).must_equal("True")
      jinja_render(%({{ ' urn:x' is urn }})).must_equal("True")
      jinja_render(%({{ '   http://x' is url }})).must_equal("True")
      jinja_render("{{ lead_nul_url is url }}", vars).must_equal("True")
      # Stripping must not invent a netloc: a scheme-less leading-space
      # string is still not a url.
      jinja_render(%({{ ' x' is url }})).must_equal("False")
    end

    it "rejects bracketed IPv6 netlocs urlsplit rejects (issue #3839)" do
      # urlsplit rejects a ']' without a matching '[' (and vice versa) and
      # any netloc whose ']' is followed by junk before the port delimiter,
      # and _check_bracketed_host rejects a bracketed host that is not an
      # IPv6/IPvFuture literal; the uri/urn/url tests answer false for
      # those. Live-verified vs ansible-core 2.21.6.
      Krikri::ConditionalEvaluator.evaluate("rbracket_url is uri", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("rbracket_url is url", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("junk_bracket_url is uri", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("valid_bracket_url is uri", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("valid_bracket_url is url", vars).must_equal(true)
      jinja_render(%({{ 'http://]x/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://]x/' is url }})).must_equal("False")
      jinja_render(%({{ 'http://[::1]x/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://user@[::1]x/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://[::1/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://[abc]/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://[1.2.3.4]/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://[]/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://[::1]:80/' is uri }})).must_equal("True")
      jinja_render(%({{ 'http://[::1]/' is url }})).must_equal("True")
      jinja_render(%({{ 'http://[v1.x]/' is uri }})).must_equal("True")
      jinja_render(%({{ 'http://x/' is uri }})).must_equal("True")
      # A bracket outside a netloc is just path text: still a uri, never a
      # url (#3108).
      jinja_render(%({{ '[abc' is uri }})).must_equal("True")
      jinja_render(%({{ '[abc' is url }})).must_equal("False")
    end

    it "accepts NFKC-normalizable netlocs that introduce no delimiter (issue #3840)" do
      # urlsplit's _checknetloc NFKC-normalizes the netloc (minus the ASCII
      # @:#? it legitimately carries) and raises only when the normalization
      # changed it AND the result introduces a /?#@: delimiter. A full-width
      # letter normalizing to plain ASCII without a delimiter keeps the
      # string a uri; one that normalizes into a delimiter does not.
      # Live-verified vs ansible-core 2.21.6.
      Krikri::ConditionalEvaluator.evaluate("nfkc_url is uri", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("nfkc_url is url", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("nfkc_delim_url is uri", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("nfkc_expand_url is uri", vars).must_equal(false)
      jinja_render(%({{ 'http://ａ.com/' is uri }})).must_equal("True")
      jinja_render(%({{ 'http://Ａ.COM/' is url }})).must_equal("True")
      jinja_render(%({{ 'http://ａ.com:８０/' is uri }})).must_equal("True")
      jinja_render(%({{ 'http://ａ／b/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://ａ＃b/' is uri }})).must_equal("False")
      jinja_render(%({{ 'http://ｘＹ?ｚ' is uri }})).must_equal("True")
    end
  end

  describe "abs / isnan / nan tests (P2.6)" do
    it "abs is the absolute-path test and fails on a number (hand-rolled evaluator)" do
      # Live-verified against ansible-core 2.19: `'/etc/x' is abs` is True,
      # `5 is abs` fails ("expected str, bytes or os.PathLike object").
      path_vars = vars.merge({"abs_path" => JSON::Any.new("/etc/hosts")})
      Krikri::ConditionalEvaluator.evaluate("abs_path is abs", path_vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("yes_str is abs", vars).must_equal(false)
      assert_raises_message(Exception, "expected str, bytes or os.PathLike object, not int") do
        Krikri::ConditionalEvaluator.evaluate("num_one is abs", vars)
      end
    end

    it "isnan/nan pass only for a real NaN float (hand-rolled evaluator)" do
      Krikri::ConditionalEvaluator.evaluate("float_nan is isnan", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("float_nan is nan", vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate("float_num is isnan", vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate("num_one is nan", vars).must_equal(false)
    end
  end

  # ---- Cross-engine parity: pure Jinja engine render ----
  describe "parity with pure Jinja engine render" do
    it "true/false agree with the hand-rolled evaluator (identity semantics)" do
      jinja_render("{{ flag_true is true }}", vars).must_equal("True")
      jinja_render("{{ yes_str is true }}", vars).must_equal("False")
      jinja_render("{{ flag_false is false }}", vars).must_equal("True")
      jinja_render("{{ num_zero is false }}", vars).must_equal("False")
    end

    it "falsy agrees with the hand-rolled evaluator" do
      jinja_render("{{ empty_list is falsy }}", vars).must_equal("True")
      jinja_render("{{ num_one is falsy }}", vars).must_equal("False")
    end

    it "uri/url agree with the hand-rolled evaluator" do
      jinja_render("{{ url_str is uri }}", vars).must_equal("True")
      jinja_render("{{ not_url is url }}", vars).must_equal("False")
      jinja_render("{{ num_zero is uri }}", vars).must_equal("True")
      jinja_render("{{ flag_false is uri }}", vars).must_equal("True")
      jinja_render("{{ empty_list is uri }}", vars).must_equal("True")
    end

    it "abs/isnan agree with the hand-rolled evaluator" do
      jinja_render("{{ '/etc' is abs }}", vars).must_equal("True")
      jinja_render("{{ float_nan is isnan }}", vars).must_equal("True")
      jinja_render("{{ float_num is isnan }}", vars).must_equal("False")
    end

    it "filter/test meta-tests resolve against the combined registry" do
      # The name is the tested value (`'upper' is filter`, live-verified
      # against ansible-core 2.19; `x is filter('upper')` fails there).
      # 'upper' is a Jinja built-in; 'ternary'/'version' are Ansible's.
      jinja_render("{{ 'upper' is filter }}").must_equal("True")
      jinja_render("{{ 'ternary' is filter }}").must_equal("True")
      jinja_render("{{ 'no_such_filter' is filter }}").must_equal("False")
      jinja_render("{{ 'defined' is test }}").must_equal("True")
      jinja_render("{{ 'version' is test }}").must_equal("True")
      jinja_render("{{ 'no_such_test' is test }}").must_equal("False")
    end
  end

  # ---- Real-role regression ----
  it "works inside a real {% if %} conditional through JinjaRenderer" do
    v = Hash(String, JSON::Any).new
    v["docker_enable"] = JSON::Any.new(true)
    v["registry_url"] = JSON::Any.new("https://registry.example.com")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)
    # Boolean-identity gate shape roles actually write.
    renderer.render(%({% if docker_enable is true %}enabled{% else %}disabled{% endif %})).must_equal("enabled")
    # URL validation of a user-supplied endpoint var.
    renderer.render(%({% if registry_url is url %}ok{% else %}bad{% endif %})).must_equal("ok")
  end
end
