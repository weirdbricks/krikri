require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/jinja_datetime"

describe "datetime text output rendering" do
  it "uses str() space form in mixed-text task argument spans and isoformat for whole spans" do
    vars = {} of String => JSON::Any
    sub = Krikri::VarSubstitutor.new(vars: vars)
    sub.substitute("x{{ '2023-01-01 01:02:03' | to_datetime }}x", strict: true, output: true)
      .must_equal("x2023-01-01 01:02:03x")
    sub.substitute("{{ '2023-01-01 01:02:03' | to_datetime }}", strict: true, output: false)
      .must_equal("2023-01-01T01:02:03")
  end

  it "uses str() space form in template render text for both mixed and whole spans" do
    vars = {} of String => JSON::Any
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.render("x{{ '2023-01-01 01:02:03' | to_datetime }}x")
      .must_equal("x2023-01-01 01:02:03x")
    renderer.render("{{ '2023-01-01 01:02:03' | to_datetime }}")
      .must_equal("2023-01-01 01:02:03")
  end

  it "keeps isoformat for to_json serialization even inside mixed text" do
    vars = {} of String => JSON::Any
    sub = Krikri::VarSubstitutor.new(vars: vars)
    sub.substitute(%(x{{ '2023-01-01 01:02:03' | to_datetime | to_json }}x), strict: true, output: true)
      .must_equal(%(x"2023-01-01T01:02:03"x))
  end

  it "clears the str-output context after an output evaluation raises" do
    vars = {} of String => JSON::Any
    sub = Krikri::VarSubstitutor.new(vars: vars)
    assert_raises(Exception) do
      sub.substitute("x{{ no_such_filter('x') | to_datetime }}x", strict: true, output: true)
    end
    Krikri::JinjaDateTime.str_output?.must_equal(false)
  end
end
