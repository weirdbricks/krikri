require "../minitest_helper"
require "file_utils"

# ansible.builtin.assert `that:` item types and message validation
# parity (issue #2535, live-verified against ansible-core 2.21.6):
#
# - a missing `that:` reports "missing required arguments: that";
# - a non-string item ([123], [1.5], [[1]], [{a: 1}], a templated
#   non-string scalar) fails "Conditional expressions must be strings."
#   before compiling, an empty/null/blank item fails the
#   empty-conditional wording, and a bare YAML bool item is the bool
#   itself (false reports `assertion: false`, a quoted "False" stays
#   the string "False");
# - the `msg` alias folds into `fail_msg` and wins over it;
# - a dict/null/non-string-list `fail_msg:`/`success_msg:` fails with
#   Ansible's str_or_list_of_str wrapped TypeError before any condition
#   runs, even when `that:` is missing;
# - an unparseable item (`x ==`, `(x == 5`, `# comment`, adjacent
#   operands) fails "Syntax error in expression: <Jinja detail>";
# - a whole-template `that: "{{ mylist }}"` resolves to the list before
#   validation, while a literal `{{ 'x == 5' }}` is refused as an
#   untrusted expression;
# - an empty `fail_msg:` ("" or []) refills the registered msg to
#   "Task failed: Action failed: Unknown error.".
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("assert-that-types", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

private def assert_play(that_yaml : String, extra_yaml : String = "") : String
  <<-YAML
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        x: 5
        mylist: ["x == 5", "x > 0"]
        badlist: ["x == 6"]
      tasks:
        - name: the assert
          ansible.builtin.assert:
    #{that_yaml}
    #{extra_yaml}
          register: r
          ignore_errors: true
        - name: dump
          debug: msg="{{ r | to_json }}"
    YAML
end

describe "assert that: item types and message validation" do
  it "reports a missing that: with real's plural wording" do
    _status, output = run_playbook(assert_play("          {}"))
    output.must_include(%("msg": "missing required arguments: that"))
    output.wont_include("missing required argument: that")
  end

  it "fails a non-string int item as a must-be-strings conditional" do
    _status, output = run_playbook(assert_play("          that: [123]"))
    output.must_include("Task failed: Conditional expressions must be strings.")
    output.wont_include("Conditional result")
  end

  it "fails an empty item with the empty-conditional wording and hint" do
    _status, output = run_playbook(assert_play(%(          that: "")))
    output.must_include("Task failed: Empty conditional expressions are not allowed.")
    output.must_include("Broken conditionals can be temporarily allowed")
    output.wont_include("'' is undefined")
  end

  it "fails a null item with the empty-conditional wording" do
    _status, output = run_playbook(assert_play("          that: [null]"))
    output.must_include("Task failed: Empty conditional expressions are not allowed.")
  end

  it "reports a bare false bool item as the bool itself" do
    _status, output = run_playbook(assert_play("          that: [false]"))
    output.must_include(%("assertion": false))
    output.wont_include(%("assertion": "False"))
  end

  it "passes a bare true bool item" do
    _status, output = run_playbook(assert_play("          that: [true]"))
    output.must_include("All assertions passed")
    output.wont_include("Assertion failed")
  end

  it "keeps a quoted \"False\" item a string assertion" do
    _status, output = run_playbook(assert_play(%(          that: ["False"])))
    output.must_include(%("assertion": "False"))
  end

  it "lets the msg alias win over fail_msg" do
    _status, output = run_playbook(assert_play(%(          that: ["x == 6"]),
      %(          msg: "aliasmsg"\n          fail_msg: "failmsg")))
    output.must_include(%("msg": "aliasmsg"))
    output.wont_include(%("msg": "failmsg"))
  end

  it "rejects a dict fail_msg with str_or_list_of_str's wrapped TypeError" do
    _status, output = run_playbook(assert_play(%(          that: ["x == 6"]),
      %(          fail_msg: {a: 1})))
    output.must_include("argument 'fail_msg' is of type dict and we were unable to convert to str_or_list_of_str: a string or list of strings is required")
    output.wont_include(%("assertion"))
  end

  it "reports the missing that: ahead of a dict fail_msg" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: the assert
            ansible.builtin.assert:
              fail_msg: {a: 1}
            register: r
            ignore_errors: true
          - name: dump
            debug: msg="{{ r | to_json }}"
      YAML
    output.must_include(%("msg": "missing required arguments: that"))
  end

  it "rejects a null fail_msg as NoneType" do
    _status, output = run_playbook(assert_play(%(          that: ["x == 6"]),
      %(          fail_msg:)))
    output.must_include("argument 'fail_msg' is of type NoneType and we were unable to convert to str_or_list_of_str")
  end

  it "phrases a truncated item as a Jinja syntax error" do
    _status, output = run_playbook(assert_play(%(          that: ["x =="])))
    output.must_include("Task failed: Syntax error in expression: unexpected 'end of template'")
    output.wont_include("'' is undefined")
  end

  it "phrases an adjacent-operand item as chunk after expression" do
    _status, output = run_playbook(assert_play(%(          that: ["x 5"])))
    output.must_include("Task failed: Syntax error in expression: chunk after expression")
  end

  it "resolves a whole-template that: list before validation" do
    _status, output = run_playbook(assert_play(%(          that: "{{ mylist }}")))
    output.must_include("All assertions passed")
  end

  it "fails the first bad item of a whole-template that: list" do
    _status, output = run_playbook(assert_play(%(          that: "{{ badlist }}")))
    output.must_include(%("assertion": "x == 6"))
    output.must_include(%("msg": "Assertion failed"))
  end

  it "refills an empty fail_msg to the Unknown error brief" do
    _status, output = run_playbook(assert_play(%(          that: ["x == 6"]),
      %(          fail_msg: "")))
    output.must_include(%("msg": "Task failed: Action failed: Unknown error."))
  end

  it "keeps an empty success_msg a real empty msg on a passing assert" do
    _status, output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: the assert
            ansible.builtin.assert:
              that: ["1 == 1"]
              success_msg: ""
            register: r
          - name: dump
            debug: msg="{{ r | to_json }}"
      YAML
    output.must_include(%("msg": ""))
  end
end
