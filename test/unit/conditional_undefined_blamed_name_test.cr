require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/task_executor"

# Issue #3471: ConditionalEvaluator::UndefinedVariableError carries the
# blamed name structurally so consumers classify it without re-parsing
# the rendered message.
describe "ConditionalEvaluator undefined blamed name (issue 3471)" do
  it "records the blamed name at every strict-undefined conditional raise site" do
    vars = Hash(String, JSON::Any).new
    vars["d"] = JSON.parse(%({"ok": 1}))
    vars["version"] = JSON.parse(%({"stderr": "a b"}))

    expect = ->(condition : String, blamed : String) do
      ex = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate(condition, vars, strict: true, raise_undefined: true)
      end
      ex.blamed_name.must_equal(blamed, "condition: #{condition}")
    end

    expect.call("missing_var", "missing_var")
    expect.call("missing_var.attr == 'x'", "missing_var")
    expect.call("d.missing == 1", "missing")
    expect.call("d[k] is defined", "k")
    expect.call("'v' + missing_operand in version.stderr.split(' ')", "missing_operand")
    expect.call("missing_chain | length", "missing_chain")

    whole = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.evaluate_all_template("{{ missing_tpl }}", vars, raise_undefined: true) { }
    end
    whole.blamed_name.must_equal("missing_tpl")

    nested = assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
      Krikri::ConditionalEvaluator.nested_test_value("'a' + missing_nested is string", vars)
    end
    nested.blamed_name.must_equal("missing_nested")
  end

  it "classifies a non-message undefined failure from blamed_name, not the message" do
    structural = Krikri::ConditionalEvaluator::UndefinedVariableError.new(
      "object of type 'dict' has no attribute 'missing'", "missing")
    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(structural).must_equal("missing")

    no_blame = Krikri::ConditionalEvaluator::UndefinedVariableError.new("'nosuchvar3471' is undefined")
    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(no_blame).must_be_nil

    krikri_undef = Krikri::UndefinedVariableError.new(
      "object of type 'dict' has no attribute 'other'", "other")
    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(krikri_undef).must_equal("other")

    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(
      Krikri::UndefinedVariableError.new("'nosuchvar3471' is undefined")
    ).must_be_nil
  end

  it "records blamed_name on direct Krikri raise paths that used to rely on message sniffing" do
    vars = Hash(String, JSON::Any).new

    probe = Krikri.strict_undefined_probe_failure("missing_probe | length", vars) ||
            raise "expected the strict probe to fail"
    probe.message.must_equal("'missing_probe' is undefined")
    probe.blamed_name.must_equal("missing_probe")

    render = Krikri::VariableSubstitutor::JinjaRenderer.strict_render_undefined_failure(
      "{{ missing_render }}", vars) || raise "expected the strict render probe to fail"
    render.message.must_equal("'missing_render' is undefined")
    render.blamed_name.must_equal("missing_render")

    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    block = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("{% if missing_block %}x{% endif %}", strict: true)
    end
    block.blamed_name.must_equal("missing_block")

    lookup = assert_raises(Krikri::UndefinedVariableError) do
      sub.substitute("{{ lookup('file', missing_lookup_term) }}", strict: true)
    end
    lookup.blamed_name.must_equal("missing_lookup_term")

    leaf_vars = {"n" => JSON.parse(%({"a": "{{ nosuch_leaf }}"}))}
    leaf_sub = Krikri::VarSubstitutor.new(vars: leaf_vars, host_name: "h1")
    leaf = assert_raises(Krikri::UndefinedVariableError) do
      leaf_sub.substitute("{{ n.a ~ 'x' }}", strict: true)
    end
    leaf.message.to_s.must_include("'nosuch_leaf' is undefined")
    leaf.blamed_name.must_equal("nosuch_leaf")

    undef = KrikriJinja::StrictUndefined.new("from_undefined", true)
    Krikri.undefined_blamed_name(undef).must_equal("from_undefined")
  end

  it "preserves blamed_name on UndefinedVariableError wrapper subclasses" do
    template = Krikri::TemplateRenderUndefinedError.new(
      "Error while resolving value for 'src': 'missing_tpl' is undefined", "t.j2", "missing_tpl")
    template.blamed_name.must_equal("missing_tpl")

    keyword = Krikri::TaskKeywordError.new("delay", "'missing_kw' is undefined", blamed_name: "missing_kw")
    keyword.blamed_name.must_equal("missing_kw")

    connection = Krikri::ConnectionKeywordError.new("password", "'missing_pw' is undefined", nil, "missing_pw")
    connection.blamed_name.must_equal("missing_pw")

    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(template).must_equal("missing_tpl")
    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(keyword).must_equal("missing_kw")
    Krikri::TaskExecutor::WhenEvaluationError.undefined_name_for(connection).must_equal("missing_pw")
  end
end
