require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/variable_substitutor/variable_lookup"
require "../../src/krikri/variable_substitutor/array_slicer"
require "../../src/krikri/variable_substitutor/hostvars_context"
require "../../src/krikri/krikri_jinja_filters"

describe Krikri::VariableSubstitutor::QuoteScanState do
  it "keeps an escaped quote inside the literal" do
    state = Krikri::VariableSubstitutor::QuoteScanState.new
    state.enter('"').must_equal(true)
    state.feed('a').must_equal(true)
    state.feed('\\').must_equal(true)
    state.feed('"').must_equal(true)
    state.quoted?.must_equal(true)
    state.feed('b').must_equal(true)
    state.feed('"').must_equal(false)
    state.quoted?.must_equal(false)
  end

  it "treats an escaped backslash as escaping only itself" do
    state = Krikri::VariableSubstitutor::QuoteScanState.new
    state.enter('"')
    state.feed('\\')
    state.feed('\\')
    state.feed('"').must_equal(false)
  end

  it "does not enter on a non-quote char" do
    state = Krikri::VariableSubstitutor::QuoteScanState.new
    state.enter('a').must_equal(false)
    state.quoted?.must_equal(false)
  end
end

describe "escaped-quote scanners" do
  it "resolves a default over a str subscript with an escaped-quote key" do
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("xyz")
    v["d"] = JSON.parse(%({"a":1}))
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(s["a\\"]b"] | default("D"))).must_equal("D")
  end

  it "names a dict subscript miss with the backslash-kept key" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"a":1}))
    expr = %(d["a\\"]b"])
    miss = Krikri.dict_attribute_miss_name(expr, v) || raise "expected a dict attribute miss"
    Krikri.miss_type.must_equal("dict")
    Krikri.dict_attribute_miss_message(miss, "dict")
      .must_equal(%(object of type 'dict' has no attribute 'a\\\\"]b'))
  end

  it "names a str subscript miss with the backslash-kept key" do
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("xyz")
    expr = %(s["a\\"]b"])
    miss = Krikri.dict_attribute_miss_name(expr, v) || raise "expected a str attribute miss"
    Krikri.dict_attribute_miss_message(miss, Krikri.miss_type)
      .must_equal(%(object of type 'str' has no attribute 'a\\\\"]b'))
  end

  it "finds the real ternary delimiter after an escaped quote" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%("a\\" if x" if false else "E")).must_equal("E")
  end
  it "keeps an escaped paren inside a call argument" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate("(\"P\") | replace(\"P\", \"x\\\")y\")").must_equal("x\\\")y")
  end

  it "does not split a filter chain on a pipe inside an escaped-quote key" do
    parts = Krikri::VariableSubstitutor::FilterEngine.split_chain(%(s["a\\"]|b"] | default("D")))
    parts.size.must_equal(2)
    parts[0].must_equal(%(s["a\\"]|b"]))
  end

  it "resolves a default whose quoted fallback carries an escaped quote and a plus" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    evaluator.evaluate(%(missing_xyz | default("a\\"+b"))).must_equal(%(a\\"+b))
  end

  it "walks a bracket key holding an escaped quote through VariableLookup" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"a":1}))
    lookup = Krikri::VariableSubstitutor::VariableLookup.new(v)
    lookup.resolve(%(d["a\\"]b"])).must_be_nil
  end

  it "keeps the backslash in an inline span's escaped-quote bracket key" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%q({"a\\\"b":{"c":"OK"}}))
    sub = Krikri::VarSubstitutor.new(vars: v)
    sub.substitute(%q({{ d["a\"b"].c }}), strict: true).must_equal("OK")
    Krikri.strict_undefined_probe_message(%q(d["a\"b"].c), v, decode: false).must_be_nil
  end

  # The probe names the lookup subscript miss itself; its wording comes
  # from the engine hint (the engine unescapes the key), so the
  # backslash is absent here - the full span (consumed_miss_failure)
  # declines lookup expressions entirely, a pre-existing gap for every
  # key, not just escaped ones (issue #3530).
  it "names a lookup-vars subscript miss" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"a":1}))
    failure = Krikri.strict_undefined_probe_failure(%(lookup("vars", "d")["a\\"]b"]), v) ||
              raise "expected a lookup subscript miss"
    failure.message.must_equal(%(object of type 'dict' has no attribute 'a"]b'))
  end
end
