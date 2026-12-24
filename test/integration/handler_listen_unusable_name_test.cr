require "../minitest_helper"

# Issue #3523: a handler whose `name:` template fails to render is skipped
# by the NAME search only. A notification whose listen: topic matches it
# still runs it (real ansible-core 2.21.6, live-verified), with the error
# marker as its banner. Runs the compiled binary: the run, its recap and
# its exit code are what the handler's listen: match decides.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_listen_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("handler-listen-unusable", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "a listen:-notified handler whose name does not template (#3523)" do
  it "runs for an unknown filter in the name" do
    status, output = run_listen_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: Notify by topic
            command: echo hi
            changed_when: true
            notify: restart stack
        handlers:
          - name: "restart {{ 'x' | nosuchfilter }}"
            listen: restart stack
            debug:
              msg: handler ran
      YAML

    status.exit_code.must_equal(0)
    output.must_include("RUNNING HANDLER [")
    output.must_include("handler ran")
    output.must_include("ok=2    changed=1")
  end

  it "runs for a syntax error in the name" do
    status, output = run_listen_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: Notify by topic
            command: echo hi
            changed_when: true
            notify: restart stack
        handlers:
          - name: "restart {{ 1 + }}"
            listen: restart stack
            debug:
              msg: handler ran
      YAML

    status.exit_code.must_equal(0)
    output.must_include("RUNNING HANDLER [")
    output.must_include("handler ran")
  end

  it "runs for a failing filter in the name" do
    status, output = run_listen_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: Notify by topic
            command: echo hi
            changed_when: true
            notify: restart stack
        handlers:
          - name: "restart {{ 'notjson' | from_json }}"
            listen: restart stack
            debug:
              msg: handler ran
      YAML

    status.exit_code.must_equal(0)
    output.must_include("RUNNING HANDLER [")
    output.must_include("handler ran")
  end

  it "does not run for a notification that its listen: topic does not match" do
    status, output = run_listen_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: Notify another topic
            command: echo hi
            changed_when: true
            notify: other topic
        handlers:
          - name: "restart {{ 'x' | nosuchfilter }}"
            listen: restart stack
            debug:
              msg: handler ran
      YAML

    status.exit_code.must_equal(1)
    output.must_include("The requested handler 'other topic' was not found")
    output.wont_include("handler ran")
  end
end
