require "../minitest_helper"
require "../../src/krikri/task_executor"
require "../../src/krikri/action_plugin_manager"
require "../../src/krikri/plugin_manager"
require "../../src/krikri/playbook_parser"

# Crystal has no send-to-private; reopening the class in the test binary
# is how the suite reaches its private wire-config builder.
module Krikri
  class TaskExecutor
    def spec_build_plugin_config(task : Krikri::Task, host : Krikri::Host, params : Hash(String, String), vars_context : Hash(String, JSON::Any)) : String
      build_plugin_config(task, host, params, vars_context)
    end
  end
end

private def k3470_executor : Krikri::TaskExecutor
  host = Krikri::Host.new("k3470host")
  host.vars["ansible_connection"] = JSON::Any.new("local")
  Krikri::TaskExecutor.new([host], [] of Krikri::Task)
end

private def k3470_vars : Hash(String, JSON::Any)
  {
    "ansible_connection" => JSON::Any.new("local"),
    "ansible_user"       => JSON::Any.new("k3470user"),
    "k3470_secret_var"   => JSON::Any.new("k3470secret"),
    "playbook_dir"       => JSON::Any.new("/tmp/k3470"),
  } of String => JSON::Any
end

# Issue #3470: NEEDS_FULL_VARS={debug, assert} guarded build_plugin_config's
# full-vars branch, but both names are controller-only action plugins that
# return ActionResult.final before any module dispatch - on the task, batch,
# handler, and templated-action paths alike - and neither has a target-side
# module in ansible-core 2.21.6. The set was removed; these pins prove the
# two halves of that claim (every spelling routes to the action stage, and
# the wire config every actually-dispatched plugin receives is pruned) so
# the branch cannot silently regrow without a failing spec naming why.
describe "needs_full_vars removal (issue #3470)" do
  it "routes every debug/assert spelling to the controller-only action stage" do
    %w[debug assert ansible.builtin.debug ansible.builtin.assert
      ansible.legacy.debug ansible.legacy.assert].each do |spelling|
      resolved = Krikri::PlaybookParser.resolve_module_name(spelling)
      resolved.wont_be_nil
      if resolved
        Krikri::ActionPluginManager.skips_module_dispatch?(resolved)
          .must_equal(true, "#{spelling} -> #{resolved} must skip module dispatch")
        Krikri::ActionPluginManager.has_action_plugin?(resolved)
          .must_equal(true, "#{spelling} -> #{resolved} must have an action plugin")
      end
    end
  end

  it "prunes the vars context and always carries the unsafe registry in the wire config" do
    executor = k3470_executor
    host = Krikri::Host.new("k3470host")
    task = Krikri::Task.new("t", "ping")
    config = JSON.parse(executor.spec_build_plugin_config(task, host, {} of String => String, k3470_vars))
    wire = config["vars"].as_h
    wire.has_key?("k3470_secret_var").must_equal(false)
    wire.has_key?("ansible_connection").must_equal(true)
    wire.has_key?("playbook_dir").must_equal(true)
    registry = config["unsafe_registry"].as_h
    registry["host"].as_s.must_equal("k3470host")
    registry["hosts"].as_h.is_a?(Hash(String, JSON::Any)).must_equal(true)
  end

  it "leaves no full-vars predicate in PluginManager" do
    Krikri::PluginManager.responds_to?(:needs_full_vars?).must_equal(false)
  end
end
