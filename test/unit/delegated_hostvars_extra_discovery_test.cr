require "../minitest_helper"
require "../../src/krikri/task_executor"
require "../../src/krikri/plugin_helpers/facts_gatherer"

# Crystal has no send-to-private; reopening the class in the test binary
# is how the suite reaches its private builders/stampers.
module Krikri
  class TaskExecutor
    def spec_build_hostvars : Hash(String, JSON::Any)
      build_hostvars
    end

    def spec_stamp(task : Krikri::Task, host : Krikri::Host, exec_host : Krikri::Host, vars_context : Hash(String, JSON::Any), result : JSON::Any) : JSON::Any
      stamp_interpreter_discovery(task, host, exec_host, vars_context, result)
    end
  end
end

# Issue #2680 unit pins: real's hostvars view is get_vars() per host, whose
# top tier is extra vars - so `-e` values belong in every hostvars entry
# (and in the nested hostvars inside ansible_delegated_vars, which shares
# that builder). Discovery stamping is pinned at the helper level here;
# the end-to-end shapes ride the divergence corpus case
# 2680-delegated-hostvars-extra-discovery.
private def k2680_executor(extra : Hash(String, JSON::Any)) : Krikri::TaskExecutor
  main = Krikri::Host.new("k2680main")
  main.vars["ansible_connection"] = JSON::Any.new("local")
  helper = Krikri::Host.new("k2680helper")
  helper.vars["ansible_connection"] = JSON::Any.new("local")
  Krikri::TaskExecutor.new([main, helper], [] of Krikri::Task, extra_vars: extra)
end

describe "hostvars extra vars and discovery nesting (issue #2680)" do
  it "carries -e extra vars in every hostvars entry" do
    executor = k2680_executor({"k2680_extra" => JSON::Any.new("EXTRAVAL2680")})
    hostvars = executor.spec_build_hostvars
    hostvars["k2680main"].as_h["k2680_extra"].as_s.must_equal("EXTRAVAL2680")
    hostvars["k2680helper"].as_h["k2680_extra"].as_s.must_equal("EXTRAVAL2680")
    hostvars["localhost"].as_h["k2680_extra"].as_s.must_equal("EXTRAVAL2680")
  end

  it "nests the discovery fact under ansible_facts and the warning on the result" do
    skip "host has no python in Ansible's fallback list" unless Krikri::FactsGatherer.discover_python_interpreter[1]
    executor = k2680_executor({} of String => JSON::Any)
    main = Krikri::Host.new("k2680main")
    main.vars["ansible_connection"] = JSON::Any.new("local")
    helper = Krikri::Host.new("k2680helper")
    helper.vars["ansible_connection"] = JSON::Any.new("local")
    task = Krikri::Task.new("t", "ansible.builtin.shell")
    task.delegate_to = "k2680helper"
    task.delegate_facts = true
    vars_context = {"ansible_connection" => JSON::Any.new("local"), "inventory_hostname" => JSON::Any.new("k2680main")}
    result = JSON.parse(%({"changed": true, "failed": false, "rc": 0, "stdout": "hi"}))
    stamped = executor.spec_stamp(task, main, helper, vars_context, result)
    interp = Krikri::FactsGatherer.discover_python_interpreter[0]
    stamped["ansible_facts"].as_h["discovered_interpreter_python"].as_s.must_equal(interp)
    stamped["warnings"].as_a.map(&.as_s).must_equal([
      "Host 'k2680main' is using the discovered Python interpreter at '#{interp}', but future installation of another Python interpreter could cause a different interpreter to be discovered.",
    ])
    stamped["_ansible_discovery_warning"].as_a[0].as_s.must_include("See https://docs.ansible.com/ansible-core/")
    # A delegated-without-facts contact on a fresh executor keeps the
    # warning but never the fact.
    fresh = k2680_executor({} of String => JSON::Any)
    task2 = Krikri::Task.new("t2", "ansible.builtin.shell")
    task2.delegate_to = "k2680helper"
    stamped2 = fresh.spec_stamp(task2, main, helper, vars_context, JSON.parse(%({"rc": 0})))
    stamped2["ansible_facts"]?.must_be_nil
    stamped2["warnings"].as_a.size.must_equal(1)
  end

  it "builds the silent and no-interpreter warning shapes" do
    msgs, displays = Krikri::FactsGatherer.discovery_warning_messages("h", "/usr/bin/python3", true, true)
    msgs.must_be_empty
    displays.must_be_empty
    msgs, displays = Krikri::FactsGatherer.discovery_warning_messages("h", "/usr/bin/python3", false, false)
    msgs[0].must_include("No python interpreters found for host 'h'")
    displays.must_equal(msgs)
  end
end

# Issue #3619 unit pins: synchronize is a controller-side action plugin here,
# but real's action still builds an AnsibleModule payload so discovery runs
# for a local connection or a delegate_to: shape - while a plain remote SSH
# target's local-connection swap resolves ansible_playbook_python and
# discovers nothing. Action-level guards that answer before the module runs
# (`_ansible_module_never_ran`) never reach discovery either.
describe "synchronize interpreter discovery stamp (issue #3619)" do
  it "stamps synchronize on a local-connection host" do
    skip "host has no python in Ansible's fallback list" unless Krikri::FactsGatherer.discover_python_interpreter[1]
    host = Krikri::Host.new("localhost")
    host.vars["ansible_connection"] = JSON::Any.new("local")
    executor = Krikri::TaskExecutor.new([host], [] of Krikri::Task)
    task = Krikri::Task.new("sync", "ansible.posix.synchronize")
    vars_context = {
      "ansible_connection" => JSON::Any.new("local"),
      "inventory_hostname" => JSON::Any.new("localhost"),
    }
    result = JSON.parse(%({"changed": false, "failed": true, "msg": "bad bool"}))
    stamped = executor.spec_stamp(task, host, host, vars_context, result)
    interp = Krikri::FactsGatherer.discover_python_interpreter[0]
    stamped["ansible_facts"].as_h["discovered_interpreter_python"].as_s.must_equal(interp)
    stamped["warnings"].as_a.map(&.as_s).first.must_include("Host 'localhost' is using the discovered Python interpreter")
  end

  it "does not stamp synchronize on a plain remote SSH host without delegate_to" do
    host = Krikri::Host.new("remotehost")
    host.vars["ansible_connection"] = JSON::Any.new("ssh")
    executor = Krikri::TaskExecutor.new([host], [] of Krikri::Task)
    task = Krikri::Task.new("sync", "ansible.posix.synchronize")
    vars_context = {
      "ansible_connection" => JSON::Any.new("ssh"),
      "inventory_hostname" => JSON::Any.new("remotehost"),
    }
    result = JSON.parse(%({"changed": false, "failed": true, "msg": "bad bool"}))
    stamped = executor.spec_stamp(task, host, host, vars_context, result)
    stamped["ansible_facts"]?.must_be_nil
    stamped["warnings"]?.must_be_nil
    stamped["msg"].as_s.must_equal("bad bool")
  end

  it "leaves an _ansible_module_never_ran result untouched even on a local host" do
    host = Krikri::Host.new("localhost")
    host.vars["ansible_connection"] = JSON::Any.new("local")
    executor = Krikri::TaskExecutor.new([host], [] of Krikri::Task)
    task = Krikri::Task.new("sync", "ansible.posix.synchronize")
    vars_context = {
      "ansible_connection" => JSON::Any.new("local"),
      "inventory_hostname" => JSON::Any.new("localhost"),
    }
    result = JSON.parse(%({"changed": false, "failed": true, "msg": "synchronize requires both src and dest parameters are set", "_ansible_module_never_ran": true}))
    stamped = executor.spec_stamp(task, host, host, vars_context, result)
    stamped["ansible_facts"]?.must_be_nil
    stamped["warnings"]?.must_be_nil
    stamped["_ansible_module_never_ran"].as_bool.must_equal(true)
  end
end
