require "../minitest_helper"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/krikri_jinja_lookups"
require "../../src/krikri/krikri_jinja_filters"

# Issue #3796: lookup('template', ...) must propagate an unknown
# `is <test>` name inside the looked-up file as ansible's hard
# template-syntax failure - real compiles the file and the
# TemplateAssertionError unwinds out of the lookup plugin - never
# degrade to the literal "undefined" string the generic lookup-failure
# rescue returned (the task then SUCCEEDED with msg: "undefined").
# The re-raised error carries the template FILE and the engine error's
# LINE so the finalization chain's innermost stanza Origins at the
# file's line+caret (live-verified vs ansible-core 2.21.6); the
# DIRECT expression's wording is unchanged.
describe "lookup('template', unknown test)" do
  private def template_file(name : String, content : String) : String
    dir = PluginSpecHelper.tmp_path("lookup_template_unknown_test_spec")
    Dir.mkdir_p(dir)
    path = File.join(dir, name)
    File.write(path, content)
    path
  end

  private def evaluator
    Krikri::VariableSubstitutor::ExpressionEvaluator.new({} of String => JSON::Any)
  end

  it "raises the unknown-test error instead of rendering \"undefined\"" do
    path = template_file("t.j2", "{{ 1 is bogus }}\n")
    error = assert_raises(Krikri::VariableSubstitutor::UnknownTestError) do
      evaluator.evaluate("lookup('template', '#{path}')")
    end
    error.message.must_equal("No test named 'bogus'.")
  end

  it "attaches the looked-up file and the engine error's line" do
    path = template_file("origin.j2", "plain text\n{{ 1 is bogus }}\n")
    error = assert_raises(Krikri::VariableSubstitutor::UnknownTestError) do
      evaluator.evaluate("lookup('template', '#{path}')")
    end
    error.template_origin.must_equal(path)
    error.template_origin_line.must_equal(2)
  end

  it "keeps the direct expression's own failure unchanged" do
    # The direct `{{ 1 is bogus }}` task param already matched real
    # ansible (the param-substitution rescue's TemplateSyntaxErrorText
    # wrap); the lookup fix must not alter that path's wording.
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "No test named 'bogus'.") do
      Krikri::ConditionalEvaluator.evaluate("1 is bogus", {} of String => JSON::Any)
    end
  end
end
