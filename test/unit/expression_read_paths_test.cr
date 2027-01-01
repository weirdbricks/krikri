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

  it "scopes parenthesized operator spellings so lazy members stay unread (issue #3902)" do
    v = Hash(String, JSON::Any).new
    v["d"] = JSON.parse(%({"a": "{{ undef_member_z }}"}))
    Krikri::VariableSubstitutor::ExpressionReadPaths.with_scope("not(d)", v) do
      Krikri::VariableSubstitutor::ExpressionReadPaths.key_only_read?("d").must_equal(true)
    end
    Krikri::VariableSubstitutor::ExpressionReadPaths.with_scope("1 in(d)", v) do
      Krikri::VariableSubstitutor::ExpressionReadPaths.key_only_read?("d").must_equal(true)
    end
  end
end

describe "ExpressionReadPaths chained dict membership (issue #3903)" do
  it "keeps attribute and subscript chain targets structure-only" do
    v = Hash(String, JSON::Any).new
    v["d_chain"] = JSON.parse(%({"a": {"k": "{{ undef_member_z3 }}"}}))
    reads = Krikri::VariableSubstitutor::ExpressionReadPaths.new("'k' in d_chain.a", v).read_accesses
    reads["d_chain"].must_equal([] of Array(String))
    quoted = Krikri::VariableSubstitutor::ExpressionReadPaths.new("'k' in d_chain['a']", v).read_accesses
    quoted["d_chain"].must_equal([] of Array(String))
  end

  it "leaves a chained dict membership target's members unrendered" do
    side = PluginSpecHelper.tmp_path("issue3903_chain_membership_side_effect")
    v = Hash(String, JSON::Any).new
    v["d_chain"] = JSON.parse(
      %({"a": {"k": "{{ lookup('pipe', 'touch #{side}') }}", "z": "{{ lookup('pipe', 'false') }}"}}))
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(v)

    renderer.render("{{ 'k' in d_chain.a }}|{{ 'k' in d_chain['a'] }}").must_equal("True|True")
    File.exists?(side).must_equal(false)
  end
end
