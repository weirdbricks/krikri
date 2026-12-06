require "../minitest_helper"
require "../../src/krikri/variable_substitutor"

# skriptfabrik.pacemaker's vars/main.yml declares
# `pacemaker_primary_server: "{{ groups[pacemaker_cluster_group][0] }}"`
# with no `pacemaker_cluster_group` anywhere, so a task reading that var
# fails while the SUBSCRIPT KEY renders. Real ansible-core 2.21.6 names the
# key's own variable ('pacemaker_cluster_group' is undefined, issue #2410);
# krikri blamed the chain's head ('groups' is undefined), inventing a
# failure that never happened and hiding the variable that is actually
# missing. Every expectation below was live-verified against real
# ansible-core 2.21.6, including which failure wins when two are possible.
describe "subscript key undefined message (issue #2410)" do
  it "names the key's variable, not the chain head" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'undef_idx' is undefined$/) do
      sub.substitute("{{ d[undef_idx] }}", strict: true)
    end
  end

  it "names the key's variable when the key is a dotted chain" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'undef_idx' is undefined$/) do
      sub.substitute("{{ d[undef_idx.attr] }}", strict: true)
    end
  end

  it "names the key's variable on a list base" do
    vars = {"l" => JSON::Any.new([JSON::Any.new("x")])}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'undef_idx' is undefined$/) do
      sub.substitute("{{ l[undef_idx] }}", strict: true)
    end
  end

  it "names the key's variable when the key concatenates onto it" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'undef_idx' is undefined$/) do
      sub.substitute("{{ d[undef_idx ~ 'x'] }}", strict: true)
    end
  end

  it "names a second subscript's key, not the chain head either" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new({"b" => JSON::Any.new(1)})})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'undef_idx' is undefined$/) do
      sub.substitute("{{ d['a'][undef_idx] }}", strict: true)
    end
  end

  it "names the issue's role-var shape: groups[pacemaker_cluster_group]" do
    vars = {
      "groups"                   => JSON::Any.new({"all" => JSON::Any.new([JSON::Any.new("h1")])}),
      "pacemaker_primary_server" => JSON::Any.new("{{ groups[pacemaker_cluster_group][0] }}"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'pacemaker_cluster_group' is undefined$/) do
      sub.substitute("{{ pacemaker_primary_server }}", strict: true)
    end
  end

  it "still names an undefined chain head" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^'nosuch_base' is undefined$/) do
      sub.substitute("{{ nosuch_base[undef_idx] }}", strict: true)
    end
  end

  it "still reports a miss on the chain head before any key" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /^object of type 'dict' has no attribute 'nosuch_attr'$/) do
      sub.substitute("{{ d.nosuch_attr[undef_idx] }}", strict: true)
    end
  end
end
