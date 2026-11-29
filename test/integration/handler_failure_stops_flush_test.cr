require "file_utils"
require "../minitest_helper"

# A failing handler takes its host out of the play exactly like a failing
# task does, so no LATER handler of the same flush runs for that host.
# Ansible inlines the notified handlers at the flush_handlers point and
# runs them as ordinary tasks, which is why the flush stops there.
#
# Every case below was measured against ansible-core 2.21.6 (issue #2033,
# christiangda.amazon_cloudwatch_agent: its "Reload amazon-cloudwatch-agent"
# handler fails on a host with no instance metadata service and real never
# runs the following "Reload logrotate" handler, while krikri used to).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def handler_flush_transcript(playbook : String) : String
  dir = File.tempname("handler-failure")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "inv.ini"), "localhost ansible_connection=local\n")
  File.write(File.join(dir, "pb.yml"), playbook)

  output = IO::Memory.new
  Process.run(BINARY, ["-i", "inv.ini", "pb.yml"], output: output, error: output, chdir: dir)
  output.to_s
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "a failing handler stops the rest of its flush" do
  it "skips a later handler once the previous handler failed" do
    transcript = handler_flush_transcript(<<-YAML)
      - hosts: all
        gather_facts: false
        tasks:
          - name: kick
            ansible.builtin.debug: {msg: "kick"}
            changed_when: true
            notify: [first, second]
        handlers:
          - name: first
            ansible.builtin.debug: {msg: "FIRST"}
            failed_when: true
          - name: second
            ansible.builtin.debug: {msg: "SECOND"}
      YAML

    transcript.must_include("RUNNING HANDLER [first]")
    transcript.wont_include("RUNNING HANDLER [second]")
    transcript.wont_include("SECOND")
    transcript.must_match(/localhost\s+: ok=1\s+changed=1\s+unreachable=0\s+failed=1/)
  end

  # force_handlers lifts the halt for a host that failed BEFORE the flush,
  # but not for one a handler fails on DURING it.
  it "still flushes every handler of a host that failed before the flush" do
    transcript = handler_flush_transcript(<<-YAML)
      - hosts: all
        gather_facts: false
        force_handlers: true
        tasks:
          - name: kick
            ansible.builtin.debug: {msg: "kick"}
            changed_when: true
            notify: [first, second]
          - name: fail the play
            ansible.builtin.fail: {msg: "boom"}
        handlers:
          - name: first
            ansible.builtin.debug: {msg: "FIRST"}
          - name: second
            ansible.builtin.debug: {msg: "SECOND"}
      YAML

    transcript.must_include("RUNNING HANDLER [first]")
    transcript.must_include("RUNNING HANDLER [second]")
  end

  it "skips a later handler under force_handlers when a handler itself failed" do
    transcript = handler_flush_transcript(<<-YAML)
      - hosts: all
        gather_facts: false
        force_handlers: true
        tasks:
          - name: kick
            ansible.builtin.debug: {msg: "kick"}
            changed_when: true
            notify: [first, second]
          - name: fail the play
            ansible.builtin.fail: {msg: "boom"}
        handlers:
          - name: first
            ansible.builtin.debug: {msg: "FIRST"}
            failed_when: true
          - name: second
            ansible.builtin.debug: {msg: "SECOND"}
      YAML

    transcript.must_include("RUNNING HANDLER [first]")
    transcript.wont_include("RUNNING HANDLER [second]")
    transcript.wont_include("SECOND")
  end
end
