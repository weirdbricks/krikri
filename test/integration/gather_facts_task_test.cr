require "../minitest_helper"
require "file_utils"

# Task-level `ansible.builtin.gather_facts` - Ansible lets
# gather_facts be invoked as an ordinary task (an action plugin that
# delegates to setup, accepting the same gather_subset/gather_timeout/
# fact_path/filter params), not just as the play-level `gather_facts:`
# keyword. krikri only implemented the play-level setting, so a direct
# task was skipped and the run exited rc=4 with "Playbook execution
# completed with unavailable modules: ansible.builtin.gather_facts"
# while ansible-playbook ran ok=1.
#
# Found by krikri-playbook-generator (random 2-module smoke test,
# gather_facts + debconf, seed 42, --run-on-podman).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String, env : Hash(String, String?)? = nil) : {Process::Status, String}
  playbook = File.tempname("gather-facts-task", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, env: env)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

private def run_playbook_smart(yaml : String) : {Process::Status, String}
  playbook = File.tempname("gather-facts-task-smart", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(
    BINARY,
    ["-i", INVENTORY, "--gathering", "smart", playbook],
    output: output,
    error: output,
    env: {
      "ANSIBLE_GATHERING"               => nil,
      "ANSIBLE_CACHE_PLUGIN"            => nil,
      "ANSIBLE_CACHE_PLUGIN_CONNECTION" => nil,
    }
  )
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "task-level gather_facts" do
  it "satisfies --gathering smart like ansible's gather_facts action" do
    # ansible-core 2.21.6: the gather_facts ACTION stamps
    # `_ansible_facts_gathered` on its result (a bare `setup:` task does
    # not), so the next play's implicit gather is skipped - ok=2, no
    # banner. Verified live for both engines.
    status, output = run_playbook_smart(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.gather_facts:
      - hosts: localhost
        connection: local
        tasks:
          - ansible.builtin.debug:
              msg: done
      YAML

    status.success?.must_equal(true)
    output.wont_include("TASK [Gathering Facts]")
    output.must_include(": ok=2")
  end

  it "does not satisfy --gathering smart from a bare setup: task" do
    # The setup MODULE result carries no marker, so ansible gathers again
    # on the next play under smart - and so must krikri.
    status, output = run_playbook_smart(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - ansible.builtin.setup:
      - hosts: localhost
        connection: local
        tasks:
          - ansible.builtin.debug:
              msg: done
      YAML

    status.success?.must_equal(true)
    output.must_include("TASK [Gathering Facts]")
    output.must_include(": ok=3")
  end

  it "runs as an ordinary task on a gather_facts: false play (the original repro)" do
    status, output = run_playbook(<<-YAML)
      - name: gather_facts test
        hosts: localhost
        gather_facts: false
        tasks:
          - name: gather_facts #0
            ansible.builtin.gather_facts: {}
            register: result
            ignore_errors: true
          - name: use the gathered result
            ansible.builtin.debug:
              msg: "hostname={{ result.ansible_facts.ansible_hostname }} nprocessors={{ result.ansible_facts.ansible_processor_nproc | default('MISSING') }}"
            when: result is not skipped
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("unavailable modules", output)
    output.wont_include("skipping: [localhost]", output)
    output.must_include("hostname=", output)
    output.wont_include("hostname=MISSING", output)
  end

  it "merges the gathered facts into the host's vars for later tasks" do
    status, output = run_playbook(<<-YAML)
      - name: gather then use
        hosts: localhost
        gather_facts: false
        tasks:
          - name: gather_facts #0
            ansible.builtin.gather_facts: {}
          - name: read a fact directly
            ansible.builtin.debug:
              msg: "os={{ ansible_system | default('MISSING') }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include("os=Linux", output)
    output.wont_include("os=MISSING", output)
  end

  it "respects the task's gather_subset (task-level, not the play keyword)" do
    status, output = run_playbook(<<-YAML)
      - name: gather with subset
        hosts: localhost
        gather_facts: false
        tasks:
          - name: gather_facts #0
            ansible.builtin.gather_facts:
              gather_subset: "!all,min"
            register: result
          - name: show what came back
            ansible.builtin.debug:
              msg: "keys={{ result.ansible_facts | list | count }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include("keys=", output)
    output.wont_include("keys=0", output)
  end

  it "respects the task's filter param" do
    status, output = run_playbook(<<-YAML)
      - name: gather filtered
        hosts: localhost
        gather_facts: false
        tasks:
          - name: gather_facts #0
            ansible.builtin.gather_facts:
              filter: "ansible_hostname"
            register: result
          - name: show what came back
            ansible.builtin.debug:
              msg: "h={{ result.ansible_facts.ansible_hostname | default('MISSING') }}"
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("h=MISSING", output)
  end

  it "resolves the bare gather_facts spelling too" do
    status, output = run_playbook(<<-YAML)
      - name: bare spelling
        hosts: localhost
        gather_facts: false
        tasks:
          - name: gather_facts #0
            gather_facts: {}
            register: result
          - name: read it
            ansible.builtin.debug:
              msg: "got={{ result.ansible_facts.ansible_hostname | default('MISSING') }}"
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("unavailable modules", output)
    output.wont_include("got=MISSING", output)
  end

  # ansible-core's gather_facts action builds the module list it runs from
  # FACTS_MODULES (the `ansible_facts_modules` variable outranks
  # ANSIBLE_FACTS_MODULES, default ['smart'] -> ansible.legacy.setup) and
  # dispatches every name. A name that resolves to no module fails the whole
  # task with the loader's own message - it never falls back to setup.
  # krikri read the setting nowhere and always ran setup (issue #2898).
  it "fails when ansible_facts_modules names a module no module path answers" do
    status, output = run_playbook(<<-YAML)
      - name: bogus fact module
        hosts: localhost
        gather_facts: false
        vars:
          ansible_facts_modules: [bogus_facts_module]
        tasks:
          - gather_facts:
      YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: The module bogus_facts_module was not found in configured module paths")
    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: The module bogus_facts_module was not found in configured module paths"}))
    output.must_include("failed=1")
    output.wont_include("ok: [localhost]")
  end

  it "fails the implicit Gathering Facts task for an unresolvable fact module" do
    clean_env = {
      "ANSIBLE_GATHERING"               => nil,
      "ANSIBLE_CACHE_PLUGIN"            => nil,
      "ANSIBLE_CACHE_PLUGIN_CONNECTION" => nil,
    } of String => String?
    status, output = run_playbook(<<-YAML, env: clean_env)
      - name: bogus fact module
        hosts: localhost
        vars:
          ansible_facts_modules: [bogus_facts_module]
        tasks:
          - ansible.builtin.debug:
              msg: done
      YAML

    status.exit_code.must_equal(2)
    output.must_include("TASK [Gathering Facts]")
    output.must_include("[ERROR]: Task failed: The module bogus_facts_module was not found in configured module paths")
    # The implicit task has no source position of its own, so real prints no
    # Origin block for it.
    output.wont_include("Origin:")
    output.must_include("failed=1")
  end

  it "reads the module list from ANSIBLE_FACTS_MODULES too" do
    status, output = run_playbook(<<-YAML, env: {"ANSIBLE_FACTS_MODULES" => "bogus_facts_module"})
      - name: bogus fact module from the environment
        hosts: localhost
        gather_facts: false
        tasks:
          - gather_facts:
      YAML

    status.exit_code.must_equal(2)
    output.must_include("The module bogus_facts_module was not found in configured module paths")
  end

  it "still gathers when ansible_facts_modules names setup" do
    status, output = run_playbook(<<-YAML)
      - name: setup in the list
        hosts: localhost
        gather_facts: false
        vars:
          ansible_facts_modules: [ansible.builtin.setup]
        tasks:
          - gather_facts:
            register: result
          - ansible.builtin.debug:
              msg: "h={{ result.ansible_facts.ansible_hostname | default('MISSING') }}"
      YAML

    status.success?.must_equal(true, output)
    output.wont_include("h=MISSING", output)
  end

  it "leaves a setup: task alone (the list belongs to the gather_facts action)" do
    status, output = run_playbook(<<-YAML)
      - name: setup ignores the list
        hosts: localhost
        gather_facts: false
        vars:
          ansible_facts_modules: [bogus_facts_module]
        tasks:
          - setup:
      YAML

    status.success?.must_equal(true, output)
    output.must_include("ok: [localhost]")
    output.wont_include("was not found in configured module paths")
  end
end
