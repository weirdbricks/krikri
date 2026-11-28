require "../minitest_helper"

# A changed_when:/failed_whose evaluation that RAISES must not overwrite
# the module result's own msg: task_executor.py's `except AnsibleError`
# tail sets failed=True and records the error text (with Ansible's own
# "Error while evaluating conditional: " prefix) in
# changed_when_result/failed_when_result, leaving msg alone. krikri used
# to replace msg with the evaluation error, so an argspec-violation
# result (stat's removed get_md5) with a broken changed_when: reported
# "object of type 'dict' has no attribute 'stat'" as its msg where real
# kept "Unsupported parameters for (...) module: ..." (found on round
# 5220000's bodsch.icingaweb2 confirm, where the role's stat tasks carry
# get_md5 and a register-referencing changed_when:).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("changed-when-error-shape", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "changed_when:/failed_when: evaluation errors keep the module's own msg" do
  it "records the evaluation error in changed_when_result on an already-failed result" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: stat with removed get_md5 and a broken changed_when
            ansible.builtin.stat:
              path: /etc/hostname
              get_md5: false
            register: stat_result
            changed_when: not stat_result.stat.exists
            ignore_errors: true
      YAML

    output.must_include(%("msg": "Unsupported parameters for (ansible.builtin.stat) module: get_md5.))
    output.must_include(%("changed_when_result": "Error while evaluating conditional: object of type 'dict' has no attribute 'stat'"))
  end

  it "keeps the module msg on an ok result with a raising changed_when/failed_when" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: ok result, raising changed_when
            ansible.builtin.debug:
              msg: hello
            changed_when: broken_var.missingattr
            ignore_errors: true
          - name: ok result, raising failed_when
            ansible.builtin.debug:
              msg: hello
            failed_when: broken_var2.missingattr
            ignore_errors: true
      YAML

    # Both fatal results keep the debug msg; the evaluation error only
    # surfaces in the *_when_result field and the ERROR banner.
    output.must_include(%("msg": "hello"))
    output.wont_include(%("msg": "'broken_var' is undefined"))
    output.wont_include(%("msg": "'broken_var2' is undefined"))
    # The ERROR banner is normalized from the module msg, not from the
    # evaluation error - matching real's "Task failed: Action failed:
    # hello" exactly. (The *_when_result field itself rides the
    # registered result but the console fatal block doesn't display it,
    # on either engine.)
  end

  it "normalizes a raising changed_when on an ok msgless result through Action failed" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: file absent with a changed_when on the missing diff key
            ansible.builtin.file:
              path: /tmp/krikri-issue-567-nonexistent-path
              state: absent
            register: result
            changed_when: result.diff.before.state != 'file'
            ignore_errors: true
      YAML

    # On a result the module did not fail, the raising changed_when
    # finalizes through AnsibleActionCapturedError: 2.21 labels the clause
    # in the msg and in the [ERROR] block's caused-by stanza, and the
    # block is the action-level one - never the module-class "Module
    # failed." block (live-verified vs 2.21.6).
    clause = "Task failed: Action failed: A 'changed_when' expression failed: Error while evaluating conditional: object of type 'dict' has no attribute 'diff'"
    output.must_include("[ERROR]: #{clause}")
    output.must_include(%("msg": "#{clause}"))
    output.wont_include("Task failed: Module failed.")
  end

  it "stores an unknown filter as a syntax error in changed_when_result/failed_when_result" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unknown filter in changed_when
            ansible.builtin.debug:
              msg: hello
            changed_when: "'foo' | search('bar')"
            register: cw
            ignore_errors: true
          - name: unknown filter in failed_when
            ansible.builtin.debug:
              msg: hello
            failed_when: "'foo' | search('bar')"
            register: fw
            ignore_errors: true
          - name: surface the stored texts
            ansible.builtin.debug:
              msg: "{{ [cw.changed_when_result, fw.failed_when_result] }}"
      YAML

    # search is a TEST, not a filter (issue #533): ansible's template
    # parse fails at compile time, so the stored text is the bare
    # syntax-error shape, not the "Error while evaluating conditional:"
    # trap wording. (The console fatal block doesn't display the
    # *_when_result fields, so the follow-up debug surfaces them.)
    # Six occurrences: the two [ERROR] blocks (brief + caused-by), the two
    # fatal JSON lines, and the two entries in the surfacing debug.
    output.scan(%(Syntax error in expression: No filter named 'search'.)).size.must_equal 6
  end

  it "stores a braced form's unknown filter with the rendered-template wording" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unknown filter in braced changed_when
            ansible.builtin.command: /bin/true
            changed_when: "{{ 1 | nosuchfilterx }}"
            register: cw
            ignore_errors: true
          - name: unknown filter in braced failed_when
            ansible.builtin.command: /bin/true
            failed_when: "{{ 1 | nosuchfilterx }}"
            register: fw
            ignore_errors: true
          - name: surface the stored texts
            ansible.builtin.debug:
              msg: "{{ [cw.changed_when_result, fw.failed_when_result] }}"
      YAML

    # The {{ }}-wrapped form compiles its filter names during the RENDER,
    # so real words the stored text with the rendered-template wording
    # (issue #871, Wtower.python-latest's version_compare failed_when,
    # live-verified vs 2.19) - not the unbraced form's "Syntax error in
    # expression:" wording the test above asserts. Ten occurrences: the two
    # [ERROR] blocks (brief + caused-by), the two fatal JSON lines (command
    # results carry the *_when_result field in the dumped shape) and the two
    # entries in the surfacing debug - each text appearing twice more since
    # both changed_when: and failed_when: tasks fail.
    output.scan(%(Syntax error in template: No filter named 'nosuchfilterx'.)).size.must_equal 10
  end

  it "stores a raising string method with real's bare expression-render wording" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          haystack: "Python 3.10.12"
          needle: "3.6.10"
        tasks:
          - name: substring lookup that raises under failed_when
            ansible.builtin.debug:
              msg: hello
            failed_when: not haystack.index(needle)
            register: probe
            ignore_errors: true
          - name: substring lookup that raises under changed_when
            ansible.builtin.debug:
              msg: hello
            changed_when: not haystack.index(needle)
            register: probe_changed
            ignore_errors: true
          - name: surface the stored texts and prove the run continued
            ansible.builtin.debug:
              msg: "ran={{ probe.failed_when_result }} / {{ probe_changed.changed_when_result }}"
      YAML

    # A Python str.index miss on a bare clause is real's
    # RenderExpressionError: the *_when_result field carries the plain
    # "Error rendering expression: " prefix and no conditional wrapper
    # (live-verified vs 2.21.6, issue #1423 - softasap.sa_python3's
    # `failed_when: not py3_version.stdout.index(python_version)`).
    # Uncaught, the raise escaped the clause handling and took the whole
    # run down instead of failing (and ignoring) just this task.
    output.must_include("[ERROR]: Task failed: Action failed: A 'failed_when' expression failed: Error rendering expression: substring not found")
    output.must_include("[ERROR]: Task failed: Action failed: A 'changed_when' expression failed: Error rendering expression: substring not found")
    output.wont_include("Unhandled exception")
    output.must_include(%("msg": "ran=Error rendering expression: substring not found / Error rendering expression: substring not found"))
  end

  it "keeps a raising failed_when in an included file a task failure, not a load failure" do
    included = PluginSpecHelper.tmp_path("included.yml")
    File.write(included, <<-YAML)
      - name: substring lookup that raises
        ansible.builtin.debug:
          msg: hello
        failed_when: not haystack.index(needle)
        register: probe
        ignore_errors: true
      YAML

    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          haystack: "Python 3.10.12"
          needle: "3.6.10"
        tasks:
          - ansible.builtin.include_tasks: #{included}
          - name: surface the stored text and prove the run continued
            ansible.builtin.debug:
              msg: "ran={{ probe.failed_when_result }}"
      YAML

    # The raise used to bubble into include_tasks:'s own rescue, reporting
    # the whole include as unloadable ("Failed to load included tasks:
    # substring not found") instead of failing just the task - the exact
    # shape issue #1423's role hit.
    output.must_include("[ERROR]: Task failed: Action failed: A 'failed_when' expression failed: Error rendering expression: substring not found")
    output.wont_include("Failed to load included tasks")
    output.wont_include("Unhandled exception")
    output.must_include(%("msg": "ran=Error rendering expression: substring not found"))
  end

  it "fails a failed_when whose embedded {{ }} span consumes a missing attribute" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: stat a file whose result no longer carries md5
            ansible.builtin.stat:
              path: /etc/hostname
            register: staged
          - name: validate a checksum against that removed field
            ansible.builtin.command: cat /etc/hostname
            register: checked
            changed_when: false
            failed_when: checked.stdout != "{{ staged.stat.md5 }}  hostname"
            ignore_errors: true
          - name: surface the stored text
            ansible.builtin.debug:
              msg: "ran={{ checked.failed_when_result }}"
      YAML

    # issue #1987 (freedomofpress.riemann): real renders the clause's
    # embedded span strictly, so the missing attribute fails the clause.
    # The lenient render turned it into an empty string, so the
    # comparison produced a spurious "evaluated to 'True'" verdict.
    detail = "Error while evaluating conditional: object of type 'dict' has no attribute 'md5'"
    clause = "Task failed: Action failed: A 'failed_when' expression failed: #{detail}"
    output.must_include("[ERROR]: #{clause}")
    output.must_include("<<< caused by >>>\n\nA 'failed_when' expression failed: #{detail}")
    output.must_include(%("failed_when_result": "#{detail}"))
    output.must_include(%("msg": "ran=#{detail}"))
    output.wont_include("A 'failed_when' expression evaluated to 'True'.")
  end

  it "stores a braced form's unknown TEST with the rendered-template wording" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: unknown test in braced failed_when
            ansible.builtin.debug:
              msg: hello
            failed_when: "{{ 1 is nosuchtest }}"
            register: fw
            ignore_errors: true
          - name: surface the stored text
            ansible.builtin.debug:
              msg: "ran={{ fw.failed_when_result }}"
      YAML

    # The render-phase compile check raises the unknown-test class, which
    # no clause rescue caught: it took the whole binary down before this
    # (live-verified vs 2.21.6, issue #1987).
    output.wont_include("Unhandled exception")
    output.must_include("[ERROR]: Task failed: Action failed: A 'failed_when' expression failed: Syntax error in template: No test named 'nosuchtest'.")
    output.must_include(%("msg": "ran=Syntax error in template: No test named 'nosuchtest'."))
  end
end
