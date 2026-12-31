require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"

describe "Krikri::ConditionalEvaluator (conditional_newline_compare_test.cr)" do
  private def vars
    {
      "out" => JSON.parse(%q({"stdout": "line-one\nline-two"})),
    }
  end

  it "compares registered stdout containing a newline against a \\n literal" do
    Krikri::ConditionalEvaluator.evaluate(
      %q(out.stdout == 'line-one\nline-two'), vars
    ).must_equal(true)
  end
end

describe "Krikri::ConditionalEvaluator (conditional_newline_compare_test.cr: escape decoding)" do
  private def vars2
    {
      "out" => JSON.parse(%q({"stdout": "line-one\nline-two"})),
    }
  end

  it "compares stdout against a literal containing a REAL newline (YAML-decoded)" do
    condition = "out.stdout == 'line-one\nline-two'"
    Krikri::ConditionalEvaluator.evaluate(condition, vars2).must_equal(true)
  end

  it "decodes tab escapes in quoted literals" do
    vars3 = {"s" => JSON.parse(%q({"v": "a\tb"}))}
    Krikri::ConditionalEvaluator.evaluate(%q(s.v == 'a\tb'), vars3).must_equal(true)
  end

  it "decodes escaped backslashes and quotes in quoted literals" do
    vars4 = {"s" => JSON.parse(%q({"v": "a\\b'c\"d"}))}
    Krikri::ConditionalEvaluator.evaluate(%q(s.v == 'a\\b\'c\"d'), vars4).must_equal(true)
  end

  it "decodes hex escapes in quoted literals" do
    vars5 = {"s" => JSON.parse(%q({"v": "A"}))}
    Krikri::ConditionalEvaluator.evaluate(%q(s.v == '\x41'), vars5).must_equal(true)
  end

  it "keeps unknown escape sequences literal" do
    vars6 = {"s" => JSON.parse(%q({"v": "a\\db"}))}
    Krikri::ConditionalEvaluator.evaluate(%q(s.v == 'a\\db'), vars6).must_equal(true)
  end

  it "leaves literals without backslashes untouched" do
    Krikri::ConditionalEvaluator.evaluate(%q(out.stdout == 'plain'), vars2).must_equal(false)
  end
end

describe "Krikri::ConditionalEvaluator (conditional_newline_compare_test.cr: unicode escape decoding)" do
  private def unicode_vars(value_json : String) : Hash(String, JSON::Any)
    parsed = JSON.parse(%Q({"v": #{value_json}})).as_h
    parsed["v"] = JSON::Any.new(Krikri.escape_user_markers(parsed["v"].as_s))
    {"s" => JSON::Any.new(parsed)}
  end

  it "decodes octal escapes in quoted literals" do
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\1'), unicode_vars(%q("\u0001"))).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\0'), unicode_vars(%q("\u0000"))).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\7'), unicode_vars(%q("\u0007"))).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\101'), unicode_vars(%q("A"))).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\377'), unicode_vars(%q("\u00ff"))).must_equal(true)
  end

  it "decodes named unicode escapes in quoted literals" do
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\N{GREEK SMALL LETTER ALPHA}'), unicode_vars(%q("\u03b1"))).must_equal(true)
  end

  it "decodes long unicode escapes in quoted literals" do
    Krikri::ConditionalEvaluator.evaluate(
      %q(s.v == '\U00000041'), unicode_vars(%q("A"))).must_equal(true)
  end

  it "raises a syntax error for truncated hex escapes" do
    ex = assert_raises(Krikri::ConditionalEvaluator::StringEscapeError) do
      Krikri::ConditionalEvaluator.evaluate(%q('\x4' == '\x4'), {} of String => JSON::Any)
    end
    ex.message.must_equal("truncated \\xXX escape\n  line 1: 'unicodeescape' codec can't decode bytes in position 0-2: truncated \\xXX escape")
  end

  it "raises a syntax error for truncated unicode escapes" do
    ex = assert_raises(Krikri::ConditionalEvaluator::StringEscapeError) do
      Krikri::ConditionalEvaluator.evaluate(%q('\u004' == '\u004'), {} of String => JSON::Any)
    end
    ex.message.must_equal("truncated \\uXXXX escape\n  line 1: 'unicodeescape' codec can't decode bytes in position 0-4: truncated \\uXXXX escape")
  end
end
