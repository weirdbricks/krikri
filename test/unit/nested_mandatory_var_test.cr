require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/conditional_evaluator"

# Issue #632 (sscheib.openwrt_extroot): the role's vars/main.yml defines
# `_ext_usb_device: '{{ ext_usb_device | mandatory }}'` with
# ext_usb_device unset, and its assert task reads it through
# `lookup('ansible.builtin.vars', _ext_usb_device)` inside the strict
# success_msg finalization. ansible-core 2.19 reports the mandatory
# FILTER PLUGIN wording for that nested read
# ("The filter plugin 'ansible.builtin.mandatory' failed: Mandatory
# variable 'usb' not defined." - live-verified), the same wording the
# direct `{{ usb | mandatory }}` span already produced here; krikri
# reported the plain "'usb' is undefined" instead, because the strict
# probe over the nested value's own template settled for the strict
# engine's undefined message - the lenient structured evaluation demoted
# the undefined source to JSON null before the mandatory filter could be
# blamed.
describe "nested mandatory-chain var read through the vars lookup" do
  it "raises the mandatory filter-plugin wording for a strict nested read" do
    vars = {"_x" => JSON::Any.new("{{ x | mandatory }}")}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(
      Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'x' not defined.",
    ) do
      sub.substitute("[{{ lookup('ansible.builtin.vars', '_x') }}]", strict: true)
    end
  end

  it "keeps the plain undefined wording when the nested chain's first filter is not mandatory" do
    vars = {"_x" => JSON::Any.new("{{ x | lower }}")}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(Krikri::UndefinedVariableError, /'x' is undefined/) do
      sub.substitute("[{{ lookup('ansible.builtin.vars', '_x') }}]", strict: true)
    end
  end

  it "raises the mandatory wording for a two-level nested read through a ternary" do
    # Mirrors the role's _ext_usb_device_part: the outer value only reaches
    # the mandatory chain through its ternary's else branch, and ansible
    # still fails the item with the mandatory message.
    vars = {
      "_x" => JSON::Any.new("{{ x | mandatory }}"),
      "_y" => JSON::Any.new("{{ (q is defined) | ternary(q | default(''), _x ~ 1) }}"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(
      Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'x' not defined.",
    ) do
      sub.substitute("[{{ lookup('ansible.builtin.vars', '_y') }}]", strict: true)
    end
  end

  it "keeps the plain undefined wording for a nested chain with an undefined-tolerant first filter" do
    vars = {"_x" => JSON::Any.new("{{ x | default('fb') }}")}
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    sub.substitute("[{{ lookup('ansible.builtin.vars', '_x') }}]", strict: true)
      .must_equal("[fb]")
  end

  # Issue #2411 (thystips.gh_assets): jinja's undefined carries the name of
  # the chain STEP that missed, so ansible quotes just "owner" for a dotted
  # miss - krikri quoted the whole source text ("gh_assets_src.owner"),
  # live-verified vs 2.21.6.
  it "quotes the chain step that missed, not the whole reference" do
    vars = {
      "src" => JSON::Any.new({} of String => JSON::Any),
      "ep"  => JSON::Any.new("https://api.example/repos/{{ src.owner | mandatory }}/releases"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    message = assert_raises(Krikri::FilterPluginError) do
      sub.substitute("[{{ ep }}]", strict: true)
    end.message.to_s
    message.must_equal(
      "The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'owner' not defined."
    )
  end

  # The same variable read through a filter the lenient pipeline CAN
  # evaluate: the strict probe's engine evaluation re-raises the mandatory
  # failure as a runtime TemplateError, and demoting that to "no verdict"
  # rendered the lenient "undefined" sentinel where real fails the task.
  it "fails a nested mandatory miss reached through another filter" do
    vars = {
      "src" => JSON::Any.new({} of String => JSON::Any),
      "ep"  => JSON::Any.new("https://api.example/repos/{{ src.owner | mandatory }}/releases"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(
      Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'owner' not defined.",
    ) do
      sub.substitute("[{{ ep | upper }}]", strict: true)
    end
  end

  # The issue's own shape: the failing variable is only reached as a
  # default() fallback's operand, where krikri passed the value's RAW
  # template text on to the module.
  it "fails a nested mandatory miss reached through a default fallback" do
    vars = {
      "src" => JSON::Any.new({} of String => JSON::Any),
      "ep"  => JSON::Any.new("https://api.example/repos/{{ src.owner | mandatory }}/releases"),
    }
    sub = Krikri::VarSubstitutor.new(vars: vars, host_name: "h1")
    assert_raises_message(
      Krikri::FilterPluginError,
      "The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'owner' not defined.",
    ) do
      sub.substitute("[{{ _url | default(ep + '/latest') }}]", strict: true)
    end
  end
end

describe "Krikri.failing_chain_step_name" do
  it "names the chain step that missed the way jinja's undefined does" do
    vars = {
      "d"      => JSON::Any.new({} of String => JSON::Any),
      "lst"    => JSON::Any.new([] of JSON::Any),
      "nested" => JSON::Any.new({"inner" => JSON::Any.new({} of String => JSON::Any)}),
    }
    Krikri.failing_chain_step_name("d.owner", vars).must_equal("owner")
    Krikri.failing_chain_step_name("d['owner']", vars).must_equal("owner")
    Krikri.failing_chain_step_name("lst[3]", vars).must_equal("3")
    Krikri.failing_chain_step_name("nested.inner.owner", vars).must_equal("owner")
    Krikri.failing_chain_step_name("nothere.owner", vars).must_equal("nothere")
    Krikri.failing_chain_step_name("nested.inner", vars).must_be_nil
  end
end

# Issue #3849: the chain-based constructor must spell the failing step's
# name with Python's !r like real's mandatory() does, so a key holding a
# single quote gets double quotes (live-verified vs 2.21.6).
describe "Krikri.mandatory_filter_error quoted names" do
  it "spells a step name holding a single quote with Python's repr" do
    vars = {"d" => JSON::Any.new({"a" => JSON::Any.new(1)})}
    error = Krikri.mandatory_filter_error(%(d["it's"] | mandatory), vars)
    error.message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                             "Mandatory variable \"it's\" not defined.")
  end

  it "keeps single quotes for a name holding none" do
    vars = {"d" => JSON::Any.new({} of String => JSON::Any)}
    error = Krikri.mandatory_filter_error("d.owner | mandatory", vars)
    error.message.must_equal("The filter plugin 'ansible.builtin.mandatory' failed: " \
                             "Mandatory variable 'owner' not defined.")
  end
end
