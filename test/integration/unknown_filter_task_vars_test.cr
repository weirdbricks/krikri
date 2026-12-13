require "file_utils"
require "../minitest_helper"

# Runs the compiled binary against a real playbook. An unknown filter
# inside a task's OWN `vars:` block is a Jinja2 TemplateAssertionError
# that ansible-core only raises while COMPILING the value, i.e. at the
# render that consumes it: a `vars:` entry nothing reads passes, and one
# a module arg reads fails that arg's finalization with the chain
# "... failed: Error while resolving value for 'KEY': Syntax error in
# template: No filter named 'X'." and its innermost Origin at the
# definition (live-verified vs ansible-core 2.21.6, issue #2176 on
# nephelaiio.pip's own `nephelaiio.plugins.sorted_get`).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "unknown filter in a task's own vars: block" do
  it "runs the task when nothing consumes the entry, like ansible" do
    playbook = File.tempname("unknown-filter-task-vars-unused", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: task with unknown filter in its own vars
            ansible.builtin.debug:
              msg: should never print
            vars:
              sorted: "{{ 'abc' | nephelaiio.plugins.sortedget }}"
          - name: after
            ansible.builtin.debug:
              msg: still running
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.wont_include("Unhandled exception")
    output.to_s.wont_include("No filter named")
    output.to_s.must_include("ok=2")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "fails the arg that consumes the entry with ansible's finalization chain" do
    playbook = File.tempname("unknown-filter-task-vars-used", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Set variable overrides
            ansible.builtin.set_fact:
              _pip_packages: "{{ pip_packages | default(_pip_packages_default) }}"
            vars:
              _pip_packages_default: "{{ pip_packages_default | nephelaiio.plugins.sorted_get(overrides) }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.exit_code.must_equal(2)
    text = output.to_s
    text.wont_include("Unhandled exception")
    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for '_pip_packages': Syntax error in template: No filter named 'nephelaiio.plugins.sorted_get'.")
    text.must_include("Finalization of task args for 'ansible.builtin.set_fact' failed.")
    text.must_include("Error while resolving value for '_pip_packages'.")
    # dense chain: task, module, arg, then the definition the filter lives in
    text.scan("<<< caused by >>>").size.must_equal(3)
    text.must_include("Origin: #{playbook}:5:7")
    text.must_include("Origin: #{playbook}:6:7")
    text.must_include("Origin: #{playbook}:7:24")
    text.must_include("Origin: #{playbook}:9:32")
    text.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for '_pip_packages': Syntax error in template: No filter named 'nephelaiio.plugins.sorted_get'."}))
    text.must_include("failed=1")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end
end

# stackhpc.luks's shape: an unknown (role-local, e.g. luks_key) filter
# referenced from a `vars:` block on an include_tasks: STATEMENT itself -
# reached through the include dispatches in executor_blocks_includes.cr,
# not execute_task's own build_vars_context. Neither include path may
# crash the process, and (like ansible) the unused entry must not fail
# anything at all.
private def write_include_playbook(dir : String, extra_task_keys : String) : String
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "included.yml"), <<-YAML)
    - name: included task
      ansible.builtin.debug:
        msg: included ran
  YAML
  playbook = File.join(dir, "playbook.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: include with unknown filter in its own vars
          ansible.builtin.include_tasks: included.yml
          #{extra_task_keys}
          vars:
            key: "{{ 'abc' | luks_key }}"
        - name: after
          ansible.builtin.debug:
            msg: still running
  YAML
  playbook
end

describe "unknown filter in an include_tasks: statement's own vars: block" do
  it "includes and runs on, like ansible (multi-host batched include path)" do
    playbook = write_include_playbook(File.tempname("unknown-filter-include-tasks-multi"), "")
    dir = File.dirname(playbook)

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.wont_include("Unhandled exception")
    output.to_s.wont_include("No filter named")
    output.to_s.must_include("ok=3")
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "includes and runs on, like ansible (solo include path, looped include)" do
    playbook = write_include_playbook(File.tempname("unknown-filter-include-tasks-solo"), "loop:\n            - 1")
    dir = File.dirname(playbook)

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.wont_include("Unhandled exception")
    output.to_s.wont_include("No filter named")
    output.to_s.must_include("ok=3")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
