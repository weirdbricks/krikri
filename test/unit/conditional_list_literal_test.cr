require "../minitest_helper"
require "../../src/krikri/conditional_evaluator"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/krikri_jinja_filters"

# A list literal in a `when:` clause is Python/Jinja syntax: its elements
# split on top-level commas only (a comma inside a quoted element is part
# of that element), and comparing two lists uses Python's element-wise,
# type-strict `==` (`[1] == ['1']` is False). Behavior verified against
# ansible-core 2.21.6 locally before being encoded here.
describe "list literals in when: clauses (conditional_list_literal_test.cr)" do
  private def vars
    {
      "nums"   => JSON.parse(%([1, 2])),
      "strs"   => JSON.parse(%(["1"])),
      "empty"  => JSON.parse(%([])),
      "single" => JSON::Any.new("a,b"),
    }
  end

  describe "element splitting" do
    it "keeps a comma inside a quoted element part of that element" do
      Krikri::ConditionalEvaluator.evaluate(%('a,b' in ['a,b', 'c']), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(single in ['a,b', 'c']), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('c' in ['a,b', 'c']), vars).must_equal(true)
    end

    it "still splits an unquoted element list on commas" do
      Krikri::ConditionalEvaluator.evaluate(%('c' in ['a', 'c']), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%('a' in ['b', 'c']), vars).must_equal(false)
    end
  end

  describe "equality" do
    it "never equates an int element with its string spelling (Python [1] != ['1'])" do
      Krikri::ConditionalEvaluator.evaluate(%([1] == ['1']), vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%([1] != ['1']), vars).must_equal(true)
    end

    it "equates identical typed lists" do
      Krikri::ConditionalEvaluator.evaluate(%([1, 2] == [1, 2]), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(['a', 'b'] == ['a', 'b']), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%([1, 2] == [2, 1]), vars).must_equal(false)
    end

    it "compares a list variable element-wise against a literal" do
      Krikri::ConditionalEvaluator.evaluate(%(nums == [1, 2]), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(nums == ['1', '2']), vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(strs == [1]), vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(strs == ['1']), vars).must_equal(true)
    end

    it "answers an empty-list comparison from the real list" do
      Krikri::ConditionalEvaluator.evaluate(%(empty == []), vars).must_equal(true)
      Krikri::ConditionalEvaluator.evaluate(%(empty != []), vars).must_equal(false)
      Krikri::ConditionalEvaluator.evaluate(%(nums == []), vars).must_equal(false)
    end
  end
end
