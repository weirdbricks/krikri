require "../minitest_helper"
require "../../src/krikri/playbook_parser"

# Issue #2920: a dynamic include_tasks:/include_role: line carrying a
# legacy with_<lookup>: keyword loops once per lookup result in real
# ansible, exactly like a module task does (TaskInclude/IncludeRole ARE
# Tasks there, so they carry the same loop attributes). krikri's include
# parsers used to know only loop:/with_items:/with_list:/with_first_found:/
# with_subelements: and silently dropped every other keyword, running the
# include ONCE with `item` unbound.
describe "Krikri::PlaybookParser include loop keywords (issue #2920)" do
  private def include_task(task_yaml : String) : Krikri::Task
    body = task_yaml.strip.lines.map { |line| "      #{line}" }.join("\n")
    playbook = Krikri::PlaybookParser.parse_string(
      "- name: include loop play\n  hosts: all\n  gather_facts: false\n  tasks:\n#{body}\n")
    playbook.plays[0].tasks[0]
  end

  it "loops include_tasks over with_dict" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_dict: {a: b, c: d}
      YAML
    (task.loop_kw.items || [] of JSON::Any).map(&.to_json).must_equal([
      %({"key":"a","value":"b"}),
      %({"key":"c","value":"d"}),
    ])
  end

  it "keeps with_file on include_tasks" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_file: /tmp/one.txt
      YAML
    task.loop_kw.file.must_equal(["/tmp/one.txt"])
  end

  it "keeps with_fileglob on include_tasks" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_fileglob: /tmp/*.txt
      YAML
    task.loop_kw.fileglob.must_equal(["/tmp/*.txt"])
  end

  it "loops include_tasks over with_together" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_together:
          - [1, 2]
          - [3, 4]
      YAML
    (task.loop_kw.items || [] of JSON::Any).map(&.to_json).must_equal(["[1,3]", "[2,4]"])
  end

  it "keeps with_flattened sources on include_tasks" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_flattened:
          - [1, 2]
          - [3]
      YAML
    (task.loop_kw.flattened || [] of JSON::Any).map(&.to_json).must_equal(["[1,2]", "[3]"])
  end

  it "keeps with_filetree on include_tasks" do
    task = include_task(<<-YAML)
      - include_tasks: a.yml
        with_filetree: /tmp/tree
      YAML
    task.loop_kw.filetree.must_equal(["/tmp/tree"])
  end

  it "loops include_role over with_dict" do
    task = include_task(<<-YAML)
      - include_role:
          name: r1
        with_dict: {a: b}
      YAML
    (task.loop_kw.items || [] of JSON::Any).map(&.to_json).must_equal([%({"key":"a","value":"b"})])
  end

  it "keeps with_first_found on include_role" do
    task = include_task(<<-YAML)
      - include_role:
          name: r1
        with_first_found:
          - a.yml
      YAML
    task.loop_kw.first_found.must_equal(["a.yml"])
  end

  # The dict form WITHOUT its list wrapper (issue #3003's audit): real's
  # with_<lookup>: machinery feeds the bare mapping to the lookup as ONE
  # dict term - identical to the canonical one-element list - while the
  # parser used to fall into the scalar arm and die on the Hash cast.
  it "reads a wrapper-less with_first_found dict as one term" do
    task = include_task(<<-YAML)
      - include_vars: "{{ item }}"
        with_first_found:
          files:
            - one.yml
          paths:
            - distribution
      YAML
    task.loop_kw.first_found.must_equal(["one.yml"])
    task.loop_kw.first_found_paths.must_equal(["distribution"])
    # The strict-render scalar form is its own spelling - the dict must not
    # inherit it.
    task.loop_kw.first_found_string_form?.must_equal(false)
    task.loop_kw.first_found_skip?.must_equal(false)
  end

  it "reads skip: from a wrapper-less with_first_found dict" do
    task = include_task(<<-YAML)
      - include_vars: "{{ item }}"
        with_first_found:
          files:
            - one.yml
          skip: true
      YAML
    task.loop_kw.first_found.must_equal(["one.yml"])
    task.loop_kw.first_found_skip?.must_equal(true)
    task.loop_kw.first_found_paths.must_be_nil
  end

  it "keeps the scalar with_first_found string form flagged" do
    task = include_task(<<-YAML)
      - include_vars: "{{ item }}"
        with_first_found: "{{ candidates }}"
      YAML
    task.loop_kw.first_found.must_equal(["{{ candidates }}"])
    task.loop_kw.first_found_string_form?.must_equal(true)
  end
end
