require "../minitest_helper"

# Issue #3496: a templated notify: that fails to render fails its task
# the way real does (post-validation, before the module runs), with the
# keyword chain real prints, instead of falling back to the raw text and
# reporting "handler not found". Runs the compiled binary, since the
# failure is the task's own result and its display.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_notify_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("notify-template-failure", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "notify: that fails to render (#3496)" do
  it "fails the task on an undefined name in a plain string notify:, without a handler lookup" do
    status, output = run_notify_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          service_name: web
        tasks:
          - name: write the config
            command: "true"
            changed_when: true
            notify: "restart {{ service_nmae }}"
          - debug:
              msg: AFTER
        handlers:
          - name: "restart web"
            debug:
              msg: "HANDLER RAN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Error processing keyword 'notify': 'service_nmae' is undefined")
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Error processing keyword 'notify': 'service_nmae' is undefined\"}")
    output.wont_include("was not found")
    output.wont_include("HANDLER RAN")
    output.wont_include("AFTER")
  end

  it "names a filter's syntax error on the failing element of a notify: list, with the element's own Origin" do
    status, output = run_notify_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: write the config
            command: "true"
            changed_when: true
            notify: ["restart web", "restart {{ 'web' | nosuchfilter }}"]
          - debug:
              msg: AFTER
        handlers:
          - name: "restart web"
            debug:
              msg: "HANDLER RAN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Error processing keyword 'notify': Syntax error in template: No filter named 'nosuchfilter'.")
    output.must_include("Error processing keyword 'notify'.\nOrigin: ")
    output.must_include("Syntax error in template: No filter named 'nosuchfilter'.\nOrigin: ")
    output.wont_include("was not found")
    output.wont_include("HANDLER RAN")
  end

  it "fails the task when a whole-template notify: list has an undefined element" do
    status, output = run_notify_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        tasks:
          - name: write the config
            command: "true"
            changed_when: true
            notify: "{{ ['restart web', restart_target] }}"
        handlers:
          - name: "restart web"
            debug:
              msg: "HANDLER RAN"
      YAML

    status.exit_code.must_equal(2)
    output.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Error processing keyword 'notify': 'restart_target' is undefined\"}")
    output.wont_include("was not found")
    output.wont_include("HANDLER RAN")
  end

  it "still notifies every element of a notify: template that renders a list" do
    status, output = run_notify_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        gather_facts: false
        vars:
          names: ["restart web", "restart db"]
        tasks:
          - name: write the config
            command: "true"
            changed_when: true
            notify: "{{ names }}"
        handlers:
          - name: "restart web"
            debug:
              msg: "web ran"
          - name: "restart db"
            debug:
              msg: "db ran"
      YAML

    status.exit_code.must_equal(0)
    output.must_include("web ran")
    output.must_include("db ran")
  end
end
