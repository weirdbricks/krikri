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

  it "returns 'undefined' for a bare (non-slice) expression" do
    v = Hash(String, JSON::Any).new
    v["s"] = JSON::Any.new("hello")
    slicer = Krikri::VariableSubstitutor::ArraySlicer.new(v)
    slicer.slice("s").must_equal("undefined")
  end
end
