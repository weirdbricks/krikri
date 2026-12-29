require "../minitest_helper"
require "../../src/krikri/inventory_parser"
require "../../src/krikri/action_plugin_manager"
require "../../src/krikri/ssh_manager"

describe "action plugins keep internal-looking user keys (issue #3629)" do
  it "set_fact keeps _verbosity and _krikri_setfact_source_file as facts" do
    host = Krikri::Host.new("control1")
    result = Krikri::ActionPluginManager.execute_action(
      "ansible.builtin.set_fact",
      {
        "_verbosity"                  => "userverb",
        "_krikri_setfact_source_file" => "userfile",
        "normal_fact"                 => "ok",
      },
      Hash(String, JSON::Any).new,
      host,
    )

    final = result.final_result || raise "no final result"
    facts = final.as_h["ansible_facts"].as_h
    facts["_verbosity"].as_s.must_equal("userverb")
    facts["_krikri_setfact_source_file"].as_s.must_equal("userfile")
    facts["normal_fact"].as_s.must_equal("ok")
  end

  it "add_host keeps _verbosity and _krikri_foo as host vars" do
    inventory = Krikri::Inventory.new
    host = Krikri::Host.new("control1")
    inventory.add_host(host)
    result = Krikri::ActionPluginManager.execute_action(
      "ansible.builtin.add_host",
      {
        "name"        => "newhost",
        "groups"      => "grp",
        "_verbosity"  => "hv",
        "_krikri_foo" => "bar",
        "foo"         => "baz",
      },
      Hash(String, JSON::Any).new,
      host,
      inventory,
    )

    final = result.final_result || raise "no final result"
    host_vars = final.as_h["add_host"].as_h["host_vars"].as_h
    host_vars["_verbosity"].as_s.must_equal("hv")
    host_vars["_krikri_foo"].as_s.must_equal("bar")
    host_vars["foo"].as_s.must_equal("baz")

    added = inventory.hosts["newhost"]? || raise "missing newhost"
    added.vars["_verbosity"].as_s.must_equal("hv")
    added.vars["_krikri_foo"].as_s.must_equal("bar")
  end

  it "debug verbosity gate still reads ansible_verbosity out-of-band" do
    host = Krikri::Host.new("control1")
    vars = {"ansible_verbosity" => JSON::Any.new(0_i64)}
    result = Krikri::ActionPluginManager.execute_action(
      "ansible.builtin.debug",
      {"msg" => "hidden", "verbosity" => "1"},
      vars,
      host,
    )

    final = result.final_result || raise "no final result"
    expect(final.as_h["skipped"]?.try(&.as_bool)).must_equal(true)
  end
end
