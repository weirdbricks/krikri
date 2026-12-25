require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"

# Ansible's `vars` magic variable - a dict of every variable in
# scope. Most Ansible uses are membership tests rather than value reads:
# `prometheus.prometheus`'s own preflight does
#
#   __common_parent_role_short_name ~ '_skip_install' not in vars
#
# which crystal failed with "'vars' is undefined", stopping that role at
# task 6 while ansible-playbook completed all 33 (round 198). That
# blocked the whole prometheus.prometheus collection.
#
# The Jinja engine path already synthesised a `vars` dict; the hand-rolled
# ConditionalEvaluator - which is what `when:`/`assert:` go through -
# did not. TaskExecutor#build_vars_context now puts a real `vars` key in
# the context so both evaluators see the same thing.
describe "vars magic variable" do
  private def vars
    {
      "my_thing" => JSON::Any.new("present"),
      "prefix"   => JSON::Any.new("my"),
    }
  end

  # `vars` as the executor now builds it: the context plus a copy of itself
  # that stops one level down, matching ansible-core 2.21.6.
  private def context_with_vars
    snapshot = Hash(String, JSON::Any).new
    vars.each { |k, v| snapshot[k] = v }
    outer = snapshot.dup
    outer["vars"] = JSON::Any.new(snapshot)
    vars.merge({"vars" => JSON::Any.new(outer)})
  end

  it "answers membership for a variable that exists" do
    Krikri::ConditionalEvaluator.evaluate("'my_thing' in vars", context_with_vars).must_equal(true)
  end

  it "answers membership for one that does not" do
    Krikri::ConditionalEvaluator.evaluate("'definitely_absent' in vars", context_with_vars).must_equal(false)
    Krikri::ConditionalEvaluator.evaluate("'definitely_absent' not in vars", context_with_vars).must_equal(true)
  end

  it "handles the concatenated form the prometheus collection uses" do
    # `prefix ~ '_thing'` builds the name at runtime - this is the exact
    # shape that surfaced the bug.
    Krikri::ConditionalEvaluator.evaluate("prefix ~ '_thing' in vars", context_with_vars).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate("prefix ~ '_absent' not in vars", context_with_vars).must_equal(true)
  end

  it "contains itself exactly one level deep" do
    # ansible-core 2.21.6: both `'vars' in vars` and `vars['vars'] is
    # defined` are true, while `vars['vars']['vars']` is undefined - the
    # nested copy is the scope without the key itself. (The test this
    # replaced recorded 2.19.4 answering False; 2.21.6 is the version this
    # repo pins.) buluma.debug's `debug: var=vars` (#2284) printed that
    # second copy.
    Krikri::ConditionalEvaluator.evaluate("'vars' in vars", context_with_vars).must_equal(true)
    outer = context_with_vars["vars"].as_h
    outer.has_key?("vars").must_equal(true)
    outer["vars"].as_h.has_key?("vars").must_equal(false)
    outer["vars"].as_h.size.must_equal(outer.size - 1)
  end
end
