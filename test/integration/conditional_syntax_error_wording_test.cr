require "../minitest_helper"

# A compile-time-rejected filter or test name in a conditional is
# ansible-core 2.19's "Syntax error in expression: No filter/test named
# 'X'." failure class - Jinja's compiler rejects the name when it
# COMPILES the whole template, so it is a different wording (and no
# ALLOW_BROKEN_CONDITIONALS hint) from both the undefined-reference
# ("Error while evaluating conditional: ...") and the non-bool-result
# ("Conditional result ... Conditionals must have a boolean result.")
# classes. Live-compared byte for byte with ansible-playbook 2.19.11.
#
# Found via adarnimrod.apache (round 1200248): ca-store's Assertions
# preflight uses `version_compare` (removed from modern ansible-core),
# and krikri's assert: path raised the UnknownFilterError UNCAUGHT -
# the whole process crashed with a stack trace where Ansible fails the
# single task.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("syntax-error-conditional", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "unknown filter/test in conditionals: Syntax error in expression" do
  it "fails a when: with an unknown filter, real wording, chain block, no hint" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          release: focal
        tasks:
          - debug: msg="x"
            when: "ansible_os_family == 'Debian' and release | version_compare('5.7', '>=')"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression: No filter named 'version_compare'.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression: No filter named 'version_compare'.\"}")
    output.wont_include("Error while evaluating conditional")
    output.wont_include("ALLOW_BROKEN_CONDITIONALS")
    output.wont_include("Unhandled exception")
  end

  it "fails a when: with an unknown test the same way" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - debug: msg="x"
            when: "my_var is list"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression: No test named 'list'.\"}")
    output.wont_include("ALLOW_BROKEN_CONDITIONALS")
    output.wont_include("Unhandled exception")
  end

  # A when: LIST fails strict per CLAUSE, and real pins the chain's
  # "caused by" Origin on the failing item's LINE: the " and "-joined
  # string matches no item in the folded-list scan, so the whole chain
  # never printed (issue #330, constrict0r.desktop).
  it "pins a when: list's unknown-test chain at the failing item line" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Two checks
            debug: msg="x"
            when:
              - x is not variable_empty
              - x is variable_boolean_true
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression: No test named 'variable_empty'.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression: No test named 'variable_empty'.\"}")
    output.must_include("<<< caused by >>>")
    # The cause stanza's Origin sits at the list ITEM line (playbook
    # lines 7-8, column of the clause text after "- "), not the when:
    # key: excerpt "7 when: / 8 - x is..." + caret under the item text.
    output.must_include("7 " + " " * 6 + "when:\n8 " + " " * 8 + "- x is not variable_empty\n" + " " * 12 + "^ column 11")
  end

  # A `when:` written as a multi-line PLAIN scalar folds to one clause
  # string spanning several source lines (AAbouZaid.yourls issue #817:
  # `when: need_update.changed\nor need_update | failed`). Real 2.19.11
  # still prints the two-level [ERROR] chain there and pins the
  # caused-by Origin on the scalar's FIRST line at its own indent; when
  # the locator missed the folded value the whole chain used to be
  # silently skipped and only the fatal line printed.
  it "pins a multi-line scalar when:'s unknown-filter chain at the scalar's first line" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Prime register
            command: /bin/true
            register: need_update

          - name: Download Yourls.
            debug: msg="x"
            when:
              need_update.changed
              or need_update | failed
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression: No filter named 'failed'.")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression: No filter named 'failed'.\"}")
    output.must_include("<<< caused by >>>")
    # The cause stanza's Origin sits on the folded scalar's first line
    # (playbook line 12, indent 8 -> column 9), caret under the clause text.
    output.must_include("10 " + " " * 6 + "debug: msg=\"x\"\n11 " + " " * 6 + "when:\n12 " + " " * 8 + "need_update.changed\n" + " " * 11 + "^ column 9")
    output.wont_include("Unhandled exception")
  end

  it "fails an assert: with an unknown filter instead of crashing" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Assertions
            assert:
              that:
                - "release | version_compare('5.7', '>=')"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Syntax error in expression: No filter named 'version_compare'.\"}")
    # the two-level chain: task origin, then the failing that: item
    output.must_include("Task failed.")
    output.must_include("Syntax error in expression: No filter named 'version_compare'.\nOrigin: ")
    output.wont_include("Unhandled exception")
  end

  it "keeps the ALLOW_BROKEN_CONDITIONALS hint for the non-bool class" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          my_list: [1]
        tasks:
          - debug: msg="x"
            when: "my_list"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'list'")
    output.must_include("ALLOW_BROKEN_CONDITIONALS")
  end

  # The `{{ }}`-wrapped when: form compiles its filter/test names during
  # the RENDER, so the wording is the rendered-template one ("Syntax error
  # in template: ...", issue #335) - but real 2.19.11 still displays it as
  # the same conditional-failure class as the unbraced form's wording: the
  # two-level [ERROR] chain with the caused-by Origin at the when: token,
  # no hint, and NO "Module failed:"/"Action failed:" middle segment
  # (live-verified vs 2.19.11, issue #827, mats116.php5-fpm's
  # `when: "{{ php_version | version_compare('5.6', '==') }}"`).
  it "fails a braced when: with an unknown filter through the conditional chain, no module wrap" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          php_version: "5.5"
        tasks:
          - name: modify repository php5.6
            debug: msg="x"
            when: "{{ php_version | version_compare('5.6', '==') }}"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in template: No filter named 'version_compare'.")
    output.must_include("Task failed.")
    output.must_include("<<< caused by >>>")
    # The cause stanza's Origin sits at the when: VALUE token (the opening
    # quote, column 13), like the unbraced form's.
    output.must_include("when: \"{{ php_version | version_compare('5.6', '==') }}\"\n" + " " * 14 + "^ column 13")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in template: No filter named 'version_compare'.\"}")
    output.wont_include("Module failed")
    output.wont_include("Action failed")
    output.wont_include("ALLOW_BROKEN_CONDITIONALS")
    output.wont_include("Unhandled exception")
  end

  it "fails a braced when: with an unknown test through the conditional chain too" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          php_version: "5.5"
        tasks:
          - debug: msg="x"
            when: "{{ php_version is bogustest }}"
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in template: No test named 'bogustest'.")
    output.must_include("<<< caused by >>>")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in template: No test named 'bogustest'.\"}")
    output.wont_include("Module failed")
    output.wont_include("Action failed")
    output.wont_include("Unhandled exception")
  end

  # Ansible compiles conditionals as raw expressions - it never renders
  # `{{ }}` out of them - so a delimiter-bearing conditional outside any
  # string literal is its "Template delimiters are not supported in
  # expressions" syntax error (found via chriswayg.mailcow /
  # rockandska.rabbitmq's own assert preflights, rounds 1500413/1500208,
  # where this engine rendered the delimiters away and PASSED the task).
  it "fails a when: with embedded template delimiters, real wording" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - debug: msg="x"
            when: 1 >= {{ 1 }}
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'")
    output.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'\"}")
    output.wont_include("Unhandled exception")
  end

  it "fails an assert: whose that: item carries template delimiters, real chain and changed=false" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Preflight
            assert:
              that:
                - 1 >= {{ 1 }}
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'")
    # two-level chain: task origin, then the failing that: item
    output.must_include("<<< caused by >>>")
    output.must_include("- 1 >= {{ 1 }}")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'\"}")
    output.wont_include("Unhandled exception")
  end

  # A `that:` item that begins AND ends with template delimiters but is
  # not ONE whole template (`"{{ item }} is defined and {{ item }}"`) is
  # rendered whole by real before it is evaluated, so its rendered string
  # is untrusted and the templar's trust check fails it - not the
  # delimiter parse error the other delimiter-bearing shapes get. The
  # cause stanza carries the error class's help paragraph; the fatal msg
  # does not (live-verified vs 2.21.6 on issue #1826's
  # lazyrichard.linux_join_ad_domain preflight).
  it "fails a multi-span template that: item as untrusted, with its help paragraph" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: validate domain info
            assert:
              that:
                - "{{ item }} is defined and {{ item }}"
              fail_msg: "'{{ item }}' should be set and not be empty"
            loop: [domain_name]
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Encountered untrusted template or expression.")
    # two-level chain: task origin, then the failing that: item, then the
    # trust error's help paragraph as the block's trailing paragraph
    output.must_include("<<< caused by >>>")
    output.must_include("Encountered untrusted template or expression.\nOrigin: ")
    output.must_include("Templates and expressions must be defined by trusted sources such as playbooks or roles, not untrusted sources such as module results.\n\n")
    output.must_include("failed: [localhost] (item=domain_name) => {\"ansible_loop_var\": \"item\", \"changed\": false, \"item\": \"domain_name\", \"msg\": \"Task failed: Encountered untrusted template or expression.\"}")
    output.wont_include("Template delimiters are not supported")
    output.wont_include("Unhandled exception")
  end

  it "still accepts a whole-template conditional (deprecation only) and a quoted delimiter" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          some_flag: true
          expected: x
        tasks:
          - debug: msg="whole"
            when: "{{ some_flag }}"
          - debug: msg="quoted"
            when: "expected == '{{ expected }}'"
      YAML
    status.exit_code.must_equal(0)
    output.must_include("[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters")
    output.wont_include("Template delimiters are not supported")
  end

  # assert: evaluates `that:` items in order and stops at the first false
  # one, and real warns (the templating-delimiters deprecation, each with
  # its own Origin at the item's opening quote) for every item it
  # EVALUATED: all of them on a passing assert, only the evaluated prefix
  # on a failing one (issue #581). The folded item's Origin stays on its
  # first line.
  it "warns for each evaluated whole-template that: item, up to the failing one" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          supported: ['ubuntu']
        tasks:
          - name: All three items pass
            ansible.builtin.assert:
              that:
                - "{{ 'ubuntu' in supported }}"
                - "{{ '22.04' in ['22.04', '24.04'] }}"
                - "{{ 'x86_64' in ['x86_64'] }}"
              success_msg: passed

          - name: Second item fails, third never evaluated
            ansible.builtin.assert:
              that:
                - "{{ 'ubuntu' in supported }}"
                - "{{ 'centos' in supported }}"
                - "{{ 'x86_64' in ['x86_64'] }}"
              fail_msg: failed
            ignore_errors: true

          - name: Folded multi-line conditional with ternary
            ansible.builtin.assert:
              that:
                - "{{ (supported | first == 'ubuntu')
                  if 'ubuntu' in supported else supported | first == 'x' }}"
              success_msg: passed
      YAML
    status.exit_code.must_equal(0)
    warning = "[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters such as {{ }} or {% %}. This feature will be removed from ansible-core version 2.23."
    output.scan(warning).size.must_equal(6, output)
    origins = output.scan(/\[DEPRECATION WARNING\][^\n]*\nOrigin: [^\n]*\.yml:(\d+):(\d+)/)
    origins.size.must_equal(6, output)
    origins.map { |match| {match[1].to_i, match[2].to_i} }.must_equal(
      [{10, 13}, {11, 13}, {12, 13}, {18, 13}, {19, 13}, {27, 13}], output)
  end

  # Real 2.19's delimiters deprecation ends with a blank line after the
  # Origin block's caret line (byte-compared vs 2.19.11) - antmelekhin.
  # mysqld_exporter's 1-byte PLAY RECAP diff (issue #786) was exactly this
  # missing blank, since the warning block is the run's final output.
  it "ends the delimiters deprecation with a blank line after the Origin caret" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          mysqld_exporter_mysqld_user: ''
        tasks:
          - name: Check that mysqld_exporter_mysqld_user variable value are not empty
            ansible.builtin.assert:
              that: '{{ mysqld_exporter_mysqld_user | length > 0 }}'
              fail_msg: 'mysqld_exporter_mysqld_user needs to be set for the role to work'
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters")
    output.must_match(/that: '\{\{ mysqld_exporter_mysqld_user \| length > 0 \}\}'\n\s+\^ column 15\n\n/)
  end

  # Real 2.19's constant detection runs on the conditional's rendered
  # template, so a QUOTED string literal whose own value embeds `{{ }}`
  # warns wherever the conditional is evaluated - a plain [WARNING] with
  # the same Origin the delimiters deprecation uses plus an
  # inline-expression hint - a shape the whole-span delimiters form never
  # covers, because there the delimiters sit at the conditional's edges,
  # not inside a string literal (issue #722, byte-compared vs 2.19.11).
  it "warns for quoted template constants in when: and that: items, not for plain conditionals" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          fp: abc
          out:
            stdout: " abc "
        tasks:
          - name: Quoted template in that
            ansible.builtin.assert:
              that:
                - out.stdout.strip() == "{{ fp }}"
          - name: Quoted template in when
            ansible.builtin.debug:
              msg: hi
            when: out.stdout.strip() == "{{ fp }}"
          - name: Plain conditional
            ansible.builtin.debug:
              msg: hi
            when: out.stdout.strip() == "abc"
      YAML
    status.exit_code.must_equal(0)
    warning = "[WARNING]: Jinja constant strings should not contain embedded templates. This feature will be disabled by default in ansible-core 2.23."
    output.scan(warning).size.must_equal(2, output)
    origins = output.scan(/\[WARNING\][^\n]*\nOrigin: [^\n]*\.yml:(\d+):(\d+)/)
    origins.map { |match| {match[1].to_i, match[2].to_i} }.must_equal([{12, 13}, {16, 13}], output)
    output.must_include("Use inline expressions, for example: `when: \"{{ a_var }}\" == 42` becomes `when: a_var == 42`")
  end

  # Ansible appends the delimiter sentence to EVERY expression syntax
  # error whose raw expression CONTAINS a template start string - its gate
  # does not skip string literals the way the delimiter pre-reject above
  # does - so a `when:` that fails to compile for an unrelated reason
  # still carries it. And its constant-template warning only fires from
  # the RENDER, which a compile failure never reaches, so no warning
  # accompanies it (issue #1907:
  # idealista.prometheus_mysqld_exporter-role's own download-package
  # clause, verbatim).
  it "adds the delimiter sentence to a compile error whose raw clause quotes a template, without its constant warning" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          mysqld_exporter_force_reinstall: false
          mysqld_exporter_version: "0.10.0"
          mysqld_exporter_check:
            failed: true
            stdout: ""
        tasks:
          - name: MYSQLD_EXPORTER | Download package
            get_url:
              url: "https://example.invalid/mysqld_exporter.tar.gz"
              dest: /tmp
            when: 'mysqld_exporter_force_reinstall or mysqld_exporter_check|failed or "mysqld_exporter, version {{ mysqld_exporter_version }}" not in mysqld_exporter_check.stdout'
      YAML
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: A 'when' expression failed: Syntax error in expression. Template delimiters are not supported in expressions: No filter named 'failed'.")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: A 'when' expression failed: Syntax error in expression. Template delimiters are not supported in expressions: No filter named 'failed'.\"}")
    output.wont_include("Syntax error in expression: No filter")
    output.wont_include("Jinja constant strings")
    output.wont_include("Unhandled exception")
  end

  # Real TEMPLATES a whole-template conditional first, so the fact read
  # inside it deprecates during that render and only the non-string result
  # trips the delimiters deprecation afterwards - both Origin'd at the
  # clause's value token. krikri decided the delimiters block before it
  # rendered, so the two came out the other way round (issue #1800:
  # rgroten.docker's `when: "{{ ansible_distribution == 'RedHat' }}"`).
  it "emits a whole-template when:'s fact deprecation before the delimiters one" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: A RedHat only task
            ansible.builtin.debug:
              msg: redhat
            when: "{{ ansible_distribution == 'RedHat' }}"
      YAML
    status.exit_code.must_equal(0)
    facts_at = output.index("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS") || -1
    delimiters_at = output.index("[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters") || -1
    (facts_at >= 0 && facts_at < delimiters_at).must_equal(true, output)
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(1, output)
    output.scan("[DEPRECATION WARNING]: Conditionals should not be surrounded").size.must_equal(1, output)
  end

  # The same order for an assert `that:` item - its fact read renders in
  # the action plugin's conditional evaluation, ahead of the delimiters
  # block (live-verified vs 2.21.6).
  it "emits a whole-template that: item's fact deprecation before the delimiters one" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        tasks:
          - name: RedHat only assertion
            ansible.builtin.assert:
              that:
                - "{{ ansible_distribution == 'RedHat' }}"
            ignore_errors: true
      YAML
    status.exit_code.must_equal(0)
    facts_at = output.index("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS") || -1
    delimiters_at = output.index("[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters") || -1
    (facts_at >= 0 && facts_at < delimiters_at).must_equal(true, output)
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(1, output)
    output.scan("[DEPRECATION WARNING]: Conditionals should not be surrounded").size.must_equal(1, output)
  end

  # A block:'s when: is only PRE-evaluated by krikri, while real evaluates
  # it on the block's CHILDREN - after the first child's banner, whose own
  # templated name deprecates first. Emitting the delimiters block from the
  # pre-evaluation pushed it ahead of both reads (issue #2344:
  # ezamriy.epel's skipped `when: "{{ epel_installed.rc != 0 and
  # ansible_distribution_major_version == '5' }}"` block).
  it "emits a skipped block's delimiters deprecation after the first child's banner" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          probe_file: "probe-{{ ansible_distribution_major_version }}.rpm"
        tasks:
          - name: Probing installation status
            command: "true"
            register: probe
          - block:
              - name: "Downloading {{ probe_file }}"
                debug:
                  msg: downloading
            when: "{{ probe.rc == 0 and ansible_distribution_major_version == 'none' }}"
      YAML
    status.exit_code.must_equal(0)
    output.must_include("skipping: [localhost]")
    banner_at = output.index("TASK [Downloading") || -1
    vars_at = output.index("probe_file: \"probe-") || -1
    block_facts_at = output.index("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS", banner_at + 1) || -1
    delimiters_at = output.index("[DEPRECATION WARNING]: Conditionals should not be surrounded") || -1
    (banner_at >= 0).must_equal(true, output)
    (vars_at >= 0 && vars_at < banner_at).must_equal(true, output)
    (block_facts_at > banner_at).must_equal(true, output)
    (delimiters_at > block_facts_at).must_equal(true, output)
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(2, output)
    output.scan("[DEPRECATION WARNING]: Conditionals should not be surrounded").size.must_equal(1, output)
  end

  # The same order when the block actually RUNS: the children evaluate the
  # inherited clause themselves, and the block they raise is Origin'd at the
  # block's own when: token (live-verified vs 2.21.6).
  it "emits a running block's delimiters deprecation after the first child's banner" do
    status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: true
        vars:
          probe_file: "probe-{{ ansible_distribution_major_version }}.rpm"
        tasks:
          - name: Probing installation status
            command: "true"
            register: probe
          - block:
              - name: "Downloading {{ probe_file }}"
                debug:
                  msg: downloading
              - name: "Installing {{ probe_file }}"
                debug:
                  msg: installing
            when: "{{ probe.rc == 0 and ansible_distribution_major_version != 'none' }}"
      YAML
    status.exit_code.must_equal(0)
    banner_at = output.index("TASK [Downloading") || -1
    delimiters_at = output.index("[DEPRECATION WARNING]: Conditionals should not be surrounded") || -1
    (banner_at >= 0).must_equal(true, output)
    (delimiters_at > banner_at).must_equal(true, output)
    output.must_match(/Conditionals should not be surrounded[^\n]*\nOrigin: [^\n]*:17:13/)
    output.scan("[DEPRECATION WARNING]: INJECT_FACTS_AS_VARS").size.must_equal(2, output)
    output.scan("[DEPRECATION WARNING]: Conditionals should not be surrounded").size.must_equal(1, output)
  end
end
