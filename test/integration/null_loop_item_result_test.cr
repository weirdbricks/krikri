require "../minitest_helper"
require "file_utils"

# A loop whose item is null (a `with_items:` over a variable that is
# declared with no value) makes the item's arg templating fail at
# "Finalization of task args". Real's per-item dump carries
# ansible_loop_var but NO item key: its result export drops every
# None-valued binding, so the line reads item=None in the label while the
# JSON never says "item": null (issue #2247,
# Lusitaniae.prometheus-exporter-installer).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "null loop item result dump (null_loop_item_result_test.cr)" do
  it "keeps ansible_loop_var but drops the null item key" do
    playbook = File.tempname("null-loop-item", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          plugins:
          # declared with no value, so the loop's single item is null
        tasks:
          - name: Download exporter releases.
            get_url:
              url: "https://example.invalid/{{ item.github_name }}.tar.gz"
              dest: "/tmp/{{ item.github_name }}.tar.gz"
              mode: 0644
            with_items: "{{ plugins }}"
            when: item.github_release is not defined
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("failed: [localhost] (item=None) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"msg\": \"Task failed: Finalization of task args for 'ansible.builtin.get_url' failed:")
    text.wont_include("\"item\": null")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
