require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/krikri_jinja_filters"

# Ansible hands each query()/lookup() term to the plugin as the Jinja
# expression's own VALUE. krikri rendered the term to text and then re-typed
# that text by its own shape, so `manala_php_version|string` (the role default
# `~`, so the `string` filter's "None") reached the plugin as a real None and
# crashed manala.php's own manala_php_packages lookup with Python's
# `can only concatenate str (not "NoneType") to str` (issue #2131).
describe "Krikri::VariableSubstitutor::ExpressionEvaluator lookup term typing (lookup_term_string_filter_test.cr)" do
  it "keeps a `| string`-filtered None term the string \"None\"" do
    v = Hash(String, JSON::Any).new
    v["manala_php_version"] = JSON::Any.new(nil)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("query('list', manala_php_version|string)").must_equal(%(["None"]))
  end

  it "keeps a `| string`-filtered number term its digits text" do
    v = Hash(String, JSON::Any).new
    v["manala_php_version"] = JSON::Any.new(7.4)
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("query('list', manala_php_version|string)").must_equal(%(["7.4"]))
  end

  it "keeps a variable holding container-shaped text that string" do
    v = Hash(String, JSON::Any).new
    v["packages"] = JSON::Any.new(%(['a','b']))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("query('list', packages)").must_equal(%(["['a','b']"]))
  end

  it "still passes a genuine None and a real list term natively" do
    v = Hash(String, JSON::Any).new
    v["nothing"] = JSON::Any.new(nil)
    v["packages"] = JSON.parse(%(["a","b"]))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)

    evaluator.evaluate("query('list', nothing)").must_equal("[null]")
    evaluator.evaluate("query('list', packages)").must_equal(%([["a","b"]]))
  end
end
