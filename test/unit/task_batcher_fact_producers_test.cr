require "../minitest_helper"
require "../../src/krikri/inventory_parser"
require "../../src/krikri/task_batcher"

# Every plugin whose result carries ansible_facts must form its own batch
# group: a group's member args are all rendered BEFORE the group's single SSH
# round trip runs any of them, so a fact published by one member is still
# absent while a later member's args (or a bare-var `when:`) render. setup:,
# gather_facts: and virt_pool were missing from the list, so a
# `setup:` followed by a task reading ansible_os_family rendered against
# pre-gather (undefined) values.
private def fact_producer_groups(module_names : Array(String)) : Array(Array(String))
  tasks = module_names.map_with_index do |module_name, index|
    Krikri::Task.new("t#{index}", module_name)
  end
  Krikri::TaskBatcher.plan(tasks).map { |group| group.map(&.name) }
end

describe "TaskBatcher fact producers" do
  it "keeps setup:, gather_facts: and virt_pool out of a shared batch group" do
    ["ansible.builtin.setup", "ansible.builtin.gather_facts", "community.libvirt.virt_pool", "ansible.builtin.service_facts"].each do |module_name|
      groups = fact_producer_groups([module_name, "ansible.builtin.command", "ansible.builtin.command"])
      groups.find { |group| group.includes?("t0") }.must_equal(["t0"], "#{module_name} must not share a group: #{groups}")
      groups.flatten.must_equal(["t0", "t1", "t2"], groups.to_s)
    end
  end

  it "still batches two fact-free tasks together" do
    groups = fact_producer_groups(["ansible.builtin.command", "ansible.builtin.command"])
    groups.must_equal([["t0", "t1"]], groups.to_s)
  end
end
