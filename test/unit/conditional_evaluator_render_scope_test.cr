require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"

# Issue #3452: the three delegation sites in ConditionalEvaluator render
# through krikri-jinja with the vars scope supplied lazily, and the regex
# cache and the broken-conditionals state are process-wide. These pin the
# behaviour both changes must keep.

private def scope_vars(x : String, n : Int64 = 3_i64) : Hash(String, JSON::Any)
  v = Hash(String, JSON::Any).new
  v["x"] = JSON::Any.new(x)
  v["n"] = JSON::Any.new(n)
  v
end

describe "ConditionalEvaluator render scope (issue #3452)" do
  # The same condition is evaluated twice with a variable changed in
  # between: each evaluation must see the variable's value at that moment,
  # so no scope may survive from one evaluation into the next.
  describe "a variable changed between two evaluations" do
    it "answers the ternary site with the new value" do
      v = scope_vars("a")
      cond = "x == 'a' if n == 3 else false"
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(true)
      v["x"] = JSON::Any.new("b")
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(false)
    end

    it "answers the generic is-test site with the new value" do
      v = scope_vars("a", 3_i64)
      cond = "n is divisibleby 2"
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(false)
      v["n"] = JSON::Any.new(4_i64)
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(true)
    end

    it "answers the dict-comparison site with the new value" do
      v = scope_vars("a")
      cond = "{'a': x} == {'a': 'a'}"
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(true)
      v["x"] = JSON::Any.new("b")
      Krikri::ConditionalEvaluator.evaluate(cond, v).must_equal(false)
    end
  end

  describe "name resolution through the lazy scope" do
    it "lets a variable shadow a global of the same name" do
      v = scope_vars("a")
      v["range"] = JSON::Any.new("abc")
      Krikri::ConditionalEvaluator.evaluate("range == 'abc' if n == 3 else false", v).must_equal(true)
    end

    it "treats a JSON null variable as none in a dict comparison" do
      v = scope_vars("a")
      v["null_var"] = JSON::Any.new(nil)
      Krikri::ConditionalEvaluator.evaluate("{'k': null_var} == {'k': none}", v).must_equal(true)
    end

    it "raises for an undefined name compared in a condition, like ansible-core" do
      v = scope_vars("a")
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("nope == 1 if n == 3 else false", v)
      end
      assert_raises(Krikri::ConditionalEvaluator::UndefinedVariableError) do
        Krikri::ConditionalEvaluator.evaluate("nope == 1 if n == 3 else false", v, raise_undefined: true)
      end
    end
  end

  describe "invalid pattern" do
    it "raises the same compile error on the first and the second call" do
      v = scope_vars("abc")
      v["p"] = JSON::Any.new("[")
      messages = Array(String).new
      2.times do
        begin
          Krikri::ConditionalEvaluator.evaluate("x is match(p)", v)
          messages << "no error"
        rescue e : Exception
          messages << "#{e.class}: #{e.message}"
        end
      end
      messages[0].wont_equal("no error")
      messages[1].must_equal(messages[0])
    end
  end
end

describe "ConditionalEvaluator regex cache and broken-conditionals state (issue #3452)" do
  serial!

  it "keeps the compiled regex cache at or under its limit" do
    (Krikri::ConditionalEvaluator::REGEX_CACHE_LIMIT * 3).times do |i|
      Krikri::ConditionalEvaluator.cached_regex("item#{i}x", false)
    end
    (Krikri::ConditionalEvaluator.compiled_regex_cache_size_for_test <= Krikri::ConditionalEvaluator::REGEX_CACHE_LIMIT).must_equal(true)
  end

  it "still matches correctly after the cache has been emptied" do
    (Krikri::ConditionalEvaluator::REGEX_CACHE_LIMIT + 5).times do |i|
      Krikri::ConditionalEvaluator.cached_regex("k#{i}", false)
    end
    Krikri::ConditionalEvaluator.cached_regex("^ab", false).match("abc").wont_be_nil
    Krikri::ConditionalEvaluator.cached_regex("^ab", false).match("xab").must_be_nil
  end

  it "prints the broken-conditionals warning exactly once across repeated evaluations" do
    buffer = IO::Memory.new
    original_io = Krikri::ConditionalEvaluator.broken_conditionals_warning_io
    ENV["ANSIBLE_ALLOW_BROKEN_CONDITIONALS"] = "true"
    Krikri::ConditionalEvaluator.broken_conditionals_warning_io = buffer
    Krikri::ConditionalEvaluator.reset_broken_conditionals_warning_for_test
    begin
      # Each pass drops the parsed-value cache, so every evaluation asks the
      # predicate afresh; only the warned flag stops a second print.
      3.times do
        Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
        Krikri::ConditionalEvaluator.evaluate(%q('a'), Hash(String, JSON::Any).new, strict: true).must_equal(true)
      end
      buffer.to_s.scan("[WARNING]: ANSIBLE_ALLOW_BROKEN_CONDITIONALS").size.must_equal(1)
    ensure
      ENV.delete("ANSIBLE_ALLOW_BROKEN_CONDITIONALS")
      Krikri::ConditionalEvaluator.broken_conditionals_warning_io = original_io
      Krikri::ConditionalEvaluator.reset_broken_conditionals_warning_for_test
      Krikri::ConditionalEvaluator.reset_broken_conditionals_cache_for_test
    end
  end
end
