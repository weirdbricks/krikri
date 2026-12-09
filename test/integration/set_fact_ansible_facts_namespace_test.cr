require "../minitest_helper"

# Real-Ansible parity: `ansible_facts` is the FACT CACHE, and a plain
# `set_fact:` never writes to it. ansible-core's TaskExecutor merges a
# set_fact/include_vars result into the task vars only
# (task_executor.py's _ACTION_WITH_CLEAN_FACTS); a module's own facts take
# the namespace_facts() route into `ansible_facts`, and a `cacheable: yes`
# set_fact takes set_host_facts - the cache - which is why exactly that one
# shape IS visible under `ansible_facts` (live-verified vs ansible-core
# 2.21.6 in all three shapes).
#
# krikri published every set_fact key into its fact store, so
# `ansible_facts.<name> is defined` was true where real says false. Found via
# amtega.packages (issue #2466): its `ansible_facts._packages_python_process_
# required | default(true)` read the `false` the role's own earlier set_fact
# had stored instead of real's default `true`, which emptied its dnf loop.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_set_fact_namespace_playbook(body : String) : {Process::Status, String}
  playbook = PluginSpecHelper.tmp_path("setfact-ansible-facts-#{Random::Secure.hex(4)}.yml")
  File.write(playbook, body)
  output = IO::Memory.new
  status = Process.run(BINARY,
    ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
    output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "set_fact and the ansible_facts namespace" do
  it "keeps a plain set_fact out of ansible_facts" do
    status, output = run_set_fact_namespace_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain set_fact
            ansible.builtin.set_fact:
              probe_plain: plain-value

          - name: read it
            ansible.builtin.debug:
              msg: >-
                plain={{ probe_plain }}
                plain_fact={{ ansible_facts.probe_plain | default('absent') }}
                plain_defined={{ ansible_facts.probe_plain is defined }}
      YAML

    status.success?.must_equal(true, output)
    output.must_include("plain=plain-value plain_fact=absent plain_defined=False", output)
  end

  it "exposes a cacheable set_fact through ansible_facts without leaking the marker" do
    status, output = run_set_fact_namespace_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: cacheable set_fact
            ansible.builtin.set_fact:
              probe_cacheable: cacheable-value
              cacheable: yes
            register: cacheable_result

          - name: read it
            ansible.builtin.debug:
              msg: >-
                cacheable={{ probe_cacheable }}
                cacheable_fact={{ ansible_facts.probe_cacheable | default('absent') }}

          - name: read the registered result
            ansible.builtin.debug:
              var: cacheable_result
      YAML

    status.success?.must_equal(true, output)
    output.must_include("cacheable=cacheable-value cacheable_fact=cacheable-value", output)
    # The cacheable marker real's set_fact action stamps on its own result is
    # `_ansible_*`, so real pops it before the result is registered and
    # displayed - krikri's must never show up either.
    output.wont_include("_ansible_facts_cacheable", output)
  end

  it "keeps a looped set_fact out of ansible_facts" do
    status, output = run_set_fact_namespace_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped set_fact
            ansible.builtin.set_fact:
              probe_loop: "{{ item }}"
            loop:
              - one

          - name: read it
            ansible.builtin.debug:
              msg: >-
                loop={{ probe_loop }}
                loop_fact={{ ansible_facts.probe_loop | default('absent') }}
      YAML

    status.success?.must_equal(true, output)
    output.must_include("loop=one loop_fact=absent", output)
  end

  it "keeps a handler's set_fact out of ansible_facts" do
    status, output = run_set_fact_namespace_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: trigger
            changed_when: true
            notify: handler set_fact

          - name: run the handler now
            ansible.builtin.meta: flush_handlers

          - name: read it
            ansible.builtin.debug:
              msg: >-
                handler={{ probe_handler }}
                handler_fact={{ ansible_facts.probe_handler | default('absent') }}
        handlers:
          - name: handler set_fact
            ansible.builtin.set_fact:
              probe_handler: handler-value
      YAML

    status.success?.must_equal(true, output)
    output.must_include("handler=handler-value handler_fact=absent", output)
  end
end
