require "../minitest_helper"

private PROJECT_ROOT    = File.expand_path("../..", __DIR__)
private BINARY          = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private BATCH_INVENTORY = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-nonlocal-host.ini")

private def run_loop_stamp_playbook(yaml : String, inventory : String = "localhost,", connect_local : Bool = true) : {Process::Status, String}
  playbook = File.tempname("loop-discovery-stamp", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  # The corpus harness's own invocation shape (DivergenceCase.run_args):
  # an EXPLICIT `-i localhost,` inventory - real ansible skips interpreter
  # discovery entirely on its implicit localhost (module_common's
  # remote_is_local short-circuit resolves ansible_playbook_python), so a
  # no-inventory run would show no stamp on either engine. The batched
  # fixture keeps its inventory's own ssh connection (a `-c local` there
  # would silently take the one-at-a-time path).
  args = ["-i", inventory]
  args << "-c" << "local" if connect_local
  args << playbook
  status = Process.run(BINARY, args, output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# Real ansible shares the worker's task_vars across a loop's items (2.21's
# TaskContext.start_loop shallow-copies _base_task_vars per item - the nested
# `ansible_facts` dict stays shared), and the action plugin's discovery write
# lands in that shared dict at discovery time - so only the FIRST item of a
# looped failing task carries `ansible_facts.discovered_interpreter_python`
# and the discovery warning; every later item's _get_shebang gate is already
# satisfied and prints the plain shape (issue #3029). Every expected string
# below is copied verbatim from an ansible-core 2.21.6 run of the same
# playbook on this machine; only the discovered interpreter path itself is
# machine-specific, so the lines that carry it assert the surrounding shape
# with a path placeholder (real printed /usr/bin/python3.13 here).
describe "loop-item interpreter discovery stamp" do
  it "stamps only the first item of a looped module failure" do
    status, output = run_loop_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /nonexistent/x
            loop: [a, b]
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_match(/failed: \[localhost\] \(item=a\) => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "ansible_loop_var": "item", "changed": false, "cmd": "\/nonexistent\/x", "item": "a",/)
    # item b is real's plain shape - no fact, and its own result carries no
    # warning either (the discovery warning is emitted once, at item a's
    # discovery).
    output.must_include("failed: [localhost] (item=b) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"cmd\": \"/nonexistent/x\", \"item\": \"b\",")
    output.must_include("[WARNING]: Host 'localhost' is using the discovered Python interpreter at '")
  end

  it "stamps only the first item of a looped module-argspec failure" do
    status, output = run_loop_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: {chdir: /tmp}
            loop: [a, b]
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_match(/failed: \[localhost\] \(item=a\) => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "ansible_loop_var": "item", "changed": false, "item": "a", "msg": "one of the following is required: _raw_params, cmd, argv"\}/)
    output.must_include("failed: [localhost] (item=b) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"item\": \"b\", \"msg\": \"one of the following is required: _raw_params, cmd, argv\"}")
  end

  it "keeps the registered aggregate's per-item stamp placement (item 1 only)" do
    status, output = run_loop_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: {chdir: /tmp}
            loop: [a, b]
            ignore_errors: true
            register: r
          - debug: msg="{{ r | to_json }}"
      YAML

    status.success?.must_equal(true)
    # real 2.21.6's registered shape: the aggregate carries the warnings
    # (from item a's discovery) and results[0] nests the fact + warnings,
    # results[1] is plain - to_json'd into the debug dump, every quote of it
    # backslash-escaped inside the msg string.
    output.must_match(/\[\{\\"changed\\": false, \\"failed\\": true, \\"warnings\\": \[\\"Host 'localhost' is using the discovered Python interpreter at '[^']+'.*?\\"\], \\"ansible_facts\\": \{\\"discovered_interpreter_python\\": \\"[^\\]+\\"\}, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"one of the following is required: _raw_params, cmd, argv\\", \\"ansible_loop_var\\": \\"item\\", \\"item\\": \\"a\\"\}, \{\\"changed\\": false, \\"failed\\": true, \\"exception\\": \\"\(traceback unavailable\)\\", \\"msg\\": \\"one of the following is required: _raw_params, cmd, argv\\", \\"ansible_loop_var\\": \\"item\\", \\"item\\": \\"b\\"\}\]/)
  end

  it "stamps only the first item on the batched loop path (deferred argspec stamp)" do
    # batchhost's ssh connection is never dialed (the argspec violation is a
    # controller-side result) but it is what makes the loop batch-eligible -
    # the deferred-stamp walk of execute_looped_task_batched (see
    # defer_interpreter_discovery_stamp / apply_deferred_discovery_stamp).
    status, output = run_loop_stamp_playbook(<<-YAML, BATCH_INVENTORY, connect_local: false)
      - hosts: batchhost
        gather_facts: false
        tasks:
          - command: {chdir: /tmp}
            loop: [a, b]
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_match(/failed: \[batchhost\] \(item=a\) => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "ansible_loop_var": "item", "changed": false, "item": "a", "msg": "one of the following is required: _raw_params, cmd, argv"\}/)
    output.must_include("failed: [batchhost] (item=b) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"item\": \"b\", \"msg\": \"one of the following is required: _raw_params, cmd, argv\"}")
  end

  it "stamps every item of a delegated loop - real re-discovers per item there" do
    # The gate for a delegated run reads the `ansible_delegated_vars`
    # namespace, which real rebuilds per loop item (get_delegated_vars_and_
    # hostname "may be in the context of an individual loop iteration") - so
    # no item rides an earlier item's discovery and EVERY item stamps
    # (live-verified vs 2.21.6). The shared-task_vars write is non-delegated
    # only; this pins that the stamp-once fix does NOT over-correct here.
    status, output = run_loop_stamp_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - command: /nonexistent/y
            loop: [a, b]
            delegate_to: localhost
            delegate_facts: true
            ignore_errors: true
      YAML

    status.success?.must_equal(true)
    output.must_match(/failed: \[localhost\] \(item=a\) => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "ansible_loop_var": "item",/)
    output.must_match(/failed: \[localhost\] \(item=b\) => \{"ansible_facts": \{"discovered_interpreter_python": "\/[^"]+"\}, "ansible_loop_var": "item",/)
  end
end
