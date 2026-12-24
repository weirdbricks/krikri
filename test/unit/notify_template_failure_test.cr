require "../minitest_helper"
require "../../src/krikri/task_executor"

# Issues #3496 and #3495: the rescues that turn a failed template into
# ansible's wording (a notify: value, a templated handler name) only
# catch template FAILURES. Everything else is a bug in krikri and must
# propagate, so the predicate that decides it is pinned here.
describe "Krikri::TaskExecutor.template_failure? (issues #3496, #3495)" do
  it "counts an undefined name as a template failure" do
    Krikri::TaskExecutor.template_failure?(Krikri::UndefinedVariableError.new("'x' is undefined")).must_equal(true)
  end

  it "counts an unknown filter, and a filter that fails, as template failures" do
    unknown = Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError.new("No filter named 'x'.")
    failed = Krikri::VariableSubstitutor::FilterEngine::FilterFailureError.new("The filter plugin 'ansible.builtin.from_json' failed: Expecting value")
    Krikri::TaskExecutor.template_failure?(unknown).must_equal(true)
    Krikri::TaskExecutor.template_failure?(failed).must_equal(true)
  end

  it "counts a template syntax error and a krikri-jinja template error as template failures" do
    syntax = Krikri::VariableSubstitutor::TemplateSyntaxError.new("Syntax error in template: unexpected 'end of print statement'")
    jinja = KrikriJinja::TemplateError.new("unknown filter \"x\"", 1)
    Krikri::TaskExecutor.template_failure?(syntax).must_equal(true)
    Krikri::TaskExecutor.template_failure?(jinja).must_equal(true)
  end

  it "counts a filter or test plugin argument failure as a template failure" do
    Krikri::TaskExecutor.template_failure?(Krikri::FilterPluginError.new("The filter plugin 'ansible.builtin.join' failed: bad", "bad")).must_equal(true)
    Krikri::TaskExecutor.template_failure?(Krikri::TestPluginError.new("The test plugin 'x' failed: bad", nil)).must_equal(true)
  end

  it "does not count a programming error" do
    Krikri::TaskExecutor.template_failure?(NilAssertionError.new("nil")).must_equal(false)
    Krikri::TaskExecutor.template_failure?(IndexError.new("index out of bounds")).must_equal(false)
    Krikri::TaskExecutor.template_failure?(Exception.new("bug")).must_equal(false)
  end
end
