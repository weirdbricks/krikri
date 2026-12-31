require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/conditional_evaluator"

# An unknown `is <test>` TEST name must hard-fail with Jinja2/
# ansible-core's own wording ("No test named 'X'.", a compile-time
# TemplateAssertionError - the test set is validated before any call is
# attempted), never silently evaluate as if it were a real test. There
# is a `list` FILTER and an `is iterable` test, but NO `is list` TEST.
# Found via sunfoxcz.dkim (round 74502): its first `fail:` task's when:
# list is [dkim_domains is not defined, dkim_domains is not list];
# Ansible fails immediately with "Syntax error in expression: No test
# named 'list'.", while here the first clause was already False, the
# short-circuit never reached the invalid clause, and the role ran 6
# tasks deep before failing elsewhere. Previously the error, when it
# WAS reached, was also mislabeled - the engine's unknown-TEST error was
# mapped onto the filter wording as "No filter named 'unknown'."
describe "unknown test names hard-fail like Jinja2/Ansible" do
  private def vars
    {
      "lst"          => JSON.parse(%(["a", "b"])),
      "dkim_domains" => JSON.parse(%(["example.com"])),
    } of String => JSON::Any
  end

  private def sub
    Krikri::VarSubstitutor.new(vars: vars, host_name: "h")
  end

  it "raises for `x is list` in a conditional, with Ansible's exact wording" do
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "No test named 'list'.") do
      Krikri::ConditionalEvaluator.evaluate(%(lst is list), vars)
    end
  end

  it "raises for `is not list` in a conditional" do
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "No test named 'list'.") do
      Krikri::ConditionalEvaluator.evaluate(%(lst is not list), vars)
    end
  end

  it "raises at COMPILE time even when and/short-circuiting never reaches the invalid clause" do
    # The exact sunfoxcz.dkim shape: the first clause is already False,
    # but Jinja resolves every test name in the whole expression
    # when it compiles the template - the task must fail, not skip.
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "No test named 'list'.") do
      Krikri::ConditionalEvaluator.evaluate(
        %(dkim_domains is not defined and dkim_domains is not list), vars)
    end
  end

  it "raises for an unknown test through the lenient the Jinja engine render path too" do
    # Previously mislabeled "No filter named 'unknown'." - the engine's
    # unknown-TEST error wording wasn't recognized, so it fell into the
    # generic unknown-filter mapping with a discarded name.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars)
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "Error rendering template: No test named 'list' found.") do
      renderer.render(%({% if lst is list %}yes{% endif %}))
    end
  end

  it "keeps the soft-frame wording for an unknown test in a custom-delimiter template" do
    # Issue #3797: a `#jinja2:` custom-delimiter template carries no
    # `{{`/`{%`/`{#`, so the compile-time test classification used to
    # parse it as a bare expression, fail, and its bare rescue returned
    # true - the compile-time wording "No test named 'bogus'." - for a
    # test inside an if block's SOFT frame, where real reports the
    # render-time wording. The classification must parse the text with
    # the renderer's own lexer options. (End-to-end via
    # lookup('template', ...) is masked until #3796's lookup propagation
    # lands; this drives the classification path directly.)
    options = KrikriJinja::LexerOptions.new(
      block_start: "[%", block_end: "%]",
      var_start: "[[", var_end: "]]",
      comment_start: "[#", comment_end: "#]",
      trim_blocks: true
    )
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars, lexer_options: options)
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "Error rendering template: No test named 'bogus' found.") do
      renderer.render_strict!(%([% if true %][[ 1 is bogus ]][% endif %]))
    end
  end

  it "keeps the compile-time wording for an unknown test OUTSIDE any soft frame in a custom-delimiter template" do
    # The frame rule is unchanged: a top-level unknown test in a
    # custom-delimiter template is still resolved at compile time, so
    # the strict wording stays "No test named 'bogus'." there.
    options = KrikriJinja::LexerOptions.new(
      block_start: "[%", block_end: "%]",
      var_start: "[[", var_end: "]]",
      comment_start: "[#", comment_end: "#]",
      trim_blocks: true
    )
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(vars, lexer_options: options)
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError,
      "No test named 'bogus'.") do
      renderer.render_strict!(%([[ 1 is bogus ]]))
    end
  end

  it "still accepts implemented `is` tests through the same paths" do
    Krikri::ConditionalEvaluator.evaluate(%(lst is iterable), vars).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(%(lst is not string), vars).must_equal(true)
    Krikri::ConditionalEvaluator.evaluate(%(lst is sequence), vars).must_equal(true)
    sub.substitute(%({% if lst is iterable %}yes{% else %}no{% endif %})).must_equal("yes")
  end
end
