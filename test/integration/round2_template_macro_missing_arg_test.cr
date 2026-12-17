require "../minitest_helper"

# Round 2 gap WS-032: krikri-jinja validates a macro's required parameters
# and raises TemplateError "parameter 'b' was not provided" when a call omits
# one. Ansible lets that render failure unwind through the calling task (with
# the template FILE as the innermost cause's Origin), both when the template
# is rendered through lookup('template') and through the template module.
# Previously lookup('template') degraded the failure to its lenient render
# fallback (the raw template text / nil) and the template module printed the
# generic "Failed to render template: line N: ..." wording.
private TEMPLATE_MACRO_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private TEMPLATE_MACRO_BINARY       = File.join(TEMPLATE_MACRO_PROJECT_ROOT, "bin", "krikri-playbook")
private TEMPLATE_MACRO_INVENTORY    = File.join(TEMPLATE_MACRO_PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_template_macro_playbook(playbook : String) : {Process::Status, String}
  output = IO::Memory.new
  status = Process.run(TEMPLATE_MACRO_BINARY, ["-i", TEMPLATE_MACRO_INVENTORY, playbook], output: output, error: output)
  {status, output.to_s}
end

describe "a macro called without a required parameter (round 2 WS-032)" do
  it "fails lookup('template') through arg finalization with the template file Origin" do
    src = File.tempname("macro-missing-arg-lookup", ".j2")
    playbook = File.tempname("macro-missing-arg-lookup", ".yml")
    File.write(src, "{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1) }}")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: lookup macro
            ansible.builtin.debug:
              msg: "{{ lookup('template', '#{src}') }}"
      YAML

    status, text = run_template_macro_playbook(playbook)

    status.success?.must_equal(false, text)
    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': parameter 'b' was not provided")
    text.must_include("Task failed.\nOrigin: #{playbook}:")
    text.must_include("<<< caused by >>>\n\nFinalization of task args for 'ansible.builtin.debug' failed.\nOrigin: #{playbook}:")
    text.must_include("<<< caused by >>>\n\nError while resolving value for 'msg'.\nOrigin: #{playbook}:")
    text.must_include("<<< caused by >>>\n\nparameter 'b' was not provided\nOrigin: #{src}")
    text.must_include(%("msg": "Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': parameter 'b' was not provided"))
    text.wont_include("Failed to render template")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
  end

  it "fails lookup('template') inside a template module with the looked-up file Origin" do
    inner = File.tempname("macro-missing-arg-inner", ".j2")
    outer = File.tempname("macro-missing-arg-outer", ".j2")
    dest = File.tempname("macro-missing-arg-nested", ".out")
    playbook = File.tempname("macro-missing-arg-nested", ".yml")
    File.write(inner, "{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1) }}")
    File.write(outer, "{{ lookup('template', '#{inner}') }}\n")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: render outer
            ansible.builtin.template:
              src: #{outer}
              dest: #{dest}
      YAML

    status, text = run_template_macro_playbook(playbook)

    status.success?.must_equal(false, text)
    text.must_include("[ERROR]: Task failed: parameter 'b' was not provided")
    text.must_include("Task failed.\nOrigin: #{playbook}:")
    text.must_include("<<< caused by >>>\n\nparameter 'b' was not provided\nOrigin: #{inner}")
    text.must_include(%("msg": "Task failed: parameter 'b' was not provided"))
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(outer) if outer && File.exists?(outer)
    File.delete(inner) if inner && File.exists?(inner)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails the template module with the bare message and the template file Origin" do
    src = File.tempname("macro-missing-arg-template", ".j2")
    dest = File.tempname("macro-missing-arg-template", ".out")
    playbook = File.tempname("macro-missing-arg-template", ".yml")
    File.write(src, "{% macro m(a, b) %}{{ a }}{{ b }}{% endmacro %}{{ m(1) }}")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: render macro
            ansible.builtin.template:
              src: #{src}
              dest: #{dest}
      YAML

    status, text = run_template_macro_playbook(playbook)

    status.success?.must_equal(false, text)
    text.must_include("[ERROR]: Task failed: parameter 'b' was not provided")
    text.must_include("Task failed.\nOrigin: #{playbook}:")
    text.must_include("<<< caused by >>>\n\nparameter 'b' was not provided\nOrigin: #{src}")
    text.must_include(%("msg": "Task failed: parameter 'b' was not provided"))
    text.wont_include("Failed to render template")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end
end
