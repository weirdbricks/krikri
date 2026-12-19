require "../minitest_helper"
require "../../src/krikri/unknown_filter"

describe "UnknownFilter shared helper" do
  it "extracts a filter name from an engine unknown-filter error and ignores other failures" do
    filter_error = KrikriJinja::TemplateError.new("unknown filter \"isnone\"", 1)
    Krikri::UnknownFilter.name_from_engine_error(filter_error).must_equal("isnone")

    test_error = KrikriJinja::TemplateError.new("unknown test \"list\"", 1)
    Krikri::UnknownFilter.name_from_engine_error(test_error).must_be_nil
  end

  it "words compile, soft-frame render and expression failures from the one detail" do
    Krikri::UnknownFilter.detail("x").must_equal("No filter named 'x'.")
    Krikri::UnknownFilter.compile_wording("x").must_equal("Syntax error in template: No filter named 'x'.")
    Krikri::UnknownFilter.render_wording("x").must_equal("Error rendering template: No filter named 'x' found.")
    Krikri::UnknownFilter.wording("x", true).must_equal(Krikri::UnknownFilter.compile_wording("x"))
    Krikri::UnknownFilter.wording("x", false).must_equal(Krikri::UnknownFilter.render_wording("x"))
    Krikri::UnknownFilter.expression_wording("x").must_equal("Syntax error in expression: No filter named 'x'.")
  end

  it "retries across each unknown filter a render names until its role-local plugin is loaded" do
    first = KrikriJinja::TemplateError.new("unknown filter \"islist\"", 1)
    second = KrikriJinja::TemplateError.new("unknown filter \"isnone\"", 1)
    loaded = [] of String
    ensure_filter = ->(name : String) do
      loaded << name
      !name.starts_with?("bogus")
    end
    ensure_test = ->(_name : String) { false }
    attempts = 0
    outcome = Krikri::UnknownFilter.retry_render(first, ensure_filter, ensure_test) do
      attempts += 1
      attempts == 1 ? raise(second) : "rendered"
    end
    outcome.success?.must_equal(true)
    outcome.value.must_equal("rendered")
    loaded.must_equal(["islist", "isnone"])
  end

  it "returns the last unresolved unknown filter for the caller's wording" do
    error = KrikriJinja::TemplateError.new("unknown filter \"bogus\"", 1)
    outcome = Krikri::UnknownFilter.retry_render(
      error,
      ->(_name : String) { false },
      ->(_name : String) { false }
    ) { "never" }
    outcome.success?.must_equal(false)
    Krikri::UnknownFilter.name_from_engine_error(outcome.unwrap_error).must_equal("bogus")
  end
end
