require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# `static:` is a pre-2.x include-timeout hint that ansible-core still
# parses as a TASK ATTRIBUTE (TaskInclude/IncludeRole only) - it never
# conflicts with the action and never becomes the action itself. Found
# via AerisCloud.repos (round 1200037): its `- include: amazon.yml` +
# `static: no` died here as "conflicting action statements: include,
# static" where ansible-core 2.19.11 refuses the run with the
# include-removed error instead (rc=1); and `- debug:` + `static: no`
# is ansible's own attribute-validation refusal (rc=4, live-verified):
#   'static' is not a valid attribute for a Task
#   This error can be suppressed as a warning using the
#   "invalid_task_attribute_failed" configuration
describe "static: task attribute handling" do
  it "does not conflict with the action, so a bare include: dies as removed" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include: amazon.yml\n      static: no\n      when: \"ansible_distribution == 'Amazon'\"\n"
    ex = assert_raises(Krikri::RemovedActionError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("The 'ansible.builtin.include' action plugin has been removed. Use include_tasks or import_tasks instead. This feature was removed from ansible-core in a release after 2023-05-16.")
  end

  it "refuses static: beside a non-include action as an invalid attribute" do
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - name: bad task\n      ansible.builtin.debug:\n        msg: hi\n      static: no\n"
    ex = assert_raises(Krikri::InvalidTaskAttributeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("'static' is not a valid attribute for a Task\nThis error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration")
    ex.render.as(String).lines.first.must_equal("[ERROR]: 'static' is not a valid attribute for a Task")
  end

  it "lets static: ride along on include_tasks (its own TaskInclude validation)" do
    # include_tasks: + static: keeps raising the TaskInclude attribute
    # error from the include parser (not the generic Task one) - same
    # behavior as before this change, now via the non-conflict path.
    content = "---\n- name: p\n  hosts: web1\n  tasks:\n    - include_tasks: other.yml\n      static: no\n"
    ex = assert_raises(Krikri::PlaybookParser::InvalidIncludeAttributeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("'static' is not a valid attribute for a TaskInclude")
  end

  it "refuses listen: on a plain task as an invalid Task attribute" do
    content = "---\n- name: p\n  hosts: web1\n  gather_facts: false\n  tasks:\n    - debug: msg=x\n      listen: foo\n"
    ex = assert_raises(Krikri::InvalidTaskAttributeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("'listen' is not a valid attribute for a Task\nThis error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration")
    ex.render.as(String).lines.first.must_equal("[ERROR]: 'listen' is not a valid attribute for a Task")
  end

  it "refuses listen: on a static import_tasks as an invalid TaskInclude attribute" do
    content = "---\n- name: p\n  hosts: web1\n  gather_facts: false\n  tasks:\n    - import_tasks: missing.yml\n      listen: foo\n"
    ex = assert_raises(Krikri::InvalidTaskAttributeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("'listen' is not a valid attribute for a TaskInclude\nThis error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration")
    ex.render.as(String).lines.first.must_equal("[ERROR]: 'listen' is not a valid attribute for a TaskInclude")
  end

  it "refuses listen: on a static import_role as an invalid IncludeRole attribute" do
    content = "---\n- name: p\n  hosts: web1\n  gather_facts: false\n  tasks:\n    - import_role:\n        name: missingrole\n      listen: foo\n"
    ex = assert_raises(Krikri::InvalidTaskAttributeError) do
      Krikri::PlaybookParser.parse_string(content)
    end
    ex.message.must_equal("'listen' is not a valid attribute for a IncludeRole\nThis error can be suppressed as a warning using the \"invalid_task_attribute_failed\" configuration")
    ex.render.as(String).lines.first.must_equal("[ERROR]: 'listen' is not a valid attribute for a IncludeRole")
  end

  it "keeps listen: on a handler meta: task so notify by topic finds it" do
    content = "---\n- name: p\n  hosts: web1\n  gather_facts: false\n  tasks:\n    - debug: msg=x\n      notify: topic1\n  handlers:\n    - name: h\n      meta: noop\n      listen: topic1\n"
    play = Krikri::PlaybookParser.parse_string(content).plays[0]
    play.handlers[0].listen.must_equal(["topic1"])
  end
end
