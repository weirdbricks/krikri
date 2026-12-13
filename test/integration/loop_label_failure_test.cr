require "../minitest_helper"
require "file_utils"

# A loop_control.label that cannot template only WARNS: ansible-core 2.21's
# TaskExecutor._populate_item_label catches the failure there, warns with
# the label VALUE token's Origin, and keeps the raw loop value as that
# item's label, so the task itself still runs and fails (or skips) on its
# own merits. ansible-core 2.19 failed the ITEM instead, which these tests
# used to encode; every shape below was re-probed against 2.21.6 - the
# plain running loop, an item-level and a block-level when: False, mixed
# working/broken labels, and the arg-finalization failure that follows a
# label warning (issue #2413: veselahouba.docker_container's
# `label: "{{ instance.name }}"` over the {} that with_items: of the empty
# `docker_containers: {}` produces).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "loop_control.label templating failure (loop_label_failure_test.cr)" do
  it "warns and falls back to the raw item label instead of failing the item" do
    playbook = File.tempname("loop-label", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d2:
            a: 1
            b: 2
        tasks:
          - debug:
              msg: "x"
            with_items: "{{ d2 }}"
            loop_control:
              label: "{{ item.name }}"
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    # The item runs and the task succeeds: 2.21 only warns, so the item's
    # label falls back to the raw loop value's Python repr.
    status.success?.must_equal(true)
    text.must_include("[WARNING]: Failed to template loop_control label: object of type 'dict' has no attribute 'name'")
    text.must_include("Origin: #{File.expand_path(playbook)}:13:16")
    text.must_include("^ column 16")
    text.must_include("ok: [localhost] => (item={'a': 1, 'b': 2}) => {")
    text.includes?("failed:").must_equal(false)
    text.must_match(/ok=1\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "keeps a block-skipped looped task skipped when the label cannot template" do
    playbook = File.tempname("blockskip-label", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          openvpn_clients: {}
          openvpn_ca_master: false
        tasks:
          - block:
              - name: Register clients
                file:
                  dest: /tmp/should-not-run-krikri-test
                  state: touch
                with_items: "{{ openvpn_clients }}"
                loop_control:
                  loop_var: openvpn_client
                  label: "{{ openvpn_client.name }}"
            when: openvpn_ca_master
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    # The block's False when: still skips every item - the label failure is
    # only a warning now, so the item keeps {} as its label and the usual
    # per-item + aggregate skipping pair prints.
    status.success?.must_equal(true)
    text.must_include("[WARNING]: Failed to template loop_control label: object of type 'dict' has no attribute 'name'")
    text.must_include("skipping: [localhost] => (item={}) ")
    text.must_include("skipping: [localhost]\n")
    text.includes?("failed:").must_equal(false)
    text.includes?("fatal:").must_equal(false)
    text.must_match(/skipped=1\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "warns once for a multi-item loop whose labels all fail the same way" do
    playbook = File.tempname("blockskip-label-multi", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          openvpn_clients:
            - common_name: alice
            - common_name: bob
          openvpn_ca_master: false
        tasks:
          - block:
              - name: Register clients
                file:
                  dest: /tmp/should-not-run-krikri-test
                  state: touch
                with_items: "{{ openvpn_clients }}"
                loop_control:
                  loop_var: openvpn_client
                  label: "{{ openvpn_client.name }}"
            when: openvpn_ca_master
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(true)
    text.scan("[WARNING]: Failed to template loop_control label").size.must_equal(1)
    text.must_include("skipping: [localhost] => (item={'common_name': 'alice'}) ")
    text.must_include("skipping: [localhost] => (item={'common_name': 'bob'}) ")
    text.must_match(/skipped=1\b/)
    text.must_match(/failed=0\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "keeps a working label on one item and warns for the broken one (mixed)" do
    playbook = File.tempname("blockskip-label-mixed", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          openvpn_clients:
            - name: alice
            - common_name: bob
          openvpn_ca_master: false
        tasks:
          - block:
              - name: Register clients
                file:
                  dest: /tmp/should-not-run-krikri-test
                  state: touch
                with_items: "{{ openvpn_clients }}"
                loop_control:
                  loop_var: openvpn_client
                  label: "{{ openvpn_client.name }}"
            when: openvpn_ca_master
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    status.success?.must_equal(true)
    # The label that renders keeps its own item label, the broken one falls
    # back to its raw value, and the warning prints once.
    text.must_include("skipping: [localhost] => (item=alice) ")
    text.must_include("skipping: [localhost] => (item={'common_name': 'bob'}) ")
    text.scan("[WARNING]: Failed to template loop_control label").size.must_equal(1)
    text.must_match(/skipped=1\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "still fails the item on its own arg finalization after a label warning" do
    playbook = File.tempname("loop-label-finalization", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          containers: {}
        tasks:
          - name: Deploy
            file:
              path: "{{ instance.path }}"
              state: "{{ instance.state | default('file') }}"
              owner: "{{ instance.owner }}"
            with_items: "{{ containers }}"
            loop_control:
              loop_var: instance
              label: "{{ instance.name }}"
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "--check", playbook], output: output, error: output)
    text = output.to_s
    # The issue's shape: the label only warns, then the task fails where it
    # really does - finalizing the args against the {} item, naming the LAST
    # failing arg the way real's 2.21 finalization does.
    status.success?.must_equal(false)
    text.must_include("[WARNING]: Failed to template loop_control label: object of type 'dict' has no attribute 'name'")
    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.file' failed: Error while resolving value for 'owner': object of type 'dict' has no attribute 'owner'")
    text.must_include(%q{failed: [localhost] (item={}) => {"ansible_loop_var": "instance", "changed": false, "instance": {}, "msg": "Task failed: Finalization of task args for 'ansible.builtin.file' failed: Error while resolving value for 'owner': object of type 'dict' has no attribute 'owner'"}})
    text.includes?("One or more items failed").must_equal(false)
    text.must_match(/failed=1\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "keeps a working label rendering unchanged" do
    playbook = File.tempname("loop-label-ok", ".yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          items:
            - name: one
            - name: two
        tasks:
          - debug:
              msg: "x"
            with_items: "{{ items }}"
            loop_control:
              label: "{{ item.name }}"
      YAML
    )
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    text.must_include("(item=one)")
    text.must_include("(item=two)")
    text.includes?("[WARNING]: Failed to template loop_control label").must_equal(false)
    text.must_match(/ok=1\b/)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "falls back to the raw item on a RUNNING include_tasks loop without warning" do
    dir = File.tempname("loop-label-include")
    Dir.mkdir(dir)
    included = File.join(dir, "included.yml")
    File.write(included, "- debug:\n    msg: included\n")
    playbook = File.join(dir, "playbook.yml")
    File.write(playbook, <<-YAML
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          files:
            - name: alice
        tasks:
          - include_tasks: included.yml
            with_items: "{{ files }}"
            loop_control:
              label: "{{ item.nope }}"
      YAML
    )
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s
    # Real's include processing drops the running include's result together
    # with its captured warnings, so only the `included:` line's raw-item
    # fallback shows (live-verified vs 2.21.6) - the same loop skipped by a
    # when: DOES warn, which run_include_tasks_once emits.
    status.success?.must_equal(true)
    text.must_include("included: #{File.expand_path(included)} for localhost => (item={'name': 'alice'})")
    text.includes?("[WARNING]: Failed to template loop_control label").must_equal(false)
    text.must_match(/ok=2\b/)
  ensure
    FileUtils.rm_rf(dir) if dir && File.exists?(dir)
  end
end
