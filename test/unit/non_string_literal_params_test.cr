require "../minitest_helper"
require "../../src/krikri/argspec_validator"

# Unit-level coverage for the non-string YAML literal param marker
# (NON_STRING_PARAM_PREFIX): the wire encoding/decoding helpers, the
# Python-truthiness view ArgspecValidator's copy pre-check now uses, and
# the fetch plugin's action-level type check (BasePlugin demotes the
# marker on @params, but the marker must ALSO be decoded for the raw-wire
# bool validation - see StrictBoolValidation#validate_bool_params_in!).
describe "non-string YAML literal param marker" do
  it "round-trips int/float/bool literals through the prefixed JSON wire form" do
    # 2.21: a native bool demotes to Python str() ("True"/"False") on the
    # wire - see non_string_param_text's comment.
    {"89" => 89_i64, "1.5" => 1.5, "True" => true, "False" => false}.each do |text, native|
      marked = Krikri::NON_STRING_PARAM_PREFIX + native.to_json
      decoded = Krikri.non_string_scalar(marked)
      decoded.try(&.raw).must_equal(native)
      decoded.try { |decoded_value| Krikri.non_string_param_text(decoded_value) }.must_equal(text)
    end
    Krikri.non_string_scalar("89").must_be_nil
    Krikri.non_string_scalar(nil).must_be_nil
    Krikri.non_string_scalar("#{Krikri::NON_STRING_PARAM_PREFIX}not-json").must_be_nil
  end

  it "strips markers back to the exact pre-marker string form" do
    params = {
      "dest"   => Krikri::NON_STRING_PARAM_PREFIX + "89",
      "follow" => Krikri::NON_STRING_PARAM_PREFIX + "true",
      "name"   => "plain",
    }
    stripped = Krikri.strip_non_string_param_markers(params)
    stripped["dest"].must_equal("89")
    stripped["follow"].must_equal("True")
    stripped["name"].must_equal("plain")
    # Untouched input hash is returned verbatim when nothing is marked
    unmarked = {"a" => "b"} of String => String
    Krikri.strip_non_string_param_markers(unmarked).must_equal(unmarked)
  end

  it "round-trips a lossless list marker and demotes it to the legacy comma text" do
    marked = Krikri::LIST_PARAM_PREFIX + Krikri.encode_native_wire_json(JSON.parse(%(["a,b", 1, "true"])))
    Krikri.list_param_members(marked).try(&.map { |item| item.as_s? || item.raw }).must_equal(["a,b", 1, "true"])
    Krikri.non_string_list_members(marked).try(&.map { |item| item.as_s? || item.raw }).must_equal(["a,b", 1, "true"])
    Krikri.strip_non_string_param_markers({"k" => marked})["k"].must_equal("a,b,1,true")
    restored = Krikri.restore_native_param_values(JSON.parse({"k" => marked}.to_json))
    restored.try { |value| value.as_h["k"].as_a.map { |item| item.as_s? || item.raw } }.must_equal(["a,b", 1, "true"])
  end

  it "applies Python truthiness to marked scalars, containers, None and empty strings" do
    prefix = Krikri::NON_STRING_PARAM_PREFIX
    Krikri.python_param_truthy?(prefix + "false").must_equal(false)
    Krikri.python_param_truthy?(prefix + "0").must_equal(false)
    Krikri.python_param_truthy?(prefix + "0.0").must_equal(false)
    Krikri.python_param_truthy?(prefix + "true").must_equal(true)
    Krikri.python_param_truthy?(prefix + "89").must_equal(true)
    Krikri.python_param_truthy?(prefix + "1.5").must_equal(true)
    Krikri.python_param_truthy?(prefix + "null").must_equal(false)
    Krikri.python_param_truthy?(prefix + "{}").must_equal(false)
    Krikri.python_param_truthy?(prefix + "[]").must_equal(false)
    Krikri.python_param_truthy?(prefix + %({"a":1})).must_equal(true)
    Krikri.python_param_truthy?(prefix + "[1]").must_equal(true)
    Krikri.python_param_truthy?(Krikri::LIST_PARAM_PREFIX + "[]").must_equal(false)
    Krikri.python_param_truthy?(Krikri::LIST_PARAM_PREFIX + %(["a"])).must_equal(true)
    Krikri.python_param_truthy?("").must_equal(false)
    Krikri.python_param_truthy?("0").must_equal(true)
    Krikri.python_param_truthy?(nil).must_equal(false)

    # Shared native-value truthiness (also used by BasePlugin's param helper).
    Krikri.python_native_truthy?(JSON::Any.new(nil)).must_equal(false)
    Krikri.python_native_truthy?(JSON::Any.new(false)).must_equal(false)
    Krikri.python_native_truthy?(JSON::Any.new(0_i64)).must_equal(false)
    Krikri.python_native_truthy?(JSON::Any.new(0.0)).must_equal(false)
    Krikri.python_native_truthy?(JSON::Any.new("")).must_equal(false)
    Krikri.python_native_truthy?(JSON.parse("{}")).must_equal(false)
    Krikri.python_native_truthy?(JSON.parse("[]")).must_equal(false)
    Krikri.python_native_truthy?(JSON::Any.new(true)).must_equal(true)
    Krikri.python_native_truthy?(JSON::Any.new("false")).must_equal(true)
    Krikri.python_native_truthy?(JSON.parse("{\"a\":1}")).must_equal(true)
    Krikri.python_native_truthy?(JSON.parse("[1]")).must_equal(true)
  end

  it "renders Bool as Python True/False and Nil as empty for list-param text" do
    Krikri.non_string_param_text(JSON::Any.new(true)).must_equal("True")
    Krikri.non_string_param_text(JSON::Any.new(false)).must_equal("False")
    Krikri.non_string_param_text(JSON::Any.new(nil)).must_equal("")
  end

  it "names the Python types Ansible's crashes report for tagged literals" do
    Krikri.python_value_type_name(JSON::Any.new(89_i64)).must_equal("_AnsibleTaggedInt")
    Krikri.python_value_type_name(JSON::Any.new(1.5)).must_equal("_AnsibleTaggedFloat")
    Krikri.python_value_type_name(JSON::Any.new(true)).must_equal("bool")
    Krikri.python_value_type_name(JSON::Any.new("[]")).must_equal("str")
    Krikri.python_join_type_name(JSON::Any.new("[]")).must_equal("str")
  end

  it "names scalars, containers and temporal markers from one shared helper" do
    date_marker = Krikri.temporal_wire_marker("date", "2026-01-01", "2026-01-01", "datetime.date(2026, 1, 1)")
    datetime_marker = Krikri.datetime_wire_marker("2026-01-01T00:00:00", "2026-01-01 00:00:00", "datetime.datetime(2026, 1, 1, 0, 0)")
    cases = {
      JSON::Any.new(89_i64)          => "_AnsibleTaggedInt",
      JSON::Any.new(1.5)             => "_AnsibleTaggedFloat",
      JSON::Any.new(true)            => "bool",
      JSON::Any.new(nil)             => "NoneType",
      JSON.parse("{}")               => "_AnsibleTaggedDict",
      JSON.parse("[]")               => "_AnsibleTaggedList",
      JSON::Any.new("plain")         => "str",
      JSON::Any.new(date_marker)     => "_AnsibleTaggedDate",
      JSON::Any.new(datetime_marker) => "_AnsibleTaggedDateTime",
    }
    cases.each do |native, expected|
      Krikri.python_value_type_name(native).must_equal(expected)
    end
  end

  # issue #3633: a whole-span template rendering the STRING "[]" also rides
  # NON_STRING_PARAM_PREFIX (so it stays distinct from an empty list on the
  # wire), but it is still a Python str and must not trigger non-string
  # literal crashes.
  it "separates a marked string from a native non-string literal" do
    string_marked = Krikri::NON_STRING_PARAM_PREFIX + "[]".to_json
    Krikri.non_string_scalar(string_marked).try(&.as_s?).must_equal("[]")
    Krikri.non_string_native_scalar(string_marked).must_be_nil
    Krikri.non_string_native_scalar(Krikri::NON_STRING_PARAM_PREFIX + "89").try(&.as_i64).must_equal(89)
  end

  it "treats a wide integer's bigint sentinel as a tagged int parameter" do
    digits = "99999999999999999999999999"
    sentinel = Krikri.bigint_sentinel(digits)
    Krikri.non_string_native_scalar(sentinel).try(&.as_s).must_equal(sentinel)
    marked = Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new(sentinel).to_json
    native = Krikri.non_string_native_scalar(marked)
    native.try(&.as_s).must_equal(sentinel)
    resolved = native || raise "expected a native scalar for the marked bigint"
    Krikri.python_value_type_name(resolved).must_equal("_AnsibleTaggedInt")
    Krikri.python_join_type_name(resolved).must_equal("int")
    Krikri.python_str_scalar(resolved).must_equal(digits)
  end

  it "renders Python str() spellings for non-integral floats in [1e15, 1e16)" do
    # Python keeps plain decimal up to 1e16; Crystal's to_s switches to
    # e-notation at 1e15 (repr(1234567890123456.7) == "1234567890123456.8").
    Krikri.python_float_text(1234567890123456.7).must_equal("1234567890123456.8")
    Krikri.python_float_text(-1234567890123456.7).must_equal("-1234567890123456.8")
    Krikri.python_float_text(1e15).must_equal("1000000000000000.0")
    Krikri.python_float_text(1e16).must_equal("1e+16")
    Krikri.python_float_text(1e-07).must_equal("1e-07")
  end

  it "renders Python str() spellings for bools (True/False, not YAML true/false)" do
    Krikri.python_str_scalar(JSON::Any.new(true)).must_equal("True")
    Krikri.python_str_scalar(JSON::Any.new(false)).must_equal("False")
    Krikri.python_str_scalar(JSON::Any.new(89_i64)).must_equal("89")
  end

  it "copy's argspec pre-check treats falsy literals as not provided" do
    vars = Hash(String, JSON::Any).new
    prefix = Krikri::NON_STRING_PARAM_PREFIX

    dest_false = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"src" => "x", "dest" => prefix + "false"}, vars)
    dest_false.try(&.msg).must_equal("dest is required")
    dest_false.try(&.action_level?).must_equal(true)

    dest_zero = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"src" => "x", "dest" => prefix + "0"}, vars)
    dest_zero.try(&.msg).must_equal("dest is required")

    src_zero = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"dest" => "/tmp", "src" => prefix + "0"}, vars)
    src_zero.try(&.msg).must_equal("src (or content) is required")

    # A falsy src with content present runs the content path (no failure)
    src_zero_content = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"dest" => "/tmp", "src" => prefix + "0", "content" => "hi"}, vars)
    src_zero_content.must_be_nil

    # Marked truthy literals validate like their string form always did
    truthy = Krikri::ArgspecValidator.validate("copy", "ansible.builtin.copy", {"dest" => prefix + "89", "src" => "x"}, vars)
    truthy.must_be_nil
  end

  it "fetch fails a marked dest/src with Ansible's action-level message at the plugin level" do
    prefix = Krikri::NON_STRING_PARAM_PREFIX
    result = PluginSpecHelper.run("fetch", {"dest" => prefix + "89", "src" => "/etc/hostname"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid type supplied for dest option, it must be a string")
    result["_ansible_action_level"].as_bool.must_equal(true)

    src_result = PluginSpecHelper.run("fetch", {"dest" => "/tmp", "src" => prefix + "42"})
    src_result["msg"].as_s.must_equal("Invalid type supplied for source option, it must be a string")

    # dest's message overwrites src's when both are non-string
    both = PluginSpecHelper.run("fetch", {"dest" => prefix + "89", "src" => prefix + "42"})
    both["msg"].as_s.must_equal("Invalid type supplied for dest option, it must be a string")

    # A marked bool rides the RAW wire too - strict bool validation must
    # decode it (flat: false is a real bool, not the marked string)
    bool_ok = PluginSpecHelper.run("fetch", {"dest" => "/tmp", "src" => "/etc/hostname", "flat" => prefix + "false", "_ansible_check_mode" => "true"})
    bool_ok["skipped"].as_bool.must_equal(true)
  end

  it "fetch reports a missing src/dest as Ansible's action-level presence failure (over types)" do
    # Real fetch's action plugin runs the presence check LAST, so it
    # overwrites the isinstance messages - a non-string src with a
    # missing dest reports "src and dest are required", and the old
    # module-level "missing required argument: dest" shape never
    # happens (live-verified vs 2.19.11).
    prefix = Krikri::NON_STRING_PARAM_PREFIX
    result = PluginSpecHelper.run("fetch", {"flat" => "true", "src" => "/etc/hostname", "edst" => "/tmp/x"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("src and dest are required")
    result["_ansible_action_level"].as_bool.must_equal(true)

    both = PluginSpecHelper.run("fetch", {"flat" => "true", "src" => prefix + "60", "edst" => "/tmp/x"})
    both["msg"].as_s.must_equal("src and dest are required")
    both["_ansible_action_level"].as_bool.must_equal(true)

    missing_src = PluginSpecHelper.run("fetch", {"flat" => "true", "dest" => "/tmp"})
    missing_src["msg"].as_s.must_equal("src and dest are required")
    missing_src["_ansible_action_level"].as_bool.must_equal(true)
  end
end
