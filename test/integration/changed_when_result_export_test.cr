require "../minitest_helper"

# ansible-core 2.21's UnifiedTaskResult exports `changed_when_result` for
# every task that declares changed_when: - the raising path already had
# it (changed_when_error_result_shape_test.cr), but krikri left the key
# off the ordinary success/failure verdicts entirely. Found via issue
# #960's adarnimrod.openwrt-bootstrap run, whose `raw: opkg update` with
# `changed_when: False` dumps the key on its fatal result
# (live-verified vs 2.21.6). Real leaves the loop AGGREGATE without it -
# the verdict lives on each item result - and never evaluates
# changed_when: on a skipped task, so neither gets the key.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_playbook(yaml : String)
  playbook = File.tempname("changed-when-result-export", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  output.to_s
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "changed_when_result is exported on every changed_when: verdict" do
  it "carries the verdict on a failed raw task's dumped result" do
    output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: raw whose command does not exist
            raw: krikri-issue-960-not-a-command
            changed_when: False
      YAML

    output.must_include(%({"changed": false, "changed_when_result": false, "msg": "non-zero return code"))
  end

  it "carries the verdict on an ok result and each loop item, never the aggregate" do
    output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped raw
            raw: echo {{ item }}
            loop: [1, 2]
            changed_when: False
            register: looped
          - debug:
              msg: "item: {{ looped.results[0].changed_when_result }}"
          - debug:
              msg: "aggregate: {{ 'changed_when_result' not in looped }}"
          - name: ok raw
            raw: echo hi
            changed_when: True
            register: ok_result
          - debug:
              msg: "ok: {{ ok_result.changed_when_result }}"
      YAML

    output.must_include(%("msg": "item: False"))
    output.must_include(%("msg": "aggregate: True"))
    output.must_include(%("msg": "ok: True"))
  end

  # A controller-side exception raised out of the action plugin (here copy's
  # missing src, an AnsibleActionFail) escapes ansible's _execute_internal
  # before its changed_when:/failed_when: block, so real's fatal result
  # carries neither verdict - and `failed_when: false` cannot rescue it
  # (live-verified vs 2.21.6, issue #2935: the register holds only
  # changed/failed/exception/msg and the play still fails).
  it "omits the verdict for a raised controller-side action exception" do
    output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy from a src the controller does not have
            copy:
              src: /nonexistent/issue-2935/package.deb
              dest: /tmp/
            changed_when: False
      YAML

    output.must_include(%({"changed": false, "msg": "Unexpected AnsibleActionFail error: Could not find or access '/nonexistent/issue-2935/package.deb' on the Ansible Controller."}))
    output.wont_include("changed_when_result")
  end

  it "keeps a raised controller-side action exception fatal under failed_when: false" do
    output = run_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: copy from a src the controller does not have
            copy:
              src: /nonexistent/issue-2935/package.deb
              dest: /tmp/
            failed_when: False
          - name: the play must never reach this
            debug:
              msg: issue-2935-after-the-failure
      YAML

    output.must_include(%(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Unexpected AnsibleActionFail error:))
    output.wont_include("issue-2935-after-the-failure")
    output.must_include("failed=1")
  end
end
