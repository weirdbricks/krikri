require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/krikri_jinja_filters"

# OT-012: division/modulo by zero must raise CPython's ZeroDivisionError
# text (not render Infinity), both through the hand-rolled operator path
# and when the engine delegates/renders it directly (v1.3.1).
private ZERO_CASES = {
  "1 / 0"    => "division by zero",
  "0 / 0"    => "division by zero",
  "1.0 / 0"  => "float division by zero",
  "1 / 0.0"  => "float division by zero",
  "1 // 0"   => "integer division or modulo by zero",
  "1.0 // 0" => "float floor division by zero",
  "1 % 0"    => "integer modulo by zero",
  "1.0 % 0"  => "float modulo by zero",
}

describe "zero division wording (OT-012)" do
  it "raises CPython's message from the hand-rolled operator path" do
    ZERO_CASES.each do |expression, expected|
      sub = Krikri::VarSubstitutor.new(vars: {} of String => JSON::Any)
      err = assert_raises(Krikri::PlusMinusOperandError) { sub.substitute("{{ #{expression} }}") }
      err.message.must_equal(expected)
      err.template_text.must_equal("Error rendering template: #{expected}")
    end
  end

  it "keeps the engine's own TemplateError wording and maps it to Error rendering template" do
    ZERO_CASES.each do |expression, expected|
      err = assert_raises(KrikriJinja::TemplateError) { KrikriJinja.render("{{ #{expression} }}") }
      err.raw_message.must_equal(expected)
      Krikri.template_type_error_wording(expected).must_equal("Error rendering template: #{expected}")
    end
  end

  it "still renders non-zero division and modulo results" do
    KrikriJinja.render("{{ 10 / 4 }}").must_equal("2.5")
    KrikriJinja.render("{{ 7 // 2 }}").must_equal("3")
    KrikriJinja.render("{{ 7 % 3 }}").must_equal("1")
  end
end
