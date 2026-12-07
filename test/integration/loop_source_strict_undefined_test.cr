require "../minitest_helper"

# A genuinely undefined loop: source must FAIL the task at loop-resolution
# time, before the task body runs at all - Ansible's behavior,
# captured live against ansible-core 2.19.12 on Rocky 9.6 (round174
# differential matrix; scenario numbers cited per example).
#
# Note Ansible's wording here is a BARE "'x' is undefined" - it does
# NOT carry the "Error while evaluating conditional: " prefix its when:
# failures use (matrix scenario 13 vs 1). Ansible additionally wraps
# it in a generic "Task failed: " at the outer layer, exactly as it does
# for the when: case this engine already matches.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("loop-strict-undefined", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "undefined loop: source is strict" do
  # Scenario 1b - THE core bug. A task body that does NOT reference
  # `item` used to run once and SUCCEED (ok=1, exit 0). A body that DOES
  # reference item failed, but for the wrong reason ("'item' is
  # undefined"), which masked the gap in casual testing.
  it "fails, naming the loop-source variable, when the body does not reference item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ undefined_var }}"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-SHOULD-NOT-RUN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("'item' is undefined")
    output.wont_include("Error while evaluating conditional")
    output.wont_include("SENTINEL-SHOULD-NOT-RUN")
    output.must_include("failed=1")
  end

  # Issue #210 - a loop source that is a variable whose own stored value is
  # a complex template with an undefined name inside (`[undef] + extra`).
  # Ansible fails the task on the undefined name; the lenient expression
  # evaluator used to turn it into a single None item and the task ran.
  it "fails a loop over a template value that consumes an undefined name" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          base_list: "{{ [undef_name] + extra_list }}"
          extra_list: []
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ base_list }}"
            ignore_errors: true
          - name: sentinel
            ansible.builtin.debug:
              msg: "done"
      YAML

    status.exit_code.must_equal(0)
    output.must_include("'undef_name' is undefined")
    output.wont_include("item=None")
    output.must_include("ignored=1")
  end

  # Issue #210 - a guarded conditional whose guard routes AROUND its access
  # arm (`user_group.base if user_group is defined else user_name`, both
  # undefined). Ansible reads only the else arm, so the failure names
  # 'user_name'; krikri used to blame the access arm's root 'user_group'.
  it "names the else-arm variable of a guarded conditional" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: guarded
            ansible.builtin.debug:
              msg: "{{ user_group.base if user_group is defined else user_name }}"
            ignore_errors: true
      YAML

    status.exit_code.must_equal(0)
    output.must_include("Error while resolving value for 'msg': 'user_name' is undefined")
    output.wont_include("'user_group' is undefined")
  end

  # Scenario 1 - body DOES reference item: must now name the loop source,
  # not `item`.
  it "names the loop-source variable even when the body references item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("'item' is undefined")
  end

  # Scenarios 3, 4, 6b, 5a, 5b - every loop form is strict. with_fileglob
  # and with_first_found are a SEPARATE code path that used to skip
  # cleanly rather than fail.
  it "is strict for with_items: too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_items: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_dict: too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_dict: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_community.general.flattened: too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_community.general.flattened: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_fileglob: too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_fileglob: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_first_found: too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_first_found: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  # The two with_dict: YAML SHAPES really do diverge in Ansible
  # (live-verified against ansible-core 2.19.11): a bare scalar whose
  # template resolves to an empty list becomes the lookup's TERMS LIST
  # itself (zero terms -> zero loop items -> "skipping"), while an
  # explicit list-wrapped value is itself ONE lookup TERM, and
  # ansible-core 2.19's lookup/dict.py requires every term to be a
  # Mapping, so the same empty-list resolution HARD-FAILS. Round 180
  # (buluma.rsyslog, bare scalar) vs round 812006 (volker-raschek.git,
  # list-wrapped).
  it "skips a bare-scalar with_dict: source resolving to an empty list" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          empty_list: []
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_dict: "{{ empty_list }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.wont_include("expects a dictionary")
    output.must_include("failed=0")
  end

  it "fails a list-wrapped with_dict: source resolving to an empty list" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          empty_list: []
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            with_dict:
              - "{{ empty_list }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a dictionary")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  # Scenario 2 - the lenient escape hatch. Same bare/dotted-only
  # strictness boundary the when: work uses.
  it "stays lenient for a default() filter chain" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ undefined_var | default([]) }}"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-OK"
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.must_include("SENTINEL-OK")
    output.must_include("failed=0")
  end

  # Scenario 7 - when: is evaluated BEFORE the loop source on both
  # engines, so a false when: skips cleanly and never touches the
  # undefined loop var.
  it "lets a false when: skip the task without touching the loop source" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ undefined_var }}"
            when: false
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.wont_include("is undefined")
  end

  # buluma.mount's own assert.yml (round174). Ansible consults the
  # task's when: before treating an undefined loop source as fatal, and
  # a condition that REFERENCES the loop variable still counts: with
  # `item` unbound, `item.backup is defined` is false, so the task
  # SKIPS rather than failing. A sibling task with no when: at all, over
  # the same undefined source, still fails - that pairing is exactly
  # what buluma.mount recaps as `ok=4 failed=1 skipped=4` on both
  # engines.
  it "skips (not fails) when an item-referencing when: is false with item unbound" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: gated by item
            ansible.builtin.assert:
              that:
                - item.backup is boolean
            loop: "{{ undefined_var }}"
            when:
              - item.backup is defined
          - name: ungated over the same undefined source
            ansible.builtin.assert:
              that:
                - item.path is defined
            loop: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("skipping:")
    output.must_include("'undefined_var' is undefined")
    output.must_include("skipped=1")
    output.must_include("failed=1")
  end

  # A normally-resolving loop whose when: references the item must be
  # unaffected - the when: is still evaluated PER ITEM, not once against
  # an unbound item (which would wrongly skip the whole loop).
  it "still evaluates an item-referencing when: per item for a resolvable loop" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          rows:
            - {name: "keep", enabled: true}
            - {name: "drop", enabled: false}
        tasks:
          - name: per item
            ansible.builtin.debug:
              msg: "ran {{ item.name }}"
            loop: "{{ rows }}"
            when: item.enabled
      YAML

    status.success?.must_equal(true)
    output.must_include("ran keep")
    output.wont_include("ran drop")
  end

  # Round 701114/821007 (redhat_sap.sap_hana_hsr), all three shapes below
  # live-verified against ansible-playbook 2.19.11 in isolated minimal
  # playbooks. Ansible consults the task's own when: BEFORE the loop
  # source is ever templated, and what the when: itself references decides
  # the verdict on an undefined loop source:
  #
  #   A) when: is a clean literal (false), the undefined reference lives
  #      only inside the loop source -> the when: short-circuits the task
  #      to skipped and the loop is never rendered;
  #   B) when: references a genuinely SEPARATE undefined variable (nothing
  #      to do with the loop) while the loop source is ALSO undefined ->
  #      the task FAILS with the loop's own error, it does not skip;
  #   C) when: references the yet-unbound loop variable itself (`item` /
  #      item.* / item[..], e.g. `item.backup is defined`) -> reads as
  #      false and the task skips (Ansible's own documented
  #      item-unbound-before-loop-known leniency) - but only for
  #      undefined-tolerant conditionals; issue #337 (test below) showed
  #      a bare access (`not item.enabled`) over an undefined TEMPLATED
  #      `with_items` source fails with the loop source's error in real
  #      2.19 instead, naming neither `item` nor the when:
  #
  # The distinguishing factor is whether the when:'s undefined reference
  # is the loop variable or an independently-undefined one - not "is
  # something undefined" (which is what the old swallow-all leniency got
  # wrong for B).
  it "skips a clean-false when: without ever touching an undefined embedded loop-source template (A)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            loop:
              - "/foo/{{ some_other_undefined }}/bar"
            when: false
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-A"
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.must_include("SENTINEL-A")
    output.wont_include("is undefined")
    output.must_include("skipped=1")
    output.must_include("failed=0")
  end

  # Issue #774 (dilerous.vxflex_createcluster): a with_<lookup>: keyword's
  # lookup plugin that RUNS and FAILS (a missing file for ini) is a task
  # failure even behind a false when: - real evaluates the loop source's
  # lookup before any conditional (live-verified vs 2.19.11: the bodyless
  # Origin: <unknown> + invoke_lookup() [ERROR] block and a bare msg-only
  # fatal), where an UNDEFINED term variable under the same false when:
  # still skips (shape A above). Only a lookup FAILURE may cross the
  # when-gate; the bodyless block shape is what the with_ keyword
  # machinery prints, never the generic Task-failed chain.
  it "fails a failing with_ini: lookup even behind a false when: (issue #774)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            with_ini:
              - "k type=properties file=/nonexistent-krikri-774/conf.txt"
            when: false
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-774"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: The lookup plugin 'ini' failed: Invalid filename None.")
    output.must_include("Origin: <unknown>")
    output.must_include("invoke_lookup()")
    output.must_include(%(fatal: [localhost]: FAILED! => {"msg": "The lookup plugin 'ini' failed: Invalid filename None."}))
    output.wont_include("SENTINEL-774")
    output.must_include("failed=1")
  end

  # Same ordering for a lookup failing INSIDE the loop source's own
  # template: real pins the fatal's Origin at the loop keyword's VALUE
  # token (no invoke_lookup() frame - live-verified vs 2.19.11).
  it "fails an in-template query() lookup behind a false when: with the loop-value Origin (issue #774)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            loop: "{{ query('ini', 'k type=properties file=/nonexistent-krikri-774/conf.txt') }}"
            when: false
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-774Q"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("The lookup plugin 'ini' failed: Invalid filename None.")
    output.wont_include("invoke_lookup()")
    output.wont_include("SENTINEL-774Q")
    output.must_include("failed=1")
  end

  it "fails with the LOOP's error when the when: references an unrelated undefined variable (B)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            loop:
              - "/foo/{{ some_other_undefined }}/bar"
            when: some_undefined_var == 'primary'
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-B"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'some_other_undefined' is undefined")
    # Real 2.21.6 does not silently discard the conditional that raised while
    # the loop list rendered: it displays its own [ERROR] block (deferred to
    # stderr) before re-raising the saved loop error, so the unrelated
    # undefined name appears - inside that block, never as the failure itself
    # (issues #1867 and #1869, live-verified vs 2.21.6).
    output.must_include("[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'some_undefined_var' is undefined")
    output.must_include(%({"msg": "Task failed: 'some_other_undefined' is undefined"}))
    output.wont_include("skipping:")
    output.wont_include("SENTINEL-B")
    output.must_include("failed=1")
  end

  it "skips (not fails) when the when: references the unbound loop variable itself (C)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            loop:
              - "/foo/{{ some_other_undefined }}/bar"
            when: item.backup is defined
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-C"
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.must_include("SENTINEL-C")
    output.wont_include("is undefined")
    output.must_include("skipped=1")
    output.must_include("failed=0")
  end

  # Issue #337 - the item-unbound skip above is NOT purely name-shaped:
  # real 2.19 only gives the unbound-`item` leniency to conditionals
  # that tolerate an undefined reference (`is defined` / `is undefined`
  # / `default(...)`). A bare access over an undefined TEMPLATED loop
  # source (`with_items: ["{{ sites }}"]`) fails with the loop source's
  # own 'sites' is undefined - the unbound `item` in the when: must
  # neither mask it as a skip nor be blamed for the failure (2.21.6 does
  # display that when: failure as its own block ahead of the loop error,
  # see issue #1869).
  it "fails with the loop source's undefined error when a bare item access sits in the when:" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            with_items: ["{{ sites }}"]
            when: not item.enabled
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-D"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'sites' is undefined")
    output.must_include("[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    output.must_include(%({"msg": "Task failed: 'sites' is undefined"}))
    output.wont_include("skipping:")
    output.wont_include("SENTINEL-D")
    output.must_include("failed=1")
  end

  # Issue #808 (reddec.tinc_boot): a looped task whose when: is itself a
  # BROKEN conditional (ansible-core 2.19's non-boolean result refusal -
  # `when: "x | length"` over an empty string resolves to an int) and
  # whose loop source is ALSO undefined must fail with the LOOP source's
  # error. Real 2.19.11 (live-verified) swallows any pre-loop
  # conditional-evaluation error - only a cleanly-False verdict
  # short-circuits the task - and proceeds to the loop source, so the
  # loop's own error wins; probing the when: non-strictly turned the
  # broken conditional into a clean False, the task was treated as
  # skippable, and the failure surfaced as the conditional error instead.
  it "fails with the loop's error when the when: is a broken non-boolean conditional" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          entry_group: ''
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            with_items: "{{ no_such_list }}"
            when: "entry_group | length"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-808"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'no_such_list' is undefined")
    # 2.21.6 also displays the broken conditional itself - as the longer
    # chained block (its bare clause label, the detail, and the
    # ALLOW_BROKEN_CONDITIONALS hint) - before re-raising the loop error
    # (issue #1869, live-verified vs 2.21.6).
    output.must_include("[ERROR]: A 'when' expression failed: Conditional result (False) was derived from value of type 'int'")
    output.must_include("Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.")
    output.must_include(%({"msg": "Task failed: 'no_such_list' is undefined"}))
    output.wont_include("SENTINEL-808")
    output.must_include("failed=1")
  end

  # The role's own shape: the undefined loop source is a `groups[<var>]`
  # subscript whose key variable defaults to an empty string, so the
  # templated subscript itself raises (ansible's lazy groups dict reports
  # it as an attribute error on '') - the loop error must still win over
  # the broken `when: "tinc_boot_entry_group | length"`.
  it "fails with the groups[] subscript error when the entry-group key is empty" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          tinc_boot_entry_group: ''
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "ran {{ item }}"
            with_items: "{{ groups[tinc_boot_entry_group] }}"
            when: "tinc_boot_entry_group | length"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-808G"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("has no attribute ''")
    output.must_include("[ERROR]: A 'when' expression failed: Conditional result (False) was derived from value of type 'int'")
    output.must_include("Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.")
    output.wont_include("SENTINEL-808G")
    output.must_include("failed=1")
  end

  # Issue #1869 (drew1kun.dnscrypt): the loop source is a dict-subscript miss
  # ('json' on a registered result that never got one) while the when: LIST
  # dereferences the still-unbound `item`. Real displays the conditional's
  # own failure - one-record block, clause label + detail, Origin at the
  # failing CLAUSE's value token - and only then re-raises the loop error,
  # so the transcript carries both blocks (live-verified vs 2.21.6).
  it "shows the deferred loop error's when: failure as its own block (issue #1869)" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          latest:
            failed: false
          arch:
            archive: linux_arm64
        tasks:
          - name: t
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: "{{ latest['json']['assets'] }}"
            when:
              - not latest.failed
              - arch.archive in item.name
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-1869"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    # The Origin belongs to the failing CLAUSE (`arch.archive in item.name`),
    # never the task's name key or the with_items keyword.
    output.must_match(/:15:11\n/)
    output.must_include("^ column 11")
    output.must_include(%({"msg": "Task failed: object of type 'dict' has no attribute 'json'"}))
    # The when: block comes FIRST - real displays it before the loop error.
    when_block = output.index("A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    loop_error = output.index("object of type 'dict' has no attribute 'json'")
    assert_equal(true, !!when_block && !!loop_error && when_block.as(Int32) < loop_error.as(Int32))
    output.wont_include("skipping:")
    output.wont_include("SENTINEL-1869")
    output.must_include("failed=1")
  end

  # Scenario 11b - a DEFINED empty list still skips, it is not an error.
  it "skips a defined empty list" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          emptylist: []
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ emptylist }}"
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
  end

  # Scenario 14 - ignore_errors: still suppresses it normally.
  it "is suppressed by ignore_errors: true" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ undefined_var }}"
            ignore_errors: true
          - name: after
            ansible.builtin.debug:
              msg: "AFTER-RAN"
      YAML

    status.success?.must_equal(true)
    output.must_include("AFTER-RAN")
    output.must_include("ignored=1")
  end

  # Scenarios 12a/12b - include_tasks:/include_role: must fail BEFORE the
  # included content is entered. Ansible never reaches it; this
  # engine used to enter and start running it.
  it "fails include_tasks: without entering the included file" do
    inner = File.tempname("loop-strict-inner", ".yml")
    File.write(inner, <<-YAML)
      - name: inner
        ansible.builtin.debug:
          msg: "INNER-SHOULD-NOT-RUN"
      YAML

    begin
      status, output = run_playbook(<<-YAML)
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: inc
              ansible.builtin.include_tasks: #{inner}
              loop: "{{ undefined_var }}"
        YAML

      status.exit_code.must_equal(2)
      output.must_include("'undefined_var' is undefined")
      output.wont_include("INNER-SHOULD-NOT-RUN")
    ensure
      File.delete(inner) if File.exists?(inner)
    end
  end

  # Scenario 12c - include_vars: used to leak the engine's own
  # "undefined" sentinel through as a literal FILENAME
  # ("include_vars: file not found: undefined").
  it "fails include_vars: without trying to open a file named 'undefined'" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: inc
            ansible.builtin.include_vars: "{{ item }}"
            loop: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("file not found: undefined")
  end

  # Scenario 10 - a handler's own undefined loop: source. This example
  # also guards the exit-code path: a failed handler must actually mark
  # the RUN as failed, not just print and recap failed=1 while exiting 0.
  it "fails a handler's undefined loop: source and marks the run failed" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: trigger
            ansible.builtin.debug:
              msg: triggering
            changed_when: true
            notify: gated handler
        handlers:
          - name: gated handler
            ansible.builtin.debug:
              msg: "static text"
            loop: "{{ undefined_var }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.must_include("failed=1")
  end

  # Issue #2354 (azavea.terraform, live-verified vs ansible-core 2.21.6): a
  # check-mode-skipped `uri` registers a result with no `content` key, and
  # the role's loop source read `checksums.content`, then split/selected/
  # listed it and took `first`. The lenient chain built an empty list out of
  # the undefined sentinel, so `first` raised its own "No first item,
  # sequence was empty." and that hard failure preempted the strict probe -
  # the task still failed, but with a message real ansible never prints (its
  # marker stops the chain at the miss).
  it "reports a consumed attribute miss rather than the filter failure it caused" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          terraform_checksums:
            skipped: true
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            with_items: "{{ terraform_checksums.content.split('\\n') | select('search', 'linux_amd64') | list | first }}"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-SHOULD-NOT-RUN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("object of type 'dict' has no attribute 'content'")
    output.wont_include("No first item")
    output.wont_include("SENTINEL-SHOULD-NOT-RUN")
    output.must_include("failed=1")
  end

  # Issue #2432 (amtega.gitlab_mr_fact, live-verified vs ansible-core
  # 2.21.6). The failing shape: a task `vars:` value that a tolerant filter
  # answers out of a missing attribute (`pages`, over `last`), consumed by
  # the loop source behind `| int` - the lenient evaluation fabricated an
  # empty string, so the loop resolved to zero items and the task SKIPPED.
  # Real renders a stored value strictly at the use site that reads it, so
  # the miss fails the task; and when SEVERAL definitions fail with that
  # same message its `caused by` Origin names the INNERMOST one (templating
  # `pages` raises inside `last`'s own value).
  it "fails on the miss a nested tolerant value consumed, naming the innermost definition" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: registers a skipped result
            ansible.builtin.command: echo hi
            register: r
            when: false
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{ range(pages | int) | list }}"
            ignore_errors: true
            vars:
              last: "{{ r.link.split('<') | list | last }}"
              pages: '{{ last | regex_replace(".*", "\\1") }}'
      YAML

    status.exit_code.must_equal(0)
    output.must_include("object of type 'dict' has no attribute 'link'")
    output.must_include(%(last: "{{ r.link.split('<') | list | last }}"))
    output.wont_include(%(pages: '{{ last | regex_replace))
  end
end

# Strict-undefined semantics for the loop-source LIST's own literal
# entries (not just a whole-source `loop: "{{ var }}"`), and the
# dict-subscript-miss message shape. All captured live against
# ansible-core 2.19.4 (2026-09-06, igor_nikiforov.etcd /
# lablabs.rke2 investigation):
# - `loop: ["{{ d['missing'] }}"]` on a dict missing that key fails the
#   task with "object of type 'dict' has no attribute 'missing'" (Ansible templates the loop list with module-arg strictness before any
#   iteration runs; krikri used to render the literal string "undefined"
#   and mkdir directories named "undefined" - rc=0 warm where
#   Ansible can never get past the task).
# - `when: false` + an undefined loop item is a plain SKIP (Ansible
#   evaluates the task-level when: before ever templating the loop list).
# - `when: item is defined` + an undefined loop item is also a skip
#   (item unbound → lenient False).
# - `{{ d['missing'] | default('x') }}` still renders (default() stays
#   tolerant of a dict-subscript miss, exactly as of a bare undefined).
describe "strict-undefined loop ITEM entries and dict-subscript-miss messages" do
  it "fails the task with the attribute-error message for a dict-miss loop item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d: {a: 1}
        tasks:
          - name: looped
            ansible.builtin.file:
              path: "{{ item }}"
              state: directory
            loop:
              - "/tmp/ok-dir"
              - "{{ d['missing'] }}"
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-SHOULD-NOT-RUN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("object of type 'dict' has no attribute 'missing'")
    output.wont_include("SENTINEL-SHOULD-NOT-RUN")
    output.must_include("failed=1")
  end

  # Issue #319 (lean_delivery.solr_cloud): an EMPTY subscript key words the
  # miss with the lazy dict's class path instead, and the loop source's
  # defining var carries the cause stanza's Origin (live-verified 2.19.11).
  it "words an empty-key groups subscript with the lazy-dict class and points at the defining var" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          zk_group: ''
          zk_list: '{{ groups[zk_group] | list }}'
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: '{{ zk_list }}'
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict object' has no attribute ''")
    output.wont_include("object of type 'dict' has no attribute ''")
  end

  it "chains the defining var's Origin under an arg-finalization failure" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          zk_group: ''
          zk_list: '{{ groups[zk_group] | list }}'
        tasks:
          - name: direct
            ansible.builtin.debug:
              msg: '{{ zk_list }}'
      YAML

    status.exit_code.must_equal(2)
    output.must_include("Error while resolving value for 'msg'.")
    output.must_include("zk_list: '{{ groups[zk_group] | list }}'")
  end

  # Issue #582: an EMPTY play-var list indexed at [0] inside another
  # var's value words the miss with ansible's lazy LIST class (the
  # index-0 lazy-wrapper shape, live-verified 2.19.11) and chains the
  # defining var's Origin like the "'x' is undefined" fourth stanza.
  it "chains the defining var's Origin for an empty-list [0] miss inside another var" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          letsencrypt_domains: []
          letsencrypt_domain_key_path: '{{ letsencrypt_domains[0] }}.key'
        tasks:
          - name: direct
            ansible.builtin.debug:
              msg: 'echo {{ letsencrypt_domain_key_path }}'
      YAML

    status.exit_code.must_equal(2)
    output.must_include("ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList object has no element 0")
    output.must_include("Error while resolving value for 'msg'.")
    output.must_include("letsencrypt_domain_key_path: '{{ letsencrypt_domains[0] }}.key'")
  end

  # Issue #582 (role shape): a free-form command's text rides under "cmd",
  # so the reachability filter must seed from it - otherwise the sibling
  # path vars that index the same empty list make the Origin ambiguous.
  it "chains the Origin for a free-form command when sibling vars index the same empty list" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          letsencrypt_domains: []
          letsencrypt_domain_csr_path: '{{ letsencrypt_domains[0] }}.csr'
          letsencrypt_domain_key_path: '{{ letsencrypt_domains[0] }}.key'
        tasks:
          - name: direct
            command: echo {{ letsencrypt_domain_key_path }}
      YAML

    status.exit_code.must_equal(2)
    output.must_include("Error while resolving value for '_raw_params'.")
    output.must_include("ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList object has no element 0")
    output.must_include("letsencrypt_domain_key_path: '{{ letsencrypt_domains[0] }}.key'")
  end

  it "keeps the dict wording for a non-empty missing groups key" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: direct
            ansible.builtin.debug:
              msg: "{{ groups['nope'] }}"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("object of type 'dict' has no attribute 'nope'")
    output.wont_include("_AnsibleLazyTemplateDict")
  end

  it "uses the same attribute-error message for a dynamic bracket key" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d: {a: 1}
          key_name: missing
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: ["{{ d[key_name] }}"]
      YAML

    status.exit_code.must_equal(2)
    output.must_include("object of type 'dict' has no attribute 'missing'")
  end

  it "skips (never fails) when when: is false and a loop item is undefined" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            when: false
            loop: ["{{ totally_undefined_var }}"]
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.must_include("skipped=1")
    output.wont_include("'totally_undefined_var' is undefined")
  end

  it "skips `when: item is defined` with an undefined loop item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d: {a: 1}
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "got {{ item }}"
            when: item is defined
            loop: ["{{ d['missing'] }}"]
      YAML

    status.success?.must_equal(true)
    output.must_include("skipping:")
    output.wont_include("object of type 'dict'")
  end

  it "fails (does not skip) a raising item-referencing when: over an undefined loop item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped
            ansible.builtin.fail:
              msg: item is empty or None.
            loop:
              - "{{ missing_loop_item }}"
              - "{{ missing_other_item }}"
            when:
              - item is none or item | length == 0
      YAML

    status.exit_code.must_equal(2)
    output.must_include("'missing_loop_item' is undefined")
    output.must_include("A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "keeps default() tolerant of a dict-miss loop item" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d: {a: 1}
        tasks:
          - name: looped
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: ["{{ d['missing'] | default('fallback') }}"]
      YAML

    status.success?.must_equal(true)
    output.must_include("fallback")
  end

  it "carries the attribute-error message into a bare when: conditional" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          d: {a: 1}
        tasks:
          - name: gated
            ansible.builtin.debug:
              msg: "yes"
            when: d['missing']
      YAML

    status.exit_code.must_equal(2)
    output.must_include("Error while evaluating conditional: object of type 'dict' has no attribute 'missing'")
    output.must_include("failed=1")
  end
end

# Issue #242 (opencore.keystores): a with_nested/with_together SIDE is
# itself a filter chain over a genuinely undefined variable (`{{ groups.servers
# | union(client_certificates) }}` with no such group). Ansible fails that
# side's chain at loop resolution - the strict rule this file pins for loop: -
# and because the task's own when: is False, that verdict surfaces as ONE bare
# `skipping: [host]` line, never per-item skips of the other side's product.
# The lenient nested/together fallback used to read the undefined side as
# empty and iterate the other side instead.
describe "with_nested/with_together sides are strict filter chains (issue #242)" do
  it "prints one bare skipping line for a when: false nested loop whose side fails on an undefined filter chain" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: cert steps
            ansible.builtin.debug:
              msg: "step {{ item.1 }}"
            with_nested:
              - "{{ groups.servers | union(client_certificates) }}"
              - ['csr', 'crt']
            when: false
          - name: sentinel
            ansible.builtin.debug:
              msg: "SENTINEL-242"
      YAML

    status.success?.must_equal(true)
    lines = output.lines.map(&.chomp).select(&.starts_with?("skipping:"))
    lines.size.must_equal(1)
    lines[0].must_equal("skipping: [localhost]")
    output.wont_include("(item=")
    output.must_include("skipped=1")
    output.must_include("failed=0")
    output.must_include("SENTINEL-242")
  end

  it "skips a when: false together loop per item when a defined filter chain feeds it" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          servers: [user1, user2]
          client_certificates: [csr, crt]
        tasks:
          - name: cert steps
            ansible.builtin.debug:
              msg: "step {{ item.1 }}"
            with_together:
              - "{{ servers | union(client_certificates) }}"
              - ['csr', 'crt']
            when: false
      YAML

    status.success?.must_equal(true)
    # with_together ZIPS columns elementwise (padded with None), so the
    # union's 4-element column vs ['csr','crt'] yields 4 pairs; per-item
    # skipping is what proves the defined side still iterates instead of
    # a loop-resolution failure or a collapse to one bare skip.
    lines = output.lines.map(&.chomp).select(&.starts_with?("skipping:"))
    lines.count(&.includes?("(item=")).must_equal(4)
    lines.count(&.==("skipping: [localhost]")).must_equal(1)
  end

  it "still iterates a defined union side per pair" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          servers: [user1, user2]
          client_certificates: [csr, crt]
        tasks:
          - name: cert steps
            ansible.builtin.debug:
              msg: "{{ item.0 }}-{{ item.1 }}"
            with_nested:
              - "{{ servers | union(client_certificates) }}"
              - ['csr', 'crt']
            register: result
          - name: assert
            ansible.builtin.assert:
              that:
                - result.results | length == 8
      YAML

    status.success?.must_equal(true)
    output.must_include("All assertions passed")
  end

  it "fails a when:-less nested loop whose side pipes an undefined variable through a strict filter" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: cert steps
            ansible.builtin.debug:
              msg: "step {{ item.1 }}"
            with_nested:
              - "{{ groups.servers | union(client_certificates) }}"
              - ['csr', 'crt']
      YAML

    status.exit_code.must_equal(2)
    output.must_include("undefined")
    output.must_include("failed=1")
  end

  it "fails a when:-less together loop whose side pipes an undefined variable through a strict filter" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - name: cert steps
            ansible.builtin.debug:
              msg: "step {{ item.1 }}"
            with_together:
              - "{{ groups.servers | union(client_certificates) }}"
              - ['csr', 'crt']
      YAML

    status.exit_code.must_equal(2)
    output.must_include("undefined")
    output.must_include("failed=1")
  end
end
