require "../minitest_helper"

# Registered key ORDER of FAILED controller-side action results, live-verified
# against ansible-core 2.21.6 per action with `{{ r | to_json }}` under
# `ignore_errors: true` (2.21's UnifiedTaskResult field-led export puts
# `changed, failed` first, then the action's own keys / controller-added
# `exception: "(traceback unavailable)"`, then `msg`; see
# Krikri::FAILED_KEY_ORDER_DEFAULT and ResultShape):
#
#   fail            - changed, failed, exception, msg
#   assert          - changed, failed, exception, msg, evaluated_to, assertion
#   copy/template   - changed, failed, exception, msg   (missing controller src)
#   unarchive       - changed, failed, exception, msg
#   add_host        - changed, failed, exception, msg
#   group_by        - changed, failed, exception, msg
#   set_fact        - changed, failed, exception, msg   (invalid variable name)
#   debug (args)    - changed, failed, exception, msg   (undefined var in msg:)

private BINARY    = File.expand_path("../../bin/krikri-playbook", __DIR__)
private INVENTORY = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)

# Runs a play whose only failing task registers `r`, and returns that
# registered result's keys in order.
private def failed_key_order(tasks : String) : Array(String)
  playbook = File.tempname("action-failure-key-order", ".yml")
  # Dedent the heredoc task block, then re-indent it under `tasks:` next to
  # the dump task (krikri's parser rejects mismatched sibling indentation).
  body = tasks.lines.map(&.chomp).reject(&.empty?)
  pad = body.min_of { |line| line.size - line.lstrip.size }
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      connection: local
      tasks:
    #{body.map { |line| "        " + line[pad..] }.join("\n")}
            - name: dump
              ansible.builtin.copy:
                content: |-
                  {{ r | to_json }}
                dest: #{PluginSpecHelper.tmp_path("action-failure-order.json")}
    YAML
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  status.success?.must_equal(true, output.to_s)
  JSON.parse(File.read(PluginSpecHelper.tmp_path("action-failure-order.json"))).as_h.keys
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "action-level failure registered key order" do
  it "registers fail with changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: f
        ansible.builtin.fail: {msg: boom}
        ignore_errors: true
        register: r
    T
  end

  it "registers assert as changed, failed, exception, msg then its condition keys" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg", "evaluated_to", "assertion"])
      - name: a
        ansible.builtin.assert: {that: [false], fail_msg: nope}
        ignore_errors: true
        register: r
    T
  end

  it "registers copy's missing controller src as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: c
        ansible.builtin.copy: {src: /nonexistent-src-key-order, dest: /tmp/krikri-key-order-dst}
        ignore_errors: true
        register: r
    T
  end

  it "registers template's missing controller src as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: t
        ansible.builtin.template: {src: /nonexistent-tmpl.j2, dest: /tmp/krikri-key-order-out.txt}
        ignore_errors: true
        register: r
    T
  end

  it "registers unarchive's missing controller src as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: u
        ansible.builtin.unarchive: {src: /nonexistent-key-order.tgz, dest: /tmp/krikri-key-order-dir}
        ignore_errors: true
        register: r
    T
  end

  it "registers add_host's missing-name failure as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: h
        ansible.builtin.add_host: {}
        ignore_errors: true
        register: r
    T
  end

  it "registers group_by's missing-key failure as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: g
        ansible.builtin.group_by: {}
        ignore_errors: true
        register: r
    T
  end

  it "registers set_fact's invalid variable name as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: s
        ansible.builtin.set_fact: {"bad name": 1}
        ignore_errors: true
        register: r
    T
  end

  it "registers a debug arg-finalization failure as changed, failed, exception, msg" do
    failed_key_order(<<-T).must_equal(["changed", "failed", "exception", "msg"])
      - name: d
        ansible.builtin.debug: {msg: "{{ nope_undefined_key_order }}"}
        ignore_errors: true
        register: r
    T
  end
end
