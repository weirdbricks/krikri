require "../minitest_helper"
require "file_utils"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/variable_substitutor/jinja_renderer"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/conditional_evaluator"

# In real, a false else-less inline conditional is Jinja2's base Undefined
# carrying the no-else hint (jinja2/compiler.py's cond_expr_undefined call).
# ansible treats that value differently from the marker an unresolved name
# yields: `default` does not coalesce it, a converting filter fails with the
# filter plugin wrapper, and variable storage refuses it outright. All
# live-verified against ansible-core 2.21.6 (issue #2916).
describe "A false else-less inline conditional (issue #2916)" do
  it "renders as empty inside mixed text" do
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)
    sub.substitute(%(pre{{ Missing_Enabled if false }}post), strict: true).must_equal("prepost")
    sub.substitute(%(pre{{ (Missing_Enabled if false) }}post), strict: true).must_equal("prepost")
  end

  it "is not coalesced by default, so it still renders empty" do
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)
    sub.substitute(%(pre{{ ("A" if false) | default("D") }}post), strict: true).must_equal("prepost")
  end

  it "fails a converting filter with ansible's filter plugin wrapper" do
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)
    error = assert_raises(Krikri::FilterPluginError) do
      sub.substitute(%(pre{{ (Missing_Enabled if false) | int }}post), strict: true)
    end
    error.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.int' failed: the inline if-expression " \
      "on line 1 evaluated to false and no else section was defined.")
  end

  it "refuses variable storage even though it renders empty" do
    v = Hash(String, JSON::Any).new
    sub = Krikri::VarSubstitutor.new(vars: v)
    ["{{ (Missing_Enabled if false) }}",
     "{{ Missing_Enabled if false }}",
     "{{ (Missing_Enabled if false) | default('D') }}"].each do |template|
      error = assert_raises(Krikri::UndefinedVariableError) do
        sub.substitute(template, strict: true)
      end
      error.message.to_s.must_equal(
        "Error rendering template: Type 'Undefined' is unsupported for variable storage.")
    end
  end
end

# A variable whose STORED value is a false else-less inline conditional stays
# Jinja's Undefined at its use site, not the empty string its text render
# produces (issue #2889, live-verified vs ansible-core 2.21.6).
describe "A stored variable holding a false else-less inline conditional (issue #2889)" do
  it "stays undefined and reports its base Undefined type" do
    sub = stored_cond_expr_substitutor
    sub.substitute("{{ v is defined }}", strict: true).must_equal("False")
    sub.substitute("{{ v | type_debug }}", strict: true).must_equal("Undefined")
  end

  it "renders as empty inside mixed text" do
    sub = stored_cond_expr_substitutor
    sub.substitute("pre{{ v }}post", strict: true).must_equal("prepost")
  end

  it "fails a converting filter with the filter plugin wrapper" do
    sub = stored_cond_expr_substitutor
    error = assert_raises(Krikri::FilterPluginError) do
      sub.substitute("{{ v | int }}", strict: true)
    end
    error.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.int' failed: the inline if-expression " \
      "on line 1 evaluated to false and no else section was defined.")
  end

  it "fails to_json with the tagless profile rejection" do
    sub = stored_cond_expr_substitutor
    error = assert_raises(Krikri::FilterPluginError) do
      sub.substitute("{{ v | to_json }}", strict: true)
    end
    error.message.to_s.must_equal(
      "The filter plugin 'ansible.builtin.to_json' failed: Object of type 'Undefined' " \
      "is not JSON serializable by the 'tagless' profile.")
  end

  it "refuses variable storage through default()" do
    sub = stored_cond_expr_substitutor
    error = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("{{ v | default('x') }}", strict: true)
    end
    error.message.to_s.must_equal(
      "Error rendering template: Type 'Undefined' is unsupported for variable storage.")
  end

  it "keeps the bool filter's false result" do
    sub = stored_cond_expr_substitutor
    sub.substitute("{{ v | bool }}", strict: true).must_equal("False")
  end
end

# The role niall_byrne.ansible_role_osx_defaults gates include_tasks on
# `when: Configure_X | bool` where Configure_X is a role var holding a false
# else-less inline conditional. Its chain-source strict probe re-renders that
# stored value only to detect a missing name; the bool filter consumes the
# Undefined and answers False (live-verified vs ansible-core 2.21.6, issue
# #2939).
describe "A stored else-less conditional consumed by a when filter (issue #2939)" do
  it "lets bool consume the Undefined instead of refusing storage" do
    vars = {"v" => JSON::Any.new("{{ Missing_Enabled if Missing_Enabled|default('')|length > 0 }}")}
    Krikri::ConditionalEvaluator.evaluate("v | bool", vars, strict: true, raise_undefined: true).must_equal(false)
  end

  it "keeps the storage refusal for a first filter that does not consume Undefined" do
    vars = {"v" => JSON::Any.new("{{ Missing_Enabled if Missing_Enabled|default('')|length > 0 }}")}
    ["mandatory", "basename", "split(',')"].each do |filter|
      error = assert_raises(Exception) do
        Krikri::ConditionalEvaluator.evaluate("v | #{filter} == 'x'", vars, strict: true, raise_undefined: true)
      end
      error.message.to_s.must_include("unsupported for variable storage")
    end
  end

  it "keeps the chain-source probe strict for a value bottoming out at a missing name" do
    vars = {"v" => JSON::Any.new("{{ missing_name }}")}
    error = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.evaluate("v | bool", vars, strict: true, raise_undefined: true)
    end
    error.message.to_s.must_equal("'missing_name' is undefined")
  end
end

private def stored_cond_expr_substitutor
  vars = {"v" => JSON::Any.new("{{ Missing_Enabled if Missing_Enabled|default('')|length > 0 }}")}
  Krikri::VarSubstitutor.new(vars: vars)
end
