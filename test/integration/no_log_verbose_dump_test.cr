require "../minitest_helper"

# Regression spec for issue #2926: at -v and above real ansible dumps a
# no_log result as the censored payload for ok/changed/loop-item lines and
# for skipping lines. krikri printed the status line bare for ok/changed
# and dumped the raw skip result for skipped tasks.
private NLV_ROOT = File.expand_path("../..", __DIR__)
private NLV_BIN  = File.join(NLV_ROOT, "bin", "krikri-playbook")
private NLV_INV  = File.join(NLV_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_no_log_verbose_playbook(yaml : String, flags : Array(String) = ["-v"])
  playbook = File.tempname("no-log-verbose-dump", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(NLV_BIN, ["-i", NLV_INV] + flags + [playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

private NLV_PLAYBOOK = <<-YAML
  - hosts: localhost
    gather_facts: false
    tasks:
      - debug: msg=hi
        no_log: true
      - command: /bin/true
        no_log: true
      - command: /bin/true
        loop: [1, 2]
        no_log: true
      - command: /bin/true
        when: false
        no_log: true
      - command: /bin/true
        loop: [1]
        when: false
        no_log: true
  YAML

describe "no_log result dumps at -v" do
  it "censors ok, changed and loop-item dumps" do
    status, output = run_no_log_verbose_playbook(NLV_PLAYBOOK)

    status.success?.must_equal(true, output)
    output.must_include(%(ok: [localhost] => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result"}))
    output.must_include(%(changed: [localhost] => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": true}))
    output.must_include(%(changed: [localhost] => (item=(censored due to no_log)) => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": true}))
  end

  it "censors the solo, loop-item and aggregate skip dumps" do
    _status, output = run_no_log_verbose_playbook(NLV_PLAYBOOK)

    output.must_include(%(skipping: [localhost] => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
    output.must_include(%(skipping: [localhost] => (item=(censored due to no_log))  => {"censored": "the output has been hidden due to the fact that 'no_log: true' was specified for this result", "changed": false}))
  end

  it "keeps the censored dump pretty at -vvv" do
    _status, output = run_no_log_verbose_playbook(NLV_PLAYBOOK, ["-vvv"])

    output.must_include("ok: [localhost] => {\n    \"censored\": \"the output has been hidden due to the fact that 'no_log: true' was specified for this result\"\n}")
  end
end
