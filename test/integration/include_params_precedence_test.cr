require "file_utils"
require "../minitest_helper"

# Runs the compiled binary against real playbooks: Ansible's include-params
# precedence tier (Task#get_include_params, merged by vars/manager.py after
# task vars, include_vars and set_fact) only exists after a full parse+execute
# pass through TaskExecutor's include paths.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

def run_include_params_playbook(dir : String, args : Array(String) = [] of String) : String
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY] + args + ["site.yml"],
    output: output, error: output, chdir: dir)
  status.success?.must_equal(true)
  output.to_s
ensure
  FileUtils.rm_rf(dir) if dir
end

describe "include_tasks vars: precedence (Ansible's include-params tier)" do
  it "outranks set_fact and the included task's own vars:" do
    # live-verified vs ansible-core 2.21.6: an include's vars: merges after
    # set_fact and after the included task's own vars:, so it wins both.
    dir = File.tempname("include-params-fact")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inc.yml"), <<-YAML)
      - name: inside reads who
        debug: {var: who}
      - name: task var overrides
        debug: {var: who}
        vars:
          who: task
      YAML
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - set_fact:
              who: fact
          - name: include with vars
            include_tasks: inc.yml
            vars:
              who: include
      YAML

    output = run_include_params_playbook(dir)
    output.scan(/"who": "include"/).size.must_equal(2)
    output.wont_include(%("who": "fact"))
    output.wont_include(%("who": "task"))
  end

  it "outranks include_vars: and inventory host vars" do
    dir = File.tempname("include-params-included")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "iv.yml"), "who: included\n")
    File.write(File.join(dir, "inc.yml"), "- debug: {var: who}\n")
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - include_vars: iv.yml
          - include_tasks: inc.yml
            vars:
              who: include
      YAML

    run_include_params_playbook(dir).must_include(%("who": "include"))
  end

  it "merges the chain of nested includes with the innermost winning" do
    # Task#get_include_params walks parents: each dynamic include's vars:
    # joined in order, so the inner file's value wins inside the inner file
    # while the outer value still applies to the outer file's own tasks.
    dir = File.tempname("include-params-nested")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "l1.yml"), <<-YAML)
      - include_tasks: l2.yml
        vars:
          a: two
      - debug: {var: a}
      YAML
    File.write(File.join(dir, "l2.yml"), <<-YAML)
      - debug: {var: a}
      - debug: {var: b}
      YAML
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - include_tasks: l1.yml
            vars:
              a: one
              b: one
      YAML

    output = run_include_params_playbook(dir)
    # l2 sees the inner value for a, the inherited value for b; l1's own
    # trailing debug sees the outer value.
    output.scan(/"a": "(one|two)"/).map(&.[1]).must_equal(["two", "one"])
    output.must_include(%("b": "one"))
  end

  it "applies to a handler's include_tasks: vars: too" do
    # A handler's include_tasks: registers the same IncludedFile, so its own
    # vars: reach the loaded tasks at the include-params tier as well -
    # above a set_fact and the included task's own vars:.
    dir = File.tempname("include-params-handler")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "hinc.yml"), <<-YAML)
      - name: handler reads who
        debug: {var: who}
      - name: handler task var overrides
        debug: {var: who}
        vars:
          who: handler-task
      YAML
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - set_fact:
              who: fact
          - name: notify
            debug: {msg: notify}
            changed_when: true
            notify: include params handler
        handlers:
          - name: include params handler
            include_tasks: hinc.yml
            vars:
              who: handler-include
      YAML

    output = run_include_params_playbook(dir)
    output.must_include(%("who": "handler-include"))
    output.must_include("RUNNING HANDLER [include params handler]")
    output.wont_include(%("who": "fact"))
    output.wont_include(%("who": "handler-task"))
  end

  it "still loses to -e/--extra-vars" do
    # extra vars are merged after include params (vars/manager.py), so they
    # remain the highest-precedence layer.
    dir = File.tempname("include-params-extra")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "inc.yml"), "- debug: {var: who}\n")
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - include_tasks: inc.yml
            vars:
              who: include
      YAML

    run_include_params_playbook(dir, ["-e", "who=extra"]).must_include(%("who": "extra"))
  end
end
