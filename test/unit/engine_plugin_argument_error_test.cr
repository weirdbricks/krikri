require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/krikri_jinja_filters"

# The krikri-jinja engine rejects invalid filter/test arguments with
# Python-style TypeErrors (FT-003/005/006/018/028). krikri must surface them
# through ansible's plugin-failure wording and must never let the hand-rolled
# FilterEngine fallback silently ignore the rejected argument and return a
# wrong value.
describe "engine filter/test argument-validation failures" do
  it "wraps join's unknown keyword as ansible.builtin.join without falling back" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      evaluator.evaluate(%(['a', 'b'] | join(sep=',')))
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    evaluator.evaluate(%(['a', 'b'] | join(','))).must_equal("a,b")
  end

  it "wraps replace's non-integer count as ansible.builtin.replace without falling back" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      evaluator.evaluate(%('abc' | replace('a', 'x', 'y')))
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.replace' failed: 'str' object cannot be interpreted as an integer")
    evaluator.evaluate(%('abc' | replace('a', 'x'))).must_equal("xbc")
  end

  it "wraps default's extra positional argument with ansible_default's function name" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      evaluator.evaluate(%('x' | default('d', true, 'extra')))
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.default' failed: ansible_default() takes from 1 to 3 positional arguments but 4 were given")
    d_err = assert_raises(Krikri::FilterPluginError) do
      evaluator.evaluate(%('x' | d('d', true, 'extra')))
    end
    d_err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.d' failed: ansible_default() takes from 1 to 3 positional arguments but 4 were given")
    evaluator.evaluate(%('x' | default('d'))).must_equal("x")
  end

  it "wraps first's extra positional argument as ansible.builtin.first" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      evaluator.evaluate("[1, 2] | first(2)")
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.first' failed: sync_do_first() takes 2 positional arguments but 3 were given")
    evaluator.evaluate("[1, 2] | first").must_equal("1")
  end

  it "wraps odd's extra argument as a test plugin failure without falling back" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::TestPluginError) do
      evaluator.evaluate("1 is odd(5)")
    end
    err.message.to_s.must_equal(
      "The test plugin 'ansible.builtin.odd' failed: test_odd() takes 1 positional argument but 2 were given")
    err.cause_text.must_be_nil
    evaluator.evaluate("1 is odd").must_equal("True")
  end

  it "surfaces the same failures through ConditionalEvaluator when: expressions" do
    vars = Hash(String, JSON::Any).new
    filter_err = assert_raises(Krikri::FilterPluginError) do
      Krikri::ConditionalEvaluator.evaluate("['a', 'b'] | join(sep=',') == 'ab'", vars)
    end
    filter_err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    test_err = assert_raises(Krikri::TestPluginError) do
      Krikri::ConditionalEvaluator.evaluate("1 is odd(5)", vars)
    end
    test_err.message.to_s.must_equal(
      "The test plugin 'ansible.builtin.odd' failed: test_odd() takes 1 positional argument but 2 were given")
  end

  it "surfaces the same failures through JinjaRenderer template rendering" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      renderer.render("{{ ['a', 'b'] | join(sep=',') }}")
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.join' failed: sync_do_join() got an unexpected keyword argument 'sep'")
    test_err = assert_raises(Krikri::TestPluginError) do
      renderer.render("{{ 1 is odd(5) }}")
    end
    test_err.message.to_s.must_equal(
      "The test plugin 'ansible.builtin.odd' failed: test_odd() takes 1 positional argument but 2 were given")
  end

  it "names the INNER filter for map's stray attribute kwarg (issue #3819)" do
    # map('upper', attribute='a'): the positional filter argument takes
    # precedence over the attribute kwarg (Jinja's prepare_map), so the
    # failure is upper's own binding TypeError - the plugin name in the
    # wrapper must be the inner filter, not map. The source scan finds no
    # `| upper` call, so the signature table's fallback names it.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::FilterPluginError) do
      renderer.evaluate_value_typed!("[{'a':'x'}] | map('upper', attribute='a') | list")
    end
    err.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.upper' failed: do_upper() got an unexpected keyword argument 'attribute'")
  end
end

# TF-030: the engine keeps a literal numeric string dict key distinct from an
# integer key. The hand-rolled subscript path used to match the plain "1" key
# before the engine's strict miss could surface.
describe "dict integer-subscript fidelity (TF-030)" do
  it "raises ansible's dict attribute miss for an integer key against a string key" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    err = assert_raises(Krikri::UndefinedVariableError) do
      evaluator.evaluate("{'1': 'str-key'}[1]")
    end
    err.message.to_s.must_equal("object of type 'dict' has no attribute 1")
    evaluator.evaluate("{'1': 'str-key'}['1']").must_equal("str-key")
    evaluator.evaluate("{1: 'a'}[1]").must_equal("a")
  end

  it "keeps plain string keys distinct from integer subscripts (2.21.6)" do
    vars = {
      "d" => JSON.parse(%({"7": "seven", "10": "ten"})),
    }
    lookup = Krikri::VariableSubstitutor::VariableLookup.new(vars)
    lookup.indexed("d[10]").must_equal("undefined")
    lookup.indexed("d['10']").must_equal("ten")
    lookup.indexed("d['7']").must_equal("seven")
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    renderer.render("{{ d['10'] }}").must_equal("ten")
  end
end
