require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# Regression tests for the CLI-mode output-parity work on Ansible's
# ModuleArgsParser refusals (live-verified vs 2.19.11): a SECOND
# non-keyword key beside the chosen action is a whole-playbook abort -
# "conflicting action statements: <first>, <second>" named in task-key
# order, rc=4, with the task's Origin block - and a non-string,
# non-mapping value on the chosen action is mod_args' "unexpected
# parameter type in action: <class 'bool'>", checked BEFORE any later
# key's conflict can fire.
describe "conflicting action statement detection" do
  it "raises the conflict for an unknown key after the action" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: bad task\n      ansible.builtin.debug:\n        msg: hi\n      any_bogus_keyword: yes\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("conflicting action statements: ansible.builtin.debug, any_bogus_keyword")
    # The Origin block only renders when the playbook exists on disk
    # (parse_string's in-memory default path doesn't), so assert the
    # [ERROR] line; the full Origin block is covered live by
    # scripts/cli_output_parity.sh's syntax-check-kw-err case.
    ex.render.as(String).lines.first.must_equal("[ERROR]: conflicting action statements: ansible.builtin.debug, any_bogus_keyword")
  end

  it "names a legacy key before the module when the legacy key comes first in the task" do
    # ansible's load-time parse runs mod_args with
    # skip_action_validation=True, so the first unrecognized key becomes
    # the action and the conflict message follows task-key order:
    # alekseenkoss77.influxdb-backup's `sudo_user:` above `file:` reported
    # "sudo_user, file", not "file, sudo_user".
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: Create backups directory\n      sudo_user: deploy\n      file: path=/home/deploy/backups state=directory\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("conflicting action statements: sudo_user, file")
  end

  it "names the module before the legacy key when the module comes first in the task" do
    # The same conflict with the module key written first - ansible still
    # reports in task-key order ("file, sudo_user", live-verified vs 2.21.6).
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: Create backups directory\n      file: path=/home/deploy/backups state=directory\n      sudo_user: deploy\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("conflicting action statements: file, sudo_user")
  end

  it "raises the conflict for a dict-valued unknown key after the action" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: d1\n      ansible.builtin.debug:\n        msg: hi\n      foo_bar:\n        a: b\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("conflicting action statements: ansible.builtin.debug, foo_bar")
  end

  it "type-checks a bool-valued first action before any later conflict" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: d1\n      any_bogus_keyword: yes\n      ansible.builtin.debug:\n        msg: hi\n"
    ex = assert_raises(Krikri::MetaActionTypeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("unexpected parameter type in action: <class 'bool'>")
  end

  it "reports the conflict, not a bool type error, when a legacy key precedes an action directive" do
    # ansibl3.ubuntu_sunjava: `sudo: yes` written ABOVE `action:
    # apt_repository ...`. ansible resolves the directive before its key
    # walk, so the legacy key can only conflict - the bool type error
    # belongs to directive-less tasks only (live-verified vs 2.21.6).
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: add sunjava repository\n      sudo: yes\n      action: apt_repository repo=\"ppa:webupd8team/java\" state=present update_cache=yes\n      tags: sunjava\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("conflicting action statements: apt_repository, sudo")
  end

  it "refuses a keyword-only task with no module as a whole-playbook error" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: check schema\n      environment: {A: b}\n    - debug: msg=hi\n"
    ex = assert_raises(Krikri::ConflictingActionStatementsError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("no module/action detected in task.")
    ex.render.as(String).lines.first.must_equal("[ERROR]: no module/action detected in task.")
  end

  it "keeps parsing a plain multi-key task without conflict" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: ok task\n      ansible.builtin.debug:\n        msg: hi\n      when: true\n      tags: [a]\n"
    play = Krikri::PlaybookParser.parse_string(content).plays[0]
    play.tasks[0].module_name.must_equal("ansible.builtin.debug")
  end

  it "accepts the timeout: task keyword beside an action" do
    # `timeout:` is a real ansible-core task keyword (per-task time
    # limit). Treated as a second action it aborted whole playbooks with
    # "conflicting action statements: ansible.builtin.command, timeout"
    # (ansibleguy.addons_nftables round 2300479, ansibleguy.sw_mailcow
    # round 2300709, both rc=4 before anything ran; ansible-core parses
    # the same tasks fine and proceeds).
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: t\n      ansible.builtin.command: \"echo hi\"\n      timeout: 5\n"
    play = Krikri::PlaybookParser.parse_string(content).plays[0]
    play.tasks[0].module_name.must_equal("ansible.builtin.command")
  end

  it "keeps a module-dict timeout: argument a module arg, not the task keyword" do
    # Only the task-LEVEL timeout: (a sibling of the module key) is the
    # keyword; a timeout inside the module's own arg dict stays a module
    # parameter (e.g. uri's own timeout).
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: t\n      ansible.builtin.uri:\n        url: http://example.com\n        timeout: 5\n"
    play = Krikri::PlaybookParser.parse_string(content).plays[0]
    play.tasks[0].module_name.must_equal("ansible.builtin.uri")
    play.tasks[0].params["timeout"].to_s.includes?("5").must_equal(true)
  end

  # Issue #2931: ansible's helpers.load_list_of_tasks runs
  # ModuleArgsParser(skip_action_validation=True) on every task BEFORE it
  # builds the include/import class, so a stray sibling key beside one is
  # this SAME conflict - never the include's own "'x' is not a valid
  # attribute for a TaskInclude" refusal, and never a silently ignored key.
  describe "on include and import tasks (issue #2931)" do
    it "refuses a sibling apply: on include_tasks:" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include_tasks: a.yml\n      apply:\n        tags: applied\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: include_tasks, apply")
    end

    it "refuses a sibling apply: on import_tasks: instead of running the import" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - import_tasks: a.yml\n      apply:\n        tags: applied\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: import_tasks, apply")
    end

    it "refuses an unknown sibling key on import_role:" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - import_role:\n        name: r1\n      foo: bar\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: import_role, foo")
    end

    it "refuses a second include directive, named in task-key order" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include_tasks: a.yml\n      import_tasks: a.yml\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: include_tasks, import_tasks")
    end

    it "names a legacy local_action: by its module, ahead of the include" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include_tasks: a.yml\n      local_action: debug msg=x\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: debug, include_tasks")
    end

    it "reports the conflict before the static: attribute refusal" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - import_tasks: a.yml\n      static: no\n      apply:\n        tags: applied\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: import_tasks, apply")
    end

    it "reports the conflict before the loop_with: type check" do
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - import_tasks: a.yml\n      loop_with:\n        - 1\n      apply:\n        tags: applied\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: import_tasks, apply")
    end

    it "refuses a sibling apply: on a handler's include_tasks:" do
      content = "---\n- name: p\n  hosts: web1\n  gather_facts: false\n  handlers:\n    - include_tasks: a.yml\n      apply:\n        tags: applied\n  tasks:\n    - debug: msg=hi\n"
      ex = assert_raises(Krikri::ConflictingActionStatementsError) do
        Krikri::PlaybookParser.parse_string(content)
      end
      ex.message.must_equal("conflicting action statements: include_tasks, apply")
    end

    it "keeps the supported mapping spelling of apply: on include_tasks:" do
      # include_tasks: {file: ..., apply: ...} is the form real accepts - the
      # apply: is an option of the directive, not a task-key sibling.
      content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include_tasks:\n        file: a.yml\n        apply:\n          tags: applied\n"
      task = Krikri::PlaybookParser.parse_string(content).plays[0].tasks[0]
      task.module_name.must_equal("_include_tasks")
    end
  end
end
