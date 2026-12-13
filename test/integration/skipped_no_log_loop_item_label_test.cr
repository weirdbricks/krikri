require "../minitest_helper"

# Regression spec for issue #1088: a looped task skipped by a when:-false
# records its per-item result BEFORE ansible post-validates no_log, and
# the default callback censors that result on the RAW no_log value. A
# templated no_log (or a quoted "false") that resolves false therefore
# still censors, which strips the item label and makes real print
# `skipping: [host] => (item=None)` - krikri used to print the item.
# Only a no_log that really resolves true keeps the `_ansible_no_log`
# marker and shows `(item=(censored due to no_log))`. Live-verified vs
# ansible-core 2.21.6.
#
# Drives the compiled binary (the display layer is puts-based), same
# harness style as no_log_include_loop_item_test.cr.
private SNL_ROOT = File.expand_path("../..", __DIR__)
private SNL_BIN  = File.join(SNL_ROOT, "bin", "krikri-playbook")
private SNL_INV  = File.join(SNL_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_skipped_no_log_playbook(yaml : String)
  playbook = File.tempname("skipped-no-log-loop-label", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(SNL_BIN, ["-i", SNL_INV, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "skipped loop item labels under a raw-truthy no_log" do
  it "prints item=None for a templated no_log that resolves false" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_passwords: false
        tasks:
          - name: templated-false secret loop
            ansible.builtin.shell: echo "{{ item }}"
            no_log: "{{ hide_passwords }}"
            with_items:
              - secret-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("secret-item")
    output.wont_include("censored due to no_log")
  end

  it "prints item=None for a quoted string no_log" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: quoted-false secret loop
            ansible.builtin.shell: echo "{{ item }}"
            no_log: "false"
            with_items:
              - secret-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("secret-item")
  end

  it "keeps the item and censored label for a literal no_log false" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: literal-false loop
            ansible.builtin.shell: echo "{{ item }}"
            no_log: false
            with_items:
              - plain-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=plain-item)")
    output.wont_include("item=None")
  end

  it "keeps the censored label for a no_log that resolves true" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_passwords: true
        tasks:
          - name: templated-true secret loop
            ansible.builtin.shell: echo "{{ item }}"
            no_log: "{{ hide_passwords }}"
            with_items:
              - secret-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=(censored due to no_log))")
    output.wont_include("secret-item")
  end

  it "prints item=None for a block-inherited templated no_log that resolves false" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_passwords: false
        tasks:
          - name: hidden block
            block:
              - name: templated-false secret loop
                ansible.builtin.shell: echo "{{ item }}"
                with_items:
                  - secret-item
                when: false
            no_log: "{{ hide_passwords }}"
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("secret-item")
  end

  it "prints item=None for a skipped looped task inside a when-false block" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_passwords: false
        tasks:
          - name: skipped block
            block:
              - name: templated-false secret loop
                ansible.builtin.shell: echo "{{ item }}"
                no_log: "{{ hide_passwords }}"
                with_items:
                  - secret-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("secret-item")
  end

  it "prints item=None on a skipped looped handler" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_passwords: false
        tasks:
          - name: trigger the handler
            ansible.builtin.command: echo trigger
            changed_when: true
            notify: skipped secret handler
        handlers:
          - name: skipped secret handler
            ansible.builtin.shell: echo "{{ item }}"
            no_log: "{{ hide_passwords }}"
            with_items:
              - secret-item
            when: false
      YAML

    output.must_include("skipping: [localhost] => (item=None)")
    output.wont_include("secret-item")
  end

  # Issue #2165 (and #852 before it): a `no_log:` that renders to `omit`
  # makes the skipped result carry ansible's internal `Sentinel` class, so
  # real's own default callback raises exporting it and prints no result
  # line at all - only its dispatch-failure block, once per dispatch name
  # (its Display dedupes identical text, so two such tasks give one block).
  it "prints no result line for skipped tasks whose no_log resolves to omit" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: omit no_log task one
            ansible.builtin.command: echo never
            no_log: '{{ item.no_log | default(omit) }}'
            when: false

          - name: omit no_log task two
            ansible.builtin.command: echo never
            no_log: '{{ item.no_log | default(omit) }}'
            when: false
      YAML

    output.wont_include("skipping:")
    output.must_include("[WARNING]: Callback dispatch 'v2_runner_on_skipped' failed for plugin 'default': Type 'type' is unsupported for variable storage.")
    output.must_include("<class 'ansible.module_utils.common.sentinel.Sentinel'>")
    output.scan("[WARNING]: Callback dispatch 'v2_runner_on_skipped'").size.must_equal(1)
    output.must_include("skipped=2")
  end

  it "drops both the item and aggregate lines of a skipped loop whose no_log resolves to omit" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          awscli_users:
        tasks:
          - name: omit no_log loop
            ansible.builtin.command: echo never
            no_log: '{{ item.no_log | default(omit) }}'
            with_items: '{{ awscli_users }}'
            when: 'awscli_users | default(None) != None'
      YAML

    output.wont_include("skipping:")
    output.must_include("[WARNING]: Callback dispatch 'v2_runner_item_on_skipped' failed for plugin 'default'")
    output.must_include("[WARNING]: Callback dispatch 'v2_runner_on_skipped' failed for plugin 'default'")
    output.must_include("skipped=1")
  end

  # A source that resolved to ZERO items never goes through the keyword's
  # post-validation, so real's callback exports that aggregate fine and the
  # bare line stays.
  it "keeps the bare skip line of an empty loop whose no_log resolves to omit" do
    _status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          awscli_users: []
        tasks:
          - name: omit no_log empty loop
            ansible.builtin.command: echo never
            no_log: '{{ item.no_log | default(omit) }}'
            with_items: '{{ awscli_users }}'
            when: 'awscli_users | default(None) != None'
      YAML

    output.must_include("skipping: [localhost]")
    output.wont_include("Callback dispatch")
  end

  # Issue #2378: a failing `when:` is recorded before the keyword
  # post-validation too, so the same export crash eats the failure's whole
  # display - no [ERROR] chain, no FAILED! line, no "...ignoring" - leaving
  # only the dispatch failure for v2_runner_on_failed. Found on
  # stylers.ansible-gitlab-runner's
  # `when: gitlab_runner_session_server_session_timeout`, a role default of
  # 1800.
  it "prints no error block for a when failure whose no_log resolves to omit" do
    status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: omit no_log when failure
            ansible.builtin.command: echo never
            no_log: '{{ hide_secrets | default(omit) }}'
            when: 1800
      YAML

    status.success?.must_equal(false)
    output.wont_include("[ERROR]")
    output.wont_include("fatal: [localhost]")
    output.wont_include("Task failed")
    output.must_include("[WARNING]: Callback dispatch 'v2_runner_on_failed' failed for plugin 'default': Type 'type' is unsupported for variable storage.")
    output.must_include("<class 'ansible.module_utils.common.sentinel.Sentinel'>")
    output.scan("[WARNING]: Callback dispatch 'v2_runner_on_failed'").size.must_equal(1)
    output.must_include("failed=1")
  end

  # `default(omit)` yields omit only when the variable is really absent: a
  # defined (falsy) one leaves no_log a bool, so the result exports fine and
  # the failure's usual block and dump print.
  it "keeps a when failure's block when its no_log variable is defined" do
    status, output = run_skipped_no_log_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          hide_secrets: false
        tasks:
          - name: defined no_log when failure
            ansible.builtin.command: echo never
            no_log: '{{ hide_secrets | default(omit) }}'
            when: 1800
      YAML

    status.success?.must_equal(false)
    output.must_include("A 'when' expression failed")
    output.must_include("fatal: [localhost]: FAILED!")
    output.wont_include("Callback dispatch")
    output.must_include("failed=1")
  end
end
