require "../minitest_helper"

# A genuinely undefined loop source must fail the task at loop-resolution
# time, before the task body runs. Ansible's wording is a bare
# "'x' is undefined" (no "Error while evaluating conditional: " prefix,
# unlike when: failures), wrapped in the generic "Task failed: " at the
# outer layer. Verified against ansible-core 2.19.12.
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
  File.delete?(playbook) if playbook
end

private def undefined_with_source(keyword : String) : String
  <<-YAML
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: looped
          ansible.builtin.debug:
            msg: "static text"
          #{keyword}: "{{ undefined_var }}"
    YAML
end

describe "undefined loop: source is strict" do
  # An undefined loop source fails even when the body never references
  # `item`, naming the loop-source variable rather than `item`.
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

  # Issue #210: a loop source whose stored value is a template with an
  # undefined name (`[undef] + extra`) fails on that name; it must not
  # evaluate to a single None item.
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

  # Issue #210: a guarded conditional reads only the taken arm, so
  # `user_group.base if user_group is defined else user_name` (both
  # undefined) names 'user_name', not 'user_group'.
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

  # The body references `item`: the failure still names the loop source.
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

  # Every loop form is strict, including with_fileglob and
  # with_first_found (a separate code path that must fail, not skip).
  it "is strict for with_items: too" do
    status, output = run_playbook(undefined_with_source("with_items"))

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_dict: too" do
    status, output = run_playbook(undefined_with_source("with_dict"))

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_community.general.flattened: too" do
    status, output = run_playbook(undefined_with_source("with_community.general.flattened"))

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_fileglob: too" do
    status, output = run_playbook(undefined_with_source("with_fileglob"))

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  it "is strict for with_first_found: too" do
    status, output = run_playbook(undefined_with_source("with_first_found"))

    status.exit_code.must_equal(2)
    output.must_include("'undefined_var' is undefined")
    output.wont_include("skipping:")
    output.must_include("failed=1")
  end

  # The two with_dict: YAML shapes diverge in Ansible: a bare scalar
  # resolving to an empty list becomes the lookup's TERMS list (zero
  # terms -> zero loop items -> "skipping"), while an explicit
  # list-wrapped value is ONE lookup term and dict requires every term
  # to be a Mapping, so the same empty list hard-fails.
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

  # The lenient escape hatch: default() stays tolerant of the undefined
  # source, the same strictness boundary when: uses.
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

  # when: is evaluated before the loop source, so a false when: skips
  # cleanly without touching the undefined loop variable.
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

  # Ansible consults the task's when: before treating an undefined loop
  # source as fatal. A condition referencing the unbound loop variable
  # (`item.backup is defined`) is false, so the task skips; a sibling
  # task with no when: over the same undefined source still fails.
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

  # A normally-resolving loop still evaluates an item-referencing when:
  # per item, not once against an unbound item.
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

  # Ansible consults the task's own when: before templating the loop
  # source, and what the when: references decides the verdict on an
  # undefined loop source:
  #
  #   A) a clean literal false short-circuits the task to skipped and the
  #      loop is never rendered;
  #   B) a when: referencing a separate undefined variable fails with the
  #      loop's own error, not a skip;
  #   C) a when: referencing the unbound loop variable itself (`item`,
  #      `item.backup is defined`) reads as false and skips, but only for
  #      undefined-tolerant conditionals; issue #337 shows a bare access
  #      (`not item.enabled`) over an undefined templated `with_items`
  #      source fails with the loop source's error instead.
  #
  # The distinguishing factor is whether the when:'s undefined reference
  # is the loop variable or an independently-undefined one.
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

  # Issue #774: a with_<lookup>: keyword's lookup plugin that runs and
  # fails (missing file for ini) fails the task even behind a false when:
  # - the loop source's lookup is evaluated before any conditional, in
  # the bodyless Origin: <unknown> + invoke_lookup() [ERROR] block, not
  # the generic Task-failed chain. Only a lookup failure crosses the
  # when-gate; an undefined term variable still skips (shape A above).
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

  # Same ordering when the lookup fails inside the loop source's own
  # template: the fatal's Origin is the loop keyword's value token, with
  # no invoke_lookup() frame (issue #774).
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
    # Issues #1867/#1869: Ansible displays the failing conditional's own
    # [ERROR] block (deferred to stderr) before re-raising the saved loop
    # error, so the undefined name appears inside that block, never as
    # the failure itself.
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

  # Issue #337: the unbound-`item` leniency only covers conditionals
  # that tolerate an undefined reference (`is defined` / `is undefined`
  # / `default(...)`). A bare access over an undefined templated loop
  # source (`with_items: ["{{ sites }}"]`) fails with the loop source's
  # own 'sites' is undefined; the unbound `item` must neither mask it as
  # a skip nor be blamed. Ansible 2.21.6 also displays that when:
  # failure as its own block ahead of the loop error (issue #1869).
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

  # Issue #808: a looped task whose when: is a broken non-boolean
  # conditional (`when: "x | length"` over an empty string -> int) and
  # whose loop source is also undefined fails with the loop source's
  # error. Ansible swallows any pre-loop conditional-evaluation error
  # (only a cleanly-false verdict short-circuits) and proceeds to the
  # loop source, so the loop's own error wins.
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
    # Issue #1869: Ansible 2.21.6 also displays the broken conditional
    # itself (clause label, detail, and the ALLOW_BROKEN_CONDITIONALS
    # hint) before re-raising the loop error.
    output.must_include("[ERROR]: A 'when' expression failed: Conditional result (False) was derived from value of type 'int'")
    output.must_include("Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.")
    output.must_include(%({"msg": "Task failed: 'no_such_list' is undefined"}))
    output.wont_include("SENTINEL-808")
    output.must_include("failed=1")
  end

  # The undefined loop source is a `groups[<var>]` subscript whose key
  # defaults to an empty string: the templated subscript itself raises
  # (lazy groups reports an attribute error on ''), and the loop error
  # still wins over the broken `when: "tinc_boot_entry_group | length"`.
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

  # Issue #1869: the loop source is a dict-subscript miss ('json' on a
  # registered result that never got one) while the when: list dereferences
  # the still-unbound `item`. Ansible displays the conditional's own failure
  # (clause label + detail, Origin at the failing clause's value token) and
  # only then re-raises the loop error, so the transcript carries both blocks.
  it "shows the deferred loop error's when: failure as its own block (issue #1869)" do
    playbook = <<-YAML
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

    status, output = run_playbook(playbook)

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    # The Origin belongs to the failing clause (`arch.archive in item.name`),
    # never the task's name key or the with_items keyword.
    clause_line = playbook.lines.index(&.includes?("arch.archive in item.name")).not_nil! + 1
    output.must_include(":#{clause_line}:11\n")
    output.must_include("^ column 11")
    output.must_include(%({"msg": "Task failed: object of type 'dict' has no attribute 'json'"}))
    # The when: block comes first - Ansible displays it before the loop
    # error.
    when_block = output.index("A 'when' expression failed: Error while evaluating conditional: 'item' is undefined")
    loop_error = output.index("object of type 'dict' has no attribute 'json'")
    assert_equal(true, when_block.is_a?(Int32) && loop_error.is_a?(Int32) && when_block < loop_error, output)
    output.wont_include("skipping:")
    output.wont_include("SENTINEL-1869")
    output.must_include("failed=1")
  end

  # A defined empty list still skips; it is not an error.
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

  # ignore_errors: still suppresses an undefined loop source.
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

  # include_tasks: must fail before the included content is entered.
  it "fails include_tasks: without entering the included file" do
    inner = PluginSpecHelper.tmp_path("loop-strict-inner.yml")

    begin
      File.write(inner, <<-YAML)
        - name: inner
          ansible.builtin.debug:
            msg: "INNER-SHOULD-NOT-RUN"
        YAML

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
      File.delete?(inner)
    end
  end

  # include_vars: must fail on the undefined loop source rather than
  # leak the engine's "undefined" sentinel as a filename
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

  # A handler's undefined loop: source fails the run: the process exits
  # non-zero, not just recapping failed=1.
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

  # Issue #2354: a check-mode-skipped `uri` registers a result with no
  # `content` key. The loop source reads `checksums.content`, then
  # split/select/list/first; Ansible's marker stops the chain at the miss
  # ("object of type 'dict' has no attribute 'content'"), not at `first`'s
  # "No first item, sequence was empty."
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

  # Issue #2432: a task `vars:` value that a tolerant filter answers out of
  # a missing attribute (`pages`, over `last`), consumed by the loop source
  # behind `| int`. Ansible renders a stored value strictly at the use site
  # that reads it, so the miss fails the task instead of resolving to zero
  # items; when several definitions fail with that message its `caused by`
  # Origin names the innermost one (`pages` raises inside `last`'s value).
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
# entries (not just a whole-source `loop: "{{ var }}"`) and the
# dict-subscript-miss message shape:
# - `loop: ["{{ d['missing'] }}"]` on a dict missing that key fails the
#   task with "object of type 'dict' has no attribute 'missing'" (the
#   loop list is templated with module-arg strictness before any
#   iteration runs; it must not render the string "undefined").
# - `when: false` + an undefined loop item is a plain skip (the task-level
#   when: is evaluated before the loop list is templated).
# - `when: item is defined` + an undefined loop item is also a skip
#   (item unbound -> lenient false).
# - `{{ d['missing'] | default('x') }}` still renders (default() stays
#   tolerant of a dict-subscript miss, as of a bare undefined).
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
              - "#{PluginSpecHelper.tmp_path("ok-dir")}"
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

  # Issue #319: an empty subscript key words the miss with the lazy dict's
  # class path, and the loop source's defining var carries the cause
  # stanza's Origin.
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

  # Issue #582: an empty play-var list indexed at [0] inside another
  # var's value words the miss with Ansible's lazy LIST class and chains
  # the defining var's Origin like the "'x' is undefined" fourth stanza.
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

  # Issue #582 (role shape): a free-form command's text is stored under
  # "cmd" while the failure message names "_raw_params"; the reachability
  # filter must seed from the command text or sibling vars indexing the
  # same empty list make the Origin ambiguous.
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

# Issue #242: a with_nested/with_together side is itself a filter chain
# over a genuinely undefined variable (`{{ groups.servers |
# union(client_certificates) }}` with no such group). Ansible fails that
# side's chain at loop resolution, the same strict rule as loop:; with a
# false when: the verdict surfaces as ONE bare `skipping: [host]` line,
# never per-item skips of the other side's product.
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
