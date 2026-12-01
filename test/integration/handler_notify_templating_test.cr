require "../minitest_helper"

# Runs the compiled binary against a real playbook (a real notified
# handler, not --check mode), since this bug is specifically about
# TaskExecutor#notify_handlers / HandlerRunner#should_run_handler?,
# neither reachable from a unit spec without constructing a whole
# TaskExecutor + HandlerRunner pair.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("handler-notify-templating", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "notify: with a templated handler name" do
  it "fires a handler whose own name and notify: are both {{ }}-templated" do
    # task.notify was set once at parse time from raw YAML strings and
    # never re-substituted anywhere before being compared against the
    # loaded handler's own (also-templated) name - a templated notify:
    # never matched anything, so the handler silently never ran. Found
    # live via prometheus.prometheus.pushgateway's own `_common` role
    # (round 28's continuation): notify: "{{ ansible_parent_role_names
    # | first }} : Restart {{ _common_service_name }}" against a
    # handler named "Restart {{ _common_service_name }}".
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          service_name: "{{ 'my' ~ 'service' }}"
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: "Restart {{ service_name }}"
        handlers:
          - name: "Restart {{ service_name }}"
            ansible.builtin.debug:
              msg: "restarted {{ service_name }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("HANDLER [Restart myservice]")
    output.must_include("restarted myservice")
  end

  it "matches a role-qualified \"X : name\" notify: against the handler's own bare rendered name" do
    # Ansible auto-namespaces a role-loaded handler with a
    # qualifier prefix ("<role> : <handler name>") that isn't always
    # the role that literally defines handlers/main.yml (a nested
    # include_role case can qualify with the CALLING role's name
    # instead) - replicating the exact qualifier formula is real,
    # separate work. This covers the common case: any "X : name"
    # shaped notify string matches a handler by its own bare name,
    # regardless of what X is.
    status, output = run_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: "whatever.qualifier.value : restart thing"
        handlers:
          - name: restart thing
            ansible.builtin.debug:
              msg: "handler ran"
      YAML

    status.success?.must_equal(true)
    output.must_include("handler ran")
  end

  it "notify: templated to an EMPTY list notifies nothing at all, not a literal '[]' handler lookup" do
    # Real bug found via a live 100-role confirm round: ome.ice's own
    # dependency role ome.deploy_archive, whose `notify: "{{
    # deploy_archive_notifies }}"` (default: an empty list) crashed the
    # whole run with "The requested handler '[]' was not found in
    # either the main handlers list nor in the listening handlers
    # list" instead of silently notifying nothing - verified live
    # against ansible-core 2.19.12 that a notify: templated to an empty
    # list is a genuine no-op, not an error.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          my_notifies: []
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: "{{ my_notifies }}"
        handlers:
          - name: unused handler
            ansible.builtin.debug:
              msg: SHOULD_NOT_RUN
      YAML

    status.success?.must_equal(true)
    output.wont_include("SHOULD_NOT_RUN")
    output.wont_include("was not found")
    output.must_match(/ok=1\b/)
  end

  it "notify: templated to a real (non-empty) list notifies every element" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          my_notifies: ["handler a", "handler b"]
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: "{{ my_notifies }}"
        handlers:
          - name: handler a
            ansible.builtin.debug:
              msg: A_RAN
          - name: handler b
            ansible.builtin.debug:
              msg: B_RAN
      YAML

    status.success?.must_equal(true)
    output.must_include("A_RAN")
    output.must_include("B_RAN")
  end

  it "prints the top-level fact deprecation at the notify value's own token, once per list" do
    # ableton.prometheus_node_exporter's `notify: "Restart node_exporter for
    # {{ ansible_service_mgr }}"` printed no INJECT_FACTS_AS_VARS block at
    # all: the notify value was rendered with no templating site registered,
    # so the fact read had no placeable Origin and the emission was dropped.
    # Real post-validates the task's whole notify LIST in one templating
    # operation (live-verified against 2.21.6 with a two-entry list: ONE
    # block, at the first entry's own value token), which is what the two
    # fact-reading entries below pin.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify:
              - "Restart {{ ansible_system | lower }}"
              - "Reload {{ ansible_system | lower }}"
        handlers:
          - name: Restart linux
            ansible.builtin.debug:
              msg: RESTARTED
          - name: Reload linux
            ansible.builtin.debug:
              msg: RELOADED
      YAML

    status.success?.must_equal(true)
    output.must_include("RESTARTED")
    output.must_include("RELOADED")
    output.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    output.must_include(%(        - "Restart {{ ansible_system | lower }}"\n))
    output.must_include("^ column 11")
  end

  it "still prints the notify fact deprecation when the task is unchanged and nothing notifies" do
    # Real post-validates notify with the task - after the conditional and
    # before the module runs - so the block appears for a task that ends up
    # unchanged and never fires its handler. krikri rendered the list only
    # on the changed path, so a warm rerun lost the block the cold run
    # printed.
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: hi
            changed_when: false
            notify: "Restart {{ ansible_system | lower }}"
        handlers:
          - name: Restart linux
            ansible.builtin.debug:
              msg: SHOULD_NOT_RUN
      YAML

    status.success?.must_equal(true)
    output.wont_include("SHOULD_NOT_RUN")
    output.scan(/DEPRECATION WARNING\]: INJECT_FACTS_AS_VARS/).size.must_equal(1)
    output.must_include(%(      notify: "Restart {{ ansible_system | lower }}"\n))
    output.must_include("^ column 15")
  end
end
