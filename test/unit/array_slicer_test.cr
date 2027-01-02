require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/variable_substitutor/array_slicer"

describe Krikri::VariableSubstitutor::ArraySlicer do
  it "slices the first N elements with [:n]" do
    v = Hash(String, JSON::Any).new
    v["items"] = JSON.parse(%(["a", "b", "c", "d", "e"]))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    JSON.parse(slicer.slice("items[:3]")).as_a.map(&.as_s).must_equal(["a", "b", "c"])
  end

  it "slices from index N to the end with [n:]" do
    v = Hash(String, JSON::Any).new
    v["items"] = JSON.parse(%(["a", "b", "c", "d", "e"]))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    JSON.parse(slicer.slice("items[2:]")).as_a.map(&.as_s).must_equal(["c", "d", "e"])
  end

  it "resolves a nested array before slicing" do
    v = Hash(String, JSON::Any).new
    v["result"] = JSON.parse(%({"stdout_lines": ["l1", "l2", "l3"]}))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    JSON.parse(slicer.slice("result.stdout_lines[:2]")).as_a.map(&.as_s).must_equal(["l1", "l2"])
  end

  it "returns 'undefined' when the variable does not exist" do
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(Hash(String, JSON::Any).new)
    slicer.slice("missing[:2]").must_equal("undefined")
  end

  it "applies a slice to a nested element, not to the outer list (a[0][:2] is not a[0:2])" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON.parse(%([[1, 2, 3], [4, 5, 6]]))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("a[0][:2]").must_equal("[1,2]")
    slicer.slice("a[1][:2]").must_equal("[4,5]")
  end

  it "honours the step, including a negative step for reversal ([::-1])" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON.parse(%([[1, 2, 3], [4, 5, 6]]))
    v["s"] = JSON::Any.new("hello")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("a[::-1]").must_equal("[[4,5,6],[1,2,3]]")
    slicer.slice("s[::-1]").must_equal("olleh")
    slicer.slice("a[::2]").must_equal("[[1,2,3]]")
  end

  it "slices a string like Python str slicing" do
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("hello")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("s[1:3]").must_equal("el")
    slicer.slice("s[:2]").must_equal("he")
    slicer.slice("s[-2:]").must_equal("lo")
  end

  it "resolves a dict-keyed base before slicing" do
    v = Hash(String, JSON::Any).new
    v["n"] = JSON.parse(%({"k": [7, 8, 9]}))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("n['k'][:2]").must_equal("[7,8]")
  end

  it "treats a quoted colon in a subscript as key text, not slice syntax" do
    v = Hash(String, JSON::Any).new
    v["xq"] = JSON.parse(%({"a:b": [10, 20, 30]}))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("xq['a:b'][1:]").must_equal("[20,30]")
    slicer.slice("xq['a:b']").must_equal("undefined")
    ex = assert_raises(Krikri::RenderExpressionError) do
      slicer.slice("xq['a:b'][::0]")
    end
    ex.message.must_equal Krikri::VariableSubstitutor::ArraySlicer::SLICE_ZERO_STEP_ERROR
  end

  it "validates slice bounds after resolving a quoted colon key" do
    v = Hash(String, JSON::Any).new
    v["xq"] = JSON.parse(%({"a:b": [10, 20, 30]}))
    v["ns"] = JSON::Any.new("2")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    ex = assert_raises(Krikri::RenderExpressionError) do
      slicer.slice("xq['a:b'][ns:]")
    end
    ex.message.must_equal Krikri::VariableSubstitutor::ArraySlicer::SLICE_INDEX_ERROR
  end

  it "returns 'undefined' for a bare (non-slice) expression" do
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("hello")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("s").must_equal("undefined")
  end

  it "parses Python int-literal bounds and steps, clamping huge values" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON.parse(%([1, 2, 3]))
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("a[0x2:]").must_equal("[3]")
    slicer.slice("a[0b1:0o3]").must_equal("[2,3]")
    slicer.slice("a[1_0:]").must_equal("[]")
    slicer.slice("a[10000000000000:]").must_equal("[]")
    slicer.slice("a[::-10000000000000]").must_equal("[3]")
    slicer.slice("a[::0x2]").must_equal("[1,3]")
    slicer.slice("a[::10000000000000]").must_equal("[1]")
  end

  it "evaluates variable and arithmetic slice bounds" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON.parse(%([1, 2, 3]))
    v["n"] = JSON.parse("2")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("a[n:]").must_equal("[3]")
    slicer.slice("a[:n]").must_equal("[1,2]")
    slicer.slice("a[1 + 1:]").must_equal("[3]")
  end

  it "treats none literals and null vars as default slice bounds and step" do
    v = Hash(String, JSON::Any).new
    v["a"] = JSON.parse(%([1, 2, 3]))
    v["nl"] = JSON::Any.new(nil)
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("a[none:]").must_equal("[1,2,3]")
    slicer.slice("a[None:]").must_equal("[1,2,3]")
    slicer.slice("a[1:none]").must_equal("[2,3]")
    slicer.slice("a[::none]").must_equal("[1,2,3]")
    slicer.slice("a[nl:]").must_equal("[1,2,3]")
  end
end
