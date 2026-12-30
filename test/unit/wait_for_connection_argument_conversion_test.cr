require "../minitest_helper"
require "../../src/krikri/param_sentinels"

# wait_for_connection (issue #2567) converts its four numeric args with
# Python's int() over the YAML type the playbook wrote, then hands the
# negative-delay / non-positive-timeout / timedelta-overflow shapes back as
# the exception text real's action plugin lets escape. These pin the shared
# conversion helper and the plugin's own failure strings; the playbook-level
# ordering (option rejection, check-mode skip, async refusal) is pinned by
# the divergence corpus case 2567-wait-for-connection-argument-conversions.
describe "wait_for_connection Python int() argument conversion" do
  it "converts the native YAML types int() accepts" do
    Krikri.python_int_arg(nil, 600).must_equal({600_i128, nil})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "true", 0).must_equal({1_i128, nil})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "false", 0).must_equal({0_i128, nil})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "1.9", 0).must_equal({1_i128, nil})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "-1.9", 0).must_equal({-1_i128, nil})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "42", 0).must_equal({42_i128, nil})
  end

  it "accepts Python's string int() grammar, underscores included" do
    {"5" => 5_i128, " 5 " => 5_i128, "+5" => 5_i128, "-5" => -5_i128,
     "1_0" => 10_i128, "1_0_0" => 100_i128}.each do |text, expected|
      Krikri.python_int_arg(text, 0).must_equal({expected, nil})
    end
    {"_1", "1_", "1__0", "0x10", "1.5", "", " ", "1 2"}.each do |text|
      value, error = Krikri.python_int_arg(text, 0)
      value.must_be_nil
      error.must_equal("invalid literal for int() with base 10: '#{text}'")
    end
  end

  it "accepts Unicode decimal digits and whitespace like CPython int()" do
    {"١٢" => 12_i128, "\u00a01\u00a0" => 1_i128, "１２" => 12_i128,
     "१२" => 12_i128, "+١_٢" => 12_i128, "-١٢" => -12_i128}.each do |text, expected|
      Krikri.python_int_arg(text, 0).must_equal({expected, nil})
    end
    # U+001C..1F are str.isspace() but not int() whitespace, and category No
    # digits (superscript two) are not decimal digits.
    {"\u001c1\u001c", "²"}.each do |text|
      value, error = Krikri.python_int_arg(text, 0)
      value.must_be_nil
      error.must_equal("invalid literal for int() with base 10: '#{text}'")
    end
  end

  it "reports int()'s TypeError for null and container values" do
    Krikri.python_int_arg(Krikri::NONE_SENTINEL, 0).must_equal(
      {nil, "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'"})
    # A literal YAML list arrives with its members marked; a whole-span
    # template list arrives as the native value.
    Krikri.python_int_arg(Krikri::NON_STRING_MEMBER_PREFIX + "1", 0).must_equal(
      {nil, "int() argument must be a string, a bytes-like object or a real number, not '_AnsibleTaggedList'"})
    Krikri.python_int_arg(Krikri::NON_STRING_PARAM_PREFIX + "[1]", 0).must_equal(
      {nil, "int() argument must be a string, a bytes-like object or a real number, not '_AnsibleTaggedList'"})
  end

  it "keeps values Python accepts but Int128 cannot hold past every bound" do
    value, error = Krikri.python_int_arg("9" * 40, 0)
    error.must_be_nil
    value.must_equal(Int128::MAX)
    value, error = Krikri.python_int_arg("-" + "9" * 40, 0)
    error.must_be_nil
    value.must_equal(Int128::MIN)
  end

  it "reads timedelta.seconds as whole seconds after whole days" do
    Krikri.python_timedelta_seconds(65.seconds).must_equal(65)
    Krikri.python_timedelta_seconds(3_661.seconds).must_equal(3_661)
    Krikri.python_timedelta_seconds(86_399.seconds).must_equal(86_399)
    Krikri.python_timedelta_seconds(86_465.seconds).must_equal(65)
  end

  it "fails a non-positive timeout with the helper's UnboundLocalError text" do
    {"0", "-1"}.each do |timeout|
      result = PluginSpecHelper.run("wait_for_connection", {
        "connect_timeout" => "5", "delay" => "0", "sleep" => "1", "timeout" => timeout,
      })

      truthy?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["msg"].as_s.must_equal("Task failed: cannot access local variable 'error' where it is not associated with a value")
    end
  end

  it "fails a negative delay with time.sleep's ValueError text" do
    result = PluginSpecHelper.run("wait_for_connection", {
      "connect_timeout" => "5", "delay" => "-2", "sleep" => "1", "timeout" => "5",
    })

    truthy?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("Task failed: sleep length must be non-negative")
  end

  it "fails an explicit null numeric arg with int(None)'s TypeError text" do
    result = PluginSpecHelper.run("wait_for_connection", {
      "connect_timeout" => "5", "delay" => "0", "sleep" => "1", "timeout" => Krikri::NONE_SENTINEL,
    })

    truthy?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("Task failed: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
  end

  it "accepts native bool/float and underscored string timeouts" do
    [
      Krikri::NON_STRING_PARAM_PREFIX + "true",
      Krikri::NON_STRING_PARAM_PREFIX + "1.9",
      "1_0",
    ].each do |timeout|
      result = PluginSpecHelper.run("wait_for_connection", {
        "connect_timeout" => "5", "delay" => "0", "sleep" => "1", "timeout" => timeout,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["elapsed"].as_i.must_equal(0)
    end
  end

  it "fails timedelta's own overflows exactly like CPython" do
    # The C-int day-count conversion trips first at 2^31 days, then the
    # 999999999-day range check.
    result = PluginSpecHelper.run("wait_for_connection", {
      "timeout" => "999999999999999",
    })
    result["msg"].as_s.must_equal("Task failed: Python int too large to convert to C int")

    result = PluginSpecHelper.run("wait_for_connection", {
      "timeout" => "100000000000000",
    })
    result["msg"].as_s.must_equal("Task failed: days=1157407407; must have magnitude <= 999999999")

    # The negative bound mirrors the positive one: exactly
    # -(999999999 days + 1 day) in seconds is a valid timedelta, so the
    # datetime-range check reports first (verified vs CPython)...
    result = PluginSpecHelper.run("wait_for_connection", {
      "timeout" => "-86399999913600",
    })
    result["msg"].as_s.must_equal("Task failed: date value out of range")

    # ...and one second further down the day count is -1000000000.
    result = PluginSpecHelper.run("wait_for_connection", {
      "timeout" => "-86399999913601",
    })
    result["msg"].as_s.must_equal("Task failed: days=-1000000000; must have magnitude <= 999999999")
  end
end
