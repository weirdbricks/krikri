require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

describe "ExpressionReadPaths whole-value reads (issue #3713)" do
  it "records a bare-name read as a nil whole-value path" do
    v = Hash(String, JSON::Any).new
    reads = Krikri::VariableSubstitutor::ExpressionReadPaths.new("x", v).read_accesses
    reads.has_key?("x").must_equal(true)
    reads["x"].must_be_nil
  end

  it "lets a bare whole-value read win over a sibling subscript of the same name" do
    v = Hash(String, JSON::Any).new
    v["x"] = JSON.parse(%({"a": 1}))
    reads = Krikri::VariableSubstitutor::ExpressionReadPaths.new("x.a ~ x", v).read_accesses
    reads.has_key?("x").must_equal(true)
    reads["x"].must_be_nil
  end
end
