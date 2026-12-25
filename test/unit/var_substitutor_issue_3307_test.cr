require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

describe "Krikri::VarSubstitutor (var_substitutor_issue_3307_test.cr)" do
  it "names a marked bigint as int" do
    bigint = Krikri.bigint_sentinel("999999999999999999999999")
    Krikri.python_type_name(JSON::Any.new(bigint)).must_equal("int")
    Krikri.python_type_name(JSON::Any.new("plain")).must_equal("str")
    Krikri.python_type_name(JSON::Any.new(nil)).must_equal("NoneType")
    Krikri.python_type_name(JSON::Any.new(true)).must_equal("bool")
    Krikri.python_type_name(JSON::Any.new(1_i64)).must_equal("int")
    Krikri.python_type_name(JSON::Any.new(1.5)).must_equal("float")
    Krikri.python_type_name(JSON.parse("[1]")).must_equal("list")
    Krikri.python_type_name(JSON.parse("{}")).must_equal("dict")
  end

  it "keeps a backslash-escaped quote inside a conditional's string literal" do
    host = "issue-3307-escaped-quote-unit"
    text = "{{ \"don\\\"t if false\" if false else ansible_os_family }}"
    vars = {
      "inventory_hostname" => JSON::Any.new(host),
      "ansible_facts"      => JSON.parse(%({"os_family": "Debian"})),
    } of String => JSON::Any
    Krikri::VarSubstitutor.add_set_fact_var_name(host, "picked")
    Krikri::VarSubstitutor.set_set_fact_value_text(host, "picked", text)
    Krikri::VarSubstitutor.top_level_fact_name?("picked", vars).must_equal(true)
  end
end
