require "../minitest_helper"

# Issue #3471: the per-item binding (loop var, index var, ansible_loop,
# task.vars re-render) was hand-copied in the sequential, batched and
# notify loop paths and had drifted, and the two when:-probe rescues
# behind an undefined loop source/item render were bare `rescue; false`.
# These pin the behaviours that must survive the shared helper and the
# narrowed rescues, live-verified against ansible-core 2.21.6:
# set_fact accumulation past a same-named task var / loop var, an
# unknown filter in a task var on the batched path, and a deferred
# non-boolean when: behind an undefined loop source.
private PROJECT_ROOT       = File.expand_path("../..", __DIR__)
private BINARY             = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private LOCAL_INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-localhost-local.ini")
private NONLOCAL_INVENTORY = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-nonlocal-host.ini")

describe "loop item binding and when-probe rescues (issue 3471)" do
  it "accumulates a set_fact past a same-named task var and a loop_var-named fact" do
    playbook = File.tempname("loop3471-setfact", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: accumulate past the task var seed
            ansible.builtin.set_fact:
              acc: "{{ acc + [item] }}"
            vars:
              acc: []
            loop: [a, b, c]
          - name: show
            ansible.builtin.debug:
              msg: "acc={{ acc }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", LOCAL_INVENTORY, playbook], output: output, error: output)
    captured = output.to_s

    status.success?.must_equal(true, captured)
    captured.must_include(%("msg": "acc=['a', 'b', 'c']"), captured)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "channels an unknown filter in a looped task var as one failed task on the batched path" do
    playbook = File.tempname("loop3471-batched-filter", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: batchhost
        gather_facts: false
        tasks:
          - name: runner
            ansible.builtin.debug:
              msg: "warm"
          - name: looped with bad task var filter
            ansible.builtin.debug:
              msg: "{{ item }} {{ vf }}"
            loop: [a, b]
            vars:
              vf: "{{ item | nosuchfilter3471 }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", NONLOCAL_INVENTORY, playbook], output: output, error: output)
    captured = output.to_s

    status.success?.must_equal(false, captured)
    captured.must_include("No filter named 'nosuchfilter3471'", captured)
    captured.wont_include("Unhandled exception", captured)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "keeps the loop source error behind a non-boolean when: (deferred conditional)" do
    playbook = File.tempname("loop3471-deferred", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          x: "abc"
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ nosuchlist3471 }}"
            when: x | length
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", LOCAL_INVENTORY, playbook], output: output, error: output)
    captured = output.to_s

    status.success?.must_equal(false, captured)
    captured.must_include("Conditional result (True) was derived from value of type 'int'", captured)
    captured.must_include("'nosuchlist3471' is undefined", captured)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end
