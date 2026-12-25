require "../minitest_helper"
require "file_utils"

# Issue #3296 leftover: the templated `port:` keyword was the one
# deferred keyword still rendering through its own unmemoized
# VarSubstitutor. build_vars_context asks for its value and the
# post-validation probe asks again for its error, so a side-effecting
# template ran twice (or more) per task. It now rides the per
# (task, keyword, expression, vars context) memo like check_mode/diff/
# ignore_errors/no_log/become, and a `{#`-only value is a template at
# parse time exactly as template_marker? treats it everywhere else.
private PORT_ROOT = File.expand_path("../..", __DIR__)
private PORT_BIN  = File.join(PORT_ROOT, "bin", "krikri-playbook")
private PORT_INV  = File.join(PORT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_port_playbook(yaml : String) : {Process::Status, String}
  playbook = File.tempname("keyword-port-render-once", ".yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(PORT_BIN, ["-i", PORT_INV, playbook], output: output, error: output)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "templated port: keyword renders once per task (issue #3296 leftover)" do
  it "evaluates a side-effecting port template exactly once" do
    # Whole-expression form: the typed-evaluation path.
    marker = PluginSpecHelper.tmp_path("port_side_effect")
    status, output = run_port_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: task with side-effecting port
            ansible.builtin.debug:
              msg: "hello"
            port: "{{ (lookup('pipe', 'echo ran >> #{marker}; echo 2999') | int) }}"
      YAML

    status.success?.must_equal(true, output)
    output.must_include(%("msg": "hello"))
    File.read_lines(marker).size.must_equal(1)
  ensure
    File.delete(marker) if marker && File.exists?(marker)
  end

  it "treats a comment-only port value as a template, not a literal" do
    # `{# ... #}` carries the template marker every other keyword gate
    # shares; at parse time it must not fall into the literal int
    # conversion (which would report the raw text as an invalid port).
    status, output = run_port_playbook(<<-YAML)
      - name: repro
        hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: task with comment-only port
            ansible.builtin.debug:
              msg: "hello"
            port: "{# just a comment #}2222"
      YAML

    status.success?.must_equal(true, output)
    output.must_include(%("msg": "hello"))
    output.wont_include("Invalid port")
  end
end
