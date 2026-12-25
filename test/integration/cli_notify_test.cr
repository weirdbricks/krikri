require "../minitest_helper"
require "./cli_test_helpers"

describe "krikri-playbook CLI (notify)" do
  include CLITestSupport

  # Ansible aborts the run at the notifying task, prints one
  # "[ERROR]: The requested handler ... was not found in either the main
  # handlers list nor in the listening handlers list" line and exits 1
  # with no PLAY RECAP - but ONLY when the notification actually fires.
  # Every expectation here was verified against ansible-core 2.19.4
  # running the equivalent playbook, including the exit codes.
  describe "notify: naming a nonexistent handler" do
    it "aborts the run with rc=1 when a CHANGED task notifies it" do
      write_scratch_playbook("notify_missing_changed.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: changes and notifies a missing handler
                ansible.builtin.command: echo hi
                notify: no_such_handler
              - name: after
                ansible.builtin.debug:
                  msg: should never be reached
            handlers:
              - name: real handler
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_changed.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'no_such_handler' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("should never be reached")
      output.wont_include("PLAY RECAP")
    end

    it "does not abort when the notifying task is unchanged - Ansible notifies nothing" do
      write_scratch_playbook("notify_missing_unchanged.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: does not change but notifies a missing handler
                ansible.builtin.debug:
                  msg: nochange
                notify: no_such_handler
              - name: after
                ansible.builtin.debug:
                  msg: reached
            handlers:
              - name: real handler
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_unchanged.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("reached")
      output.wont_include("was not found in either")
    end

    it "does not abort when the notifying task is skipped by its when:" do
      write_scratch_playbook("notify_missing_skipped.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: skipped, notifies a missing handler
                ansible.builtin.command: echo hi
                when: false
                notify: no_such_handler
              - name: after
                ansible.builtin.debug:
                  msg: reached
            handlers:
              - name: real handler
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_skipped.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("reached")
      output.wont_include("was not found in either")
    end

    # A looped task's templated notify resolves per item with the loop var
    # bound, not once against the task-level context.
    it "resolves a looped task's templated notify per item" do
      write_scratch_playbook("notify_looped_templated.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: looped task with an item-templated notify
                ansible.builtin.command: echo hi
                loop:
                  - a
                  - b
                notify: "Restart {{ item }}"
            handlers:
              - name: Restart a
                ansible.builtin.debug:
                  msg: restarted a
              - name: Restart b
                ansible.builtin.debug:
                  msg: restarted b
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_templated.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("RUNNING HANDLER [Restart a]")
      output.must_include("RUNNING HANDLER [Restart b]")
      output.wont_include("was not found in either")
    end

    # Real's per-item notify shape, verified live vs 2.19.11: a
    # when:-false item's early return carries no _ansible_notify, so only
    # the executed item's rendered name is ever notified.
    it "does not notify a looped task's when:-false item's rendered name" do
      write_scratch_playbook("notify_looped_when_skipped.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: looped task with an item-templated notify, one item gated off
                ansible.builtin.command: echo hi
                loop:
                  - a
                  - b
                when: item == 'a'
                notify: "Restart {{ item }}"
            handlers:
              - name: Restart a
                ansible.builtin.debug:
                  msg: restarted a
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_when_skipped.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("RUNNING HANDLER [Restart a]")
      output.wont_include("RUNNING HANDLER [Restart b]")
      output.wont_include("was not found in either")
    end

    # A rendered per-item name matching no handler aborts with the
    # RENDERED name in the error (real 2.19.11: "The requested handler
    # 'Restart b' was not found..."), not the raw template text.
    it "aborts with the rendered name when a looped item's notify matches no handler" do
      write_scratch_playbook("notify_looped_missing.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: looped task with an item-templated notify, second name undefined
                ansible.builtin.command: echo hi
                loop:
                  - a
                  - b
                notify: "Restart {{ item }}"
            handlers:
              - name: Restart a
                ansible.builtin.debug:
                  msg: restarted a
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_looped_missing.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'Restart b' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("Restart undefined")
      output.wont_include("PLAY RECAP")
    end

    it "catches a bad notify inside an include_tasks:-loaded file, which no parse-time sweep can see" do
      # A bad notify inside an include_tasks:-loaded file aborts the whole
      # run, not a per-task "Failed to load included tasks" failure.
      write_scratch_playbook("notify_missing_inner.yml", <<-YAML)
          - name: inner changes and notifies a missing handler
            ansible.builtin.command: echo hi
            notify: restart apache
          YAML

      write_scratch_playbook("notify_missing_include.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: include it
                ansible.builtin.include_tasks: notify_missing_inner.yml
              - name: after
                ansible.builtin.debug:
                  msg: should never be reached
            handlers:
              - name: Restart httpd
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_missing_include.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'restart apache' was not found")
      output.wont_include("Failed to load included tasks")
      output.wont_include("should never be reached")
    end

    it "accepts a notify: that matches a handler's listen: topic" do
      write_scratch_playbook("notify_listen_topic.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: notify a listen topic
                ansible.builtin.command: echo hi
                notify: webserver restarted
            handlers:
              - name: restart httpd
                listen: webserver restarted
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_listen_topic.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.wont_include("was not found in either")
    end

    it "accepts a notify: whose matching handler's own name: is a template" do
      write_scratch_playbook("notify_templated_handler.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            vars:
              svc: httpd
            tasks:
              - name: notify the rendered name
                ansible.builtin.command: echo hi
                notify: "Restart httpd"
            handlers:
              - name: "Restart {{ svc }}"
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_templated_handler.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.wont_include("was not found in either")
    end

    it "rejects a role-qualified notify: whose qualifier is not the handler's own role (#3501, live vs 2.21.6)" do
      # Ansible's search set is {bare name, "<own role> : <name>"} only:
      # "some_role : restart httpd" against a play handler matches
      # nothing and aborts with the not-found error (rc=1, no recap).
      write_scratch_playbook("notify_role_qualified.yml", <<-YAML)
          - hosts: localhost
            connection: local
            gather_facts: false
            tasks:
              - name: notify role-qualified
                ansible.builtin.command: echo hi
                notify: "some_role : restart httpd"
            handlers:
              - name: restart httpd
                ansible.builtin.debug:
                  msg: h
          YAML

      status, output = run_playbook(
        spec_tmp_path("notify_role_qualified.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(1)
      output.must_include("The requested handler 'some_role : restart httpd' was not found in either the main handlers list nor in the listening handlers list")
      output.wont_include("PLAY RECAP")
    end
  end

  describe "a notified handler with an empty loop: source" do
    it "is counted as skipped, not ok, matching ansible-playbook" do
      # A handler with an empty loop: source is skipped ("skipping:") and
      # counted as skipped= rather than ok=.
      write_scratch_playbook("empty_loop_handler_skipped.yml", <<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: notify a handler with nothing to loop over
              ansible.builtin.command: echo hi
              notify: reload things
          handlers:
            - name: reload things
              ansible.builtin.debug:
                msg: "{{ item }}"
              loop: "{{ [] }}"
        YAML

      status, output = run_playbook(
        spec_tmp_path("empty_loop_handler_skipped.yml"),
        [] of String,
        inventory: EXPLICIT_LOCALHOST_INVENTORY,
      )

      status.exit_code.must_equal(0)
      output.must_include("HANDLER [reload things]")
      output.must_include("skipping: [localhost]")
      output.must_include("ok=1")
      output.must_include("skipped=1")
    end
  end
end
