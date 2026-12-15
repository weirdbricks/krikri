require "../minitest_helper"

# ansible-core validates the TYPE of a conditional field before it
# evaluates it (Conditional._check_conditional): a clause that is neither a
# string nor a bare boolean - an int, a float, a sequence, a mapping, a
# timestamp - fails the task with "Conditional expressions must be
# strings." krikri stringified the value at parse time, so the YAML type
# was gone by evaluation: `when: 0` ran as the expression "0" and failed
# with the strict non-boolean-result wording, and a mapping literal was
# read as a variable name (issue #2900, live-verified vs 2.21.6).
#
# A bare `when: true`/`when: false` stays a valid conditional (real takes
# it as the clause's own boolean), and a VARIABLE holding an int keeps the
# non-boolean-result error - only a literal non-string in the playbook is
# refused by type.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private NON_STRING_WORDING = "Task failed: A 'when' expression failed: Conditional expressions must be strings."

private def run_conditional_playbook(yaml : String)
  playbook = File.tempname("non-string-conditional", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s, playbook}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

private def gated_playbook(condition : String, vars : String = "") : String
  <<-YAML
  - hosts: localhost
    connection: local
    gather_facts: false
    #{vars}
    tasks:
      - name: gated
        ansible.builtin.debug:
          msg: "TASK-RAN"
        when: #{condition}
  YAML
end

describe "non-string conditional values" do
  it "refuses an int literal by type instead of evaluating it as an expression" do
    status, output, playbook = run_conditional_playbook(gated_playbook("0"))

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: #{NON_STRING_WORDING}")
    # Real's three-record chain: the shortened middle link plus the detail
    # as its own record, both pinned at the clause's value token, then the
    # ALLOW_BROKEN_CONDITIONALS hint.
    output.must_include("<<< caused by >>>\n\nA 'when' expression failed.\nOrigin: #{playbook}:9:13")
    output.must_include("<<< caused by >>>\n\nConditional expressions must be strings.")
    output.must_include("ALLOW_BROKEN_CONDITIONALS")
    output.must_include(%("msg": "#{NON_STRING_WORDING}"))
    output.wont_include("Conditional result (")
    output.wont_include("\"msg\": \"TASK-RAN\"")
  end

  it "refuses a mapping literal by type rather than reading it as a variable name" do
    status, output, _playbook = run_conditional_playbook(gated_playbook("{a: 1}"))

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: #{NON_STRING_WORDING}")
    output.wont_include("is undefined")
    output.wont_include("\"msg\": \"TASK-RAN\"")
  end

  it "refuses a float literal by type" do
    status, output, _playbook = run_conditional_playbook(gated_playbook("1.5"))

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: #{NON_STRING_WORDING}")
    output.wont_include("Conditional result (")
  end

  it "refuses a sequence literal by type" do
    status, output, _playbook = run_conditional_playbook(gated_playbook("[1, 2]"))

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: #{NON_STRING_WORDING}")
    output.wont_include("Conditional result (")
    output.wont_include("\"msg\": \"TASK-RAN\"")
  end

  it "still runs or skips on a bare boolean literal" do
    status, output, _playbook = run_conditional_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: runs
          ansible.builtin.debug:
            msg: "RAN-TRUE"
          when: true
        - name: skips
          ansible.builtin.debug:
            msg: "RAN-FALSE"
          when: false
    YAML

    status.exit_code.must_equal(0)
    output.must_include("\"msg\": \"RAN-TRUE\"")
    output.wont_include("RAN-FALSE")
    output.wont_include("Conditional expressions must be strings")
  end

  it "keeps the non-boolean-result error for a variable that holds an int" do
    status, output, _playbook = run_conditional_playbook(
      gated_playbook("n_one", "vars:\n      n_one: 1"))

    status.exit_code.must_equal(2)
    output.must_include("Conditional result (True) was derived from value of type 'int'")
    output.wont_include("Conditional expressions must be strings")
  end

  it "refuses a non-string when: inherited from a block, on the block's clause" do
    status, output, playbook = run_conditional_playbook(<<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - block:
            - name: inside
              ansible.builtin.debug:
                msg: "TASK-RAN"
          when: 0
    YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: #{NON_STRING_WORDING}")
    output.must_include("Conditional expressions must be strings.\nOrigin: #{playbook}:9:13")
    output.wont_include("\"msg\": \"TASK-RAN\"")
  end
end
