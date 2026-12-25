require "../minitest_helper"
require "./cli_test_helpers"

describe "krikri-playbook CLI (--gathering/meta)" do
  include CLITestSupport

  describe "--gathering" do
    it "defaults to implicit: every play re-gathers facts" do
      # ANSIBLE_GATHERING (a Ansible config var this engine also
      # reads, see krikri-playbook.cr) is explicitly cleared here - this
      # assertion is specifically about the DEFAULT when nothing
      # overrides it, which would otherwise leak in from a developer's
      # own shell environment and falsely fail this spec.
      status, output = run_playbook(
        "test-gathering-smart-quick.yml",
        [] of String,
        inventory: TESTSERVERS_LOCAL_INVENTORY,
        env: {"ANSIBLE_GATHERING" => nil}
      )

      status.success?.must_equal(true)
      output.scan("TASK [Gathering Facts]").size.must_equal(3)
    end

    it "smart: gathers each host at most once per run" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      output.scan("TASK [Gathering Facts]").size.must_equal(1)
    end

    it "smart: later plays still see the facts gathered by the first" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # The whole point: skipping the round trip must not mean skipping
      # the facts. All three plays resolve ansible_kernel, none falls
      # back to the default('MISSING') - asserted on the rendered JSON
      # lines, because the deprecation Origin block quotes the raw msg:
      # source line that carries the fallback text.
      output.wont_include("kernel=MISSING")
      output.scan(/"msg": "play\d kernel=/).size.must_equal(3)
    end

    it "smart and implicit produce the same task results, differing only in gathering" do
      _, implicit_output = run_playbook(
        "test-gathering-smart-quick.yml", [] of String, inventory: TESTSERVERS_LOCAL_INVENTORY
      )
      _, smart_output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      %w[play1 play2 play3].each do |play|
        implicit_line = implicit_output.lines.find(&.includes?(%(msg": "#{play} kernel=)))
        smart_line = smart_output.lines.find(&.includes?(%(msg": "#{play} kernel=)))
        smart_line.must_equal(implicit_line)
      end
    end

    it "explicit: gathers only for plays that actually wrote gather_facts: true" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "explicit"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Every play in that fixture writes `gather_facts: true`, so
      # explicit gathers for all three - the mode differs from implicit
      # only for plays that leave gather_facts unset.
      output.scan("TASK [Gathering Facts]").size.must_equal(3)
    end

    it "explicit: does not gather for a play that leaves gather_facts unset" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "explicit"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Plays 1 and 3 leave gather_facts unset; play 2 sets it to false.
      output.wont_include("TASK [Gathering Facts]")
    end

    it "meta: clear_facts forces a re-gather in the next play under smart" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # Without the clear_facts this would be 1; the clear in play 2 makes
      # play 3 gather again. Matches ansible-core 2.19.4 exactly.
      output.scan("TASK [Gathering Facts]").size.must_equal(2)
      output.wont_include("kernel=MISSING")
    end

    it "meta: produces no per-host output line and no recap credit" do
      status, output = run_playbook(
        "test-meta-clear-facts-quick.yml", ["--gathering", "smart"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(true)
      # ansible-core prints the TASK banner for a meta task but no `ok:`
      # beneath it, and excludes it from the recap total - the 2
      # implicit Gathering Facts tasks (plays 1 and 3 under smart, see
      # the re-gather case above) each count as ok=1 like any
      # successful task, so 2 gathers + 2 debug tasks is 4, not 2.
      output.must_include("TASK [clear the gathered facts]")
      output.must_match(/ok=4\b/)
    end

    it "meta: flush_handlers runs pending handlers immediately, not just at end-of-play" do
      # meta: flush_handlers runs pending handlers immediately mid-play so
      # later tasks see their side effects; only newly notified handlers
      # are pending at the end-of-play flush.
      status, output = run_playbook("test-meta-flush-handlers-quick.yml", [] of String)

      status.success?.must_equal(true)
      task_order = output.lines.select { |line| line.starts_with?("TASK [") || line.starts_with?("HANDLER [") || line.starts_with?("RUNNING HANDLER [") }
      handler_index = task_order.index(&.includes?("HANDLER [my flush handler]"))
      after_index = task_order.index(&.includes?("TASK [after the flush]"))
      handler_index.wont_be_nil
      after_index.wont_be_nil
      (handler_index.as(Int32) < after_index.as(Int32)).must_equal(true)

      # The handler fired exactly once - the mid-play flush picked it up,
      # and the implicit end-of-play flush must not re-run it a second
      # time (ansible-playbook's own flush_handlers semantics: only
      # handlers notified SINCE the last flush are pending).
      output.scan("HANDLER [my flush handler]").size.must_equal(1)
    end

    it "meta: end_host stops only the current host, not others" do
      # end_host ends the play for the current host without failing it;
      # other hosts keep running, and the ended host's pending notified
      # handler is suppressed.
      status, output = run_playbook(
        "test-meta-end-host-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      output.must_include("ran for hosttwo")
      output.wont_include("ran for hostone")
      output.wont_include("HANDLER [my end_host handler]")
    end

    it "meta: end_play stops every currently-active host, not just the one that triggers it" do
      # Ansible's own doc: "causes the play to end without failing
      # the host(s). Note that this affects all hosts." Verified live
      # against ansible-playbook: genuinely global - hosttwo's own
      # when: skips this exact task entirely (never itself executes it)
      # but still gets blocked from the task after it, the moment
      # hostone's when: makes IT execute end_play.
      status, output = run_playbook(
        "test-meta-end-play-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      output.wont_include("should never print")
    end

    it "meta: clear_host_errors excludes a failed host from the rest of this play but not the next one" do
      # Ansible's own doc: "clears the failed state... available
      # for targeting in subsequent plays, but not continue execution in
      # the current play." Verified live against ansible-playbook,
      # including the non-obvious part: clearing is global (acts on
      # every failed host in the play), not scoped to whichever host(s)
      # happen to still be active enough to individually execute this
      # meta task - the failed host itself is ALREADY excluded from this
      # task too, so scoping to the executing host alone would make the
      # feature unusable.
      status, output = run_playbook(
        "test-meta-clear-host-errors-quick.yml", [] of String, inventory: TWO_LOCAL_HOSTS_INVENTORY
      )

      status.success?.must_equal(true)
      # Same play: only hosttwo (never failed) reaches the task after
      # clear_host_errors - hostone stays excluded from the REST of this
      # play despite its error being cleared.
      output.must_include("same play ran for hosttwo")
      output.wont_include("same play ran for hostone")
      # Next play: both hosts are back, including hostone.
      output.must_include("next play ran for hostone")
      output.must_include("next play ran for hosttwo")
    end

    it "meta: noop does nothing and execution continues normally" do
      status, output = run_playbook("test-meta-noop-quick.yml", [] of String)

      status.success?.must_equal(true)
      output.must_include("reached after noop")
    end

    it "meta: end_role skips the calling role's remaining tasks but not the play's" do
      # ansible-core 2.18+ (verified live against 2.19.4: identical task
      # flow and recap - the ended role's remaining tasks are consumed
      # silently, with no banner and no skipped= counter bump, while the
      # play's own tasks after the role keep running).
      status, output = run_playbook("test-meta-end-role-quick.yml", [] of String)

      status.success?.must_equal(true)
      output.must_include("role task one ran")
      # The post-end_role role task: silently consumed - no banner, no
      # result, no recap counter.
      output.wont_include("role task three")
      # The play's own task after the role still runs.
      output.must_include("play task after role")
      output.must_include("ok=2")
    end

    it "meta: end_role outside a role aborts the run with Ansible's parse error" do
      # Ansible rejects end_role at parse time wherever the role
      # context is absent (helpers.py's load_list_of_tasks), rc=4 -
      # verified live against ansible-core 2.19.4, including that a
      # when: false guard does NOT save it.
      tmp = write_scratch_playbook("meta-end-role-outside.yml", <<-YAML)
        - name: end_role outside a role
          hosts: localhost
          gather_facts: false
          tasks:
            - name: end the role
              ansible.builtin.meta: end_role
        YAML
      status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
      status.exit_code.must_equal(4)
      output.must_include("Cannot execute 'end_role' from outside of a role")
    end

    it "meta: reset_connection lets execution continue and counts in no recap bucket" do
      # Ansible's result is a META: vv line only (msg "reset
      # connection", changed: False) - no recap bucket, execution
      # continues. Connection dropping itself is exercised live (it needs
      # real daemons); the task-flow contract is what a spec can pin.
      tmp = write_scratch_playbook("meta-reset-connection.yml", <<-YAML)
        - name: reset connection smoke test
          hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: reset the connection
              ansible.builtin.meta: reset_connection

            - name: after the reset
              ansible.builtin.debug:
                msg: "reached after reset_connection"
        YAML
      status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
      status.success?.must_equal(true)
      output.must_include("reached after reset_connection")
      output.must_include("ok=1")
    end

    it "reports an unsupported meta action instead of treating it as a no-op" do
      # A meta action Ansible does not recognize fails the RUN at
      # strategy time - not at parse, and not as a silent no-op that
      # would change what the playbook means. Live-verified against
      # ansible-core 2.19.11: the PLAY/TASK banners print, then the
      # strategy's own AnsibleError surfaces as "[ERROR]: invalid meta
      # action requested: frobnicate" on stderr with the task's Origin
      # block, rc 1, and NO recap (the raise happens before any task
      # result exists, so ignore_errors: never applies - it is not the
      # per-task "Warning: Skipping task" degradation either).
      tmp = write_scratch_playbook("meta-unsupported.yml", <<-YAML)
        - name: unsupported meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: frobnicate
        YAML
      status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
      output.must_include("TASK [frobnicate]")
      output.must_include("[ERROR]: invalid meta action requested: frobnicate")
      output.must_include("Origin: ")
      # and the task genuinely did not run
      output.wont_include("frobnicate the florb")
      # no recap - the run aborted before it could be printed
      output.wont_include("PLAY RECAP")
      status.success?.must_equal(false)
    end

    it "reports a null/mapping meta value as the literal None at strategy time" do
      # Ansible reads the meta action from the task args' _raw_params
      # (task.py's _get_meta): a null value, an empty string, or a
      # mapping (`meta: {free_form: noop}` - the generator's happy shape)
      # leaves _raw_params unset, and the strategy reports the action as
      # the literal None - banners first, then "[ERROR]: invalid meta
      # action requested: None" on stderr with the Origin, rc 1, no
      # recap (live-verified vs 2.19.11). Not a parse-time skip.
      tmp = write_scratch_playbook("meta-null.yml", <<-YAML)
        - name: null meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta:
                free_form: noop
        YAML
      status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
      output.must_include("PLAY [null meta]")
      output.must_include("TASK [frobnicate]")
      output.must_include("[ERROR]: invalid meta action requested: None")
      output.wont_include("Warning: Skipping")
      output.wont_include("PLAY RECAP")
      status.success?.must_equal(false)
    end

    it "reports an unsupported meta action even when the task's when: is false" do
      # Ansible's _execute_meta only reaches _evaluate_conditional from
      # inside its recognized branches, so an unrecognized action raises
      # before the task's own when: is looked at: the TASK banner prints
      # and the run aborts with the invalid-action [ERROR], rc 1 and no
      # recap - never a "skipping:" line (live-verified vs 2.21.6 with
      # `meta: flush_handlers_bogus` under a false when: plus
      # ignore_errors:, issue #1233's generated shape).
      tmp = write_scratch_playbook("meta-unsupported-when-false.yml", <<-YAML)
        - name: unsupported meta under a false when
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: frobnicate
              ignore_errors: true
              when: false
        YAML
      status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
      output.must_include("TASK [frobnicate]")
      output.must_include("[ERROR]: invalid meta action requested: frobnicate")
      output.must_include("Origin: ")
      output.wont_include("skipping:")
      output.wont_include("PLAY RECAP")
      status.success?.must_equal(false)
    end

    it "reports an unsupported meta action inside a when:-false block" do
      # The block's condition is inherited onto each child, but real still
      # reaches the child meta task's own action check before any
      # conditional handling: the child's TASK banner prints, then the
      # invalid-action [ERROR] aborts the run - no skipping line for it
      # and no recap (live-verified vs 2.21.6).
      tmp = write_scratch_playbook("meta-unsupported-block.yml", <<-YAML)
        - name: unsupported meta under a false block
          hosts: testservers
          gather_facts: false
          tasks:
            - name: gated block
              when: false
              block:
                - name: frobnicate
                  ansible.builtin.meta: frobnicate
        YAML
      status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
      output.must_include("TASK [frobnicate]")
      output.must_include("[ERROR]: invalid meta action requested: frobnicate")
      output.must_include("Origin: ")
      output.wont_include("skipping:")
      output.wont_include("PLAY RECAP")
      status.success?.must_equal(false)
    end

    it "warns on stderr when pause would prompt with a non-interactive stdin" do
      # Ansible 2.19.11, live-verified with stdin from /dev/null: `pause: {}`
      # (no duration - the action always prompts for Enter) raises
      # AnsiblePromptNoninteractive, the action warns ONCE globally
      # (Display deduplicates warnings) and continues immediately - the
      # task is ok. Krikri never blocks on stdin, so it must still emit
      # the warning its behavior implies.
      tmp = write_scratch_playbook("pause-noninteractive.yml", <<-YAML)
        - name: pause without duration
          hosts: localhost
          gather_facts: false
          tasks:
            - name: wait for enter
              ansible.builtin.pause: {}
        YAML
      status, output = run_tmp_playbook(tmp, LOCALHOST_LOCAL_INVENTORY)
      output.must_include(
        "[WARNING]: Not waiting for response to prompt as stdin is not interactive")
      output.must_include("ok: [localhost]")
      status.success?.must_equal(true)
    end

    it "refuses a non-string free-form meta value at playbook-load time" do
      # Ansible's mod_args refuses a non-string, non-mapping free-form value
      # when loading the playbook - "[ERROR]: unexpected parameter type
      # in action: <class 'ansible.module_utils._internal._datatag.
      # _AnsibleTaggedInt'>", rc 4, no banners (live-verified vs 2.19.11).
      tmp = write_scratch_playbook("meta-int.yml", <<-YAML)
        - name: int meta
          hosts: testservers
          gather_facts: false
          tasks:
            - name: frobnicate
              ansible.builtin.meta: 5
        YAML
      status, output = run_tmp_playbook(tmp, TESTSERVERS_LOCAL_INVENTORY)
      output.must_include("[ERROR]: unexpected parameter type in action: " \
                          "<class 'ansible.module_utils._internal._datatag._AnsibleTaggedInt'>")
      output.must_include("Origin: ")
      output.wont_include("PLAY [")
      status.exit_code.must_equal(4)
    end

    it "meta: refresh_inventory re-reads a dynamic inventory script without adding hosts to the current play" do
      # Ansible's own doc, verified live: "neither refresh_inventory
      # nor add_host add hosts to the hosts the current play iterates
      # over" - only a LATER play's own hosts: pattern match sees newly-
      # appeared hosts. The dynamic inventory script here reports 1 host
      # normally, 2 once a marker file exists - play 1 creates that
      # marker then refreshes, but must still only see the original
      # host; play 2 must see both.
      script = spec_tmp_path("dynamic-inventory-refresh.sh")
      marker = spec_tmp_path("dynamic-inventory-refresh-marker")
      File.write(script, <<-SH)
        #!/bin/sh
        if [ -f #{marker} ]; then
          echo '{"all":{"hosts":["hostone","hosttwo"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"},"hosttwo":{"ansible_connection":"local"}}}}'
        else
          echo '{"all":{"hosts":["hostone"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"}}}}'
        fi
        SH
      File.chmod(script, 0o755)

      tmp = write_scratch_playbook("meta-refresh-inventory.yml", <<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: create marker
              ansible.builtin.file:
                path: #{marker}
                state: touch
              delegate_to: localhost
            - name: refresh
              ansible.builtin.meta: refresh_inventory
            - name: play1 saw it
              ansible.builtin.debug:
                msg: "play1 saw {{ inventory_hostname }}"
        - hosts: all
          gather_facts: false
          tasks:
            - name: play2 saw it
              ansible.builtin.debug:
                msg: "play2 saw {{ inventory_hostname }}"
        YAML
      status, output = run_tmp_playbook(tmp, script)

      status.success?.must_equal(true)
      output.must_include("play1 saw hostone")
      output.wont_include("play1 saw hosttwo")
      output.must_include("play2 saw hostone")
      output.must_include("play2 saw hosttwo")
    end

    it "meta: noop/refresh_inventory/reset_connection warn that a when: is unsupported and still take effect" do
      # Ansible's strategy reads these three actions' `when:` only to warn
      # ("<action> task does not support when conditional"); it never
      # evaluates it, so a false - or an undefined-variable - conditional
      # neither skips the task nor fails the run, and a gated
      # refresh_inventory still re-reads the inventory. Live-verified
      # against ansible-core 2.21.6 with a dynamic inventory script that
      # only reports the second host once the marker exists (plays 2's own
      # host list then sees it, exactly like the ungated case).
      script = spec_tmp_path("dynamic-inventory-meta-when.sh")
      marker = spec_tmp_path("dynamic-inventory-meta-when-marker")
      File.write(script, <<-SH)
        #!/bin/sh
        if [ -f #{marker} ]; then
          echo '{"all":{"hosts":["hostone","hosttwo"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"},"hosttwo":{"ansible_connection":"local"}}}}'
        else
          echo '{"all":{"hosts":["hostone"]},"_meta":{"hostvars":{"hostone":{"ansible_connection":"local"}}}}'
        fi
        SH
      File.chmod(script, 0o755)

      tmp = write_scratch_playbook("meta-when-unsupported.yml", <<-YAML)
        - hosts: all
          gather_facts: false
          tasks:
            - name: create marker
              ansible.builtin.file:
                path: #{marker}
                state: touch
              delegate_to: localhost
            - name: noop gated by a false when
              ansible.builtin.meta: noop
              when: false
            - name: refresh gated by an undefined-variable when
              ansible.builtin.meta: refresh_inventory
              when: meta_when_undefined_var
            - name: reset gated by a false when
              ansible.builtin.meta: reset_connection
              when: false
            - name: flush handlers with a when (supported, no warning)
              ansible.builtin.meta: flush_handlers
              when: true
            - name: after the meta tasks
              ansible.builtin.debug:
                msg: still running
        - hosts: all
          gather_facts: false
          tasks:
            - name: play2 view
              ansible.builtin.debug:
                msg: "play2 saw {{ inventory_hostname }}"
        YAML
      status, output = run_tmp_playbook(tmp, script)

      status.success?.must_equal(true)
      output.must_include("[WARNING]: noop task does not support when conditional")
      output.must_include("[WARNING]: refresh_inventory task does not support when conditional")
      output.must_include("[WARNING]: reset_connection task does not support when conditional")
      output.wont_include("flush_handlers task does not support when conditional")
      output.wont_include("Error while evaluating conditional")
      output.wont_include("skipping:")
      output.must_include("still running")
      output.must_include("play2 saw hostone")
      output.must_include("play2 saw hosttwo")
    end

    it "rejects an unknown gathering mode" do
      status, output = run_playbook(
        "test-gathering-smart-quick.yml", ["--gathering", "bogus"], inventory: TESTSERVERS_LOCAL_INVENTORY
      )

      status.success?.must_equal(false)
      output.must_include("--gathering must be 'implicit', 'explicit' or 'smart'")
    end
  end
end
