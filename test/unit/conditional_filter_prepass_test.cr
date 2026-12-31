require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"

private def vars(hash : Hash(String, JSON::Any::Type)) : Hash(String, JSON::Any)
  result = Hash(String, JSON::Any).new
  hash.each { |k, v| result[k] = JSON::Any.new(v) }
  result
end

private def empty_vars : Hash(String, JSON::Any)
  Hash(String, JSON::Any).new
end

# Compile-time filter-name validation in ConditionalEvaluator - a `when:`
# must hard-fail a filter name neither engine implements even when
# short-circuit evaluation never reaches the clause using it (Jinja
# resolves every filter name in the whole expression at compile time).
# Found via jriguera.configdrive (round 20014): `when: X is defined and
# not X is none and Y|success and ...` with X undefined - `|success` is
# an Ansible 1.x filter removed from modern ansible-core, Ansible
# fails with "Syntax error in expression: No filter named 'success'.",
# krikri silently skipped the task instead.
describe "ConditionalEvaluator compile-time filter-name validation" do
  it "raises for an unknown filter buried behind a short-circuited False clause" do
    v = vars({"Y" => "yes"})
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'success'") do
      Krikri::ConditionalEvaluator.evaluate("X is defined and not X is none and Y|success and Y", v)
    end
  end

  it "raises the same error when the clause IS reached (no behavior change there)" do
    v = vars({"Y" => "yes"})
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'success'") do
      Krikri::ConditionalEvaluator.evaluate("Y|success", v)
    end
  end

  it "still short-circuits normally when every referenced filter is known" do
    v = vars({"flag" => false, "Y" => "yes"})
    Krikri::ConditionalEvaluator.evaluate("flag and Y|d(1)", v).must_equal(false)
  end

  it "ignores a | inside a quoted string literal" do
    v = vars({"x" => "a|b", "Y" => "c"})
    Krikri::ConditionalEvaluator.evaluate(%(x == 'a|b' and Y == "c"), v).must_equal(true)
  end

  it "ignores a | inside a quoted match() regex argument" do
    v = vars({"x" => "hello"})
    # `bar` (and `foo`) are not real filter names - if the scanner read
    # the quoted "foo|bar" as a filter reference, this would raise.
    Krikri::ConditionalEvaluator.evaluate(%(false_flag and x is match("foo|bar")), v).must_equal(false)
  end

  it "accepts an ansible.builtin.-prefixed filter name" do
    v = vars({"missing" => "fallback", "flag" => false})
    Krikri::ConditionalEvaluator.evaluate(%(flag and (missing | ansible.builtin.default('fallback') == 'fallback')), v).must_equal(false)
  end

  it "accepts the Jinja engine-native filter name the hand-rolled engine lacks" do
    v = vars({"items" => [] of JSON::Any, "flag" => false})
    Krikri::ConditionalEvaluator.evaluate(%(flag and items|map('totally_bogus_inner')|list == []), v).must_equal(false)
  end

  it "does not validate map()'s inner filter name (Jinja resolves it at runtime)" do
    v = vars({"items" => [] of JSON::Any})
    Krikri::ConditionalEvaluator.evaluate("items|map('totally_bogus_inner')|list == []", v).must_equal(true)
  end

  it "validates filters inside parenthesized sub-expressions too" do
    v = vars({"Y" => "yes"})
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'success'") do
      Krikri::ConditionalEvaluator.evaluate("(false and (Y|d(1))) or (Y|success)", v)
    end
  end

  it "validates a chained no-argument filter after another filter (issue #867)" do
    # vrischmann.java's `when: java_versions is defined and java_versions
    # is sequence and java_versions|join|search("oracle")` - the scan used
    # to jump past `join` and swallow the directly-following `|`, so
    # `search` (a real-Ansible TEST, not a filter) escaped validation and
    # the task silently skipped where ansible-core 2.19 hard-fails
    # "Syntax error in expression: No filter named 'search'." on the
    # short-circuited `is defined` clause.
    v = vars({"Y" => "yes", "java_versions" => [JSON::Any.new("oracle-8")]})
    assert_raises_message(Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError, "No filter named 'search'") do
      Krikri::ConditionalEvaluator.evaluate("java_versions is defined and java_versions is sequence and java_versions|join|search(\"oracle\")", v)
    end
  end

  it "still short-circuits a False clause when later chained filters are all known" do
    v = vars({"flag" => false, "java_versions" => [JSON::Any.new("openjdk-17")]})
    Krikri::ConditionalEvaluator.evaluate("flag and java_versions|join|d('x')", v).must_equal(false)
  end
end

describe "ConditionalEvaluator inline conditional soft-frame names (issue #3783)" do
  # Jinja's compiler pushes a soft frame for a CondExpr's condition and both
  # arms, so unknown names there resolve only when the selected frame runs.
  it "ignores an unknown test in an unselected inline conditional arm" do
    v = vars({"x" => [JSON::Any.new(1_i64)]})
    Krikri::ConditionalEvaluator.evaluate("true if true else (x is nosuchtest)", v).must_equal(true)
  end

  it "ignores an unknown filter in an unselected inline conditional arm" do
    v = vars({"x" => [JSON::Any.new(1_i64)]})
    Krikri::ConditionalEvaluator.evaluate("true if true else (x | nosuchfilter)", v).must_equal(true)
  end

  it "still rejects an unknown name outside the inline conditional in the same clause" do
    v = vars({"x" => [JSON::Any.new(1_i64)]})
    assert_raises_message(Krikri::VariableSubstitutor::UnknownTestError, "No test named 'nosuchtest'.") do
      Krikri::ConditionalEvaluator.evaluate("(x is nosuchtest) and (true if true else false)", v)
    end
  end

  it "words a reached inline-conditional test as a runtime expression-render failure" do
    v = vars({"x" => [JSON::Any.new(1_i64)]})
    err = assert_raises(Krikri::RenderExpressionError) do
      Krikri::ConditionalEvaluator.evaluate("(x is nosuchtest) if true else true", v)
    end
    err.message.must_equal("No test named 'nosuchtest' found.")
  end

  it "words a reached inline-conditional filter as a runtime expression-render failure" do
    v = vars({"x" => [JSON::Any.new(1_i64)]})
    err = assert_raises(Krikri::RenderExpressionError) do
      Krikri::ConditionalEvaluator.evaluate("(x | nosuchfilter) if true else true", v)
    end
    err.message.must_equal("No filter named 'nosuchfilter' found.")
  end
end

describe "FilterEngine::KNOWN_FILTER_NAMES registry" do
  it "contains no name the apply() dispatch no longer knows" do
    engine = Krikri::VariableSubstitutor::FilterEngine.new
    Krikri::VariableSubstitutor::FilterEngine::KNOWN_FILTER_NAMES.each do |name|
      begin
        engine.apply(JSON::Any.new(nil), name)
      rescue Krikri::VariableSubstitutor::FilterEngine::FilterFailureError
        # A filter that RESOLVED and then raised on the nil input (realpath
        # among them) is wrapped as FilterFailureError - a subclass of
        # UnknownFilterError, but proof that the name dispatched, which is
        # all this checks.
      rescue Krikri::VariableSubstitutor::FilterEngine::UnknownFilterError
        raise "filter '#{name}' is listed in KNOWN_FILTER_NAMES but apply() raises UnknownFilterError for it"
      rescue
        # A type/argument error from feeding nil into a real filter is
        # fine - the name itself resolved, which is all this checks.
      end
    end
  end
end
