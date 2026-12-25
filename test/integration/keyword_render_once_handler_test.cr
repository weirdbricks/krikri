require "../minitest_helper"
require "file_utils"

# Issue #3296 leftover: the keyword render memo keyed on the vars hash's
# object_id missed handler resolves reached through a freshly rebuilt
# vars context (handler execution vs HandlerRunner's display/stats
# resolvers), so a side-effecting handler keyword ran more than once.
private HANDLER_ROOT = File.expand_path("../..", __DIR__)
private HANDLER_BIN  = File.join(HANDLER_ROOT, "bin", "krikri-playbook")
private HANDLER_INV  = File.join(HANDLER_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_handler_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("keyword-handler-render-once", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(HANDLER_BIN, ["-i", HANDLER_INV, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "handler keyword renders once per task (issue #3296 leftover)" do
  it "evaluates a side-effecting handler no_log template exactly once" do
    marker = PluginSpecHelper.tmp_path("handler_no_log_side_effect")
    status, output = run_handler_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: notify
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: h
        handlers:
          - name: h
            ansible.builtin.debug:
              msg: handler
            no_log: "{{ (lookup('pipe', 'echo ran >> #{marker}; echo false') | bool) }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include("handler")
    File.read_lines(marker).size.must_equal(1)
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end

  it "evaluates a side-effecting handler ignore_errors template exactly once" do
    marker = PluginSpecHelper.tmp_path("handler_ignore_errors_side_effect")
    status, output = run_handler_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: notify
            ansible.builtin.debug:
              msg: hi
            changed_when: true
            notify: h
        handlers:
          - name: h
            ansible.builtin.debug:
              msg: handler
            ignore_errors: "{{ (lookup('pipe', 'echo ran >> #{marker}; echo false') | bool) }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include("handler")
    File.read_lines(marker).size.must_equal(1)
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end
end
