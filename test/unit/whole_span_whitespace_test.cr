require "../minitest_helper"
require "../../src/krikri/variable_substitutor"
require "../../src/krikri/conditional_evaluator"

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_whitespace_playbook(pb : String) : {Process::Status, String, String}
  playbook = File.tempname("whole-span-whitespace", ".yml")
  File.write(playbook, pb)
  out_io = IO::Memory.new
  err_io = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: out_io, error: err_io)
  {status, out_io.to_s, err_io.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# GitHub issue #2272 (buluma.victoriametrics, round29938279): Ansible
# native-types a template only when its whole parsed AST is one output node,
# i.e. the string is exactly `{{ expr }}` and nothing else. Whitespace
# around the span is its own TemplateData node, so Environment.concat joins
# it and the value stays a str - `"{{ v }} "` renders "1.156.0 ", not
# 1.156.0. The role's own `victoriametrics_version2:
# "{{ ... | regex_search('[0-9.]+') }} "` printed "1.156.0" here and
# "1.156.0 " in ansible's debug output.
describe "Krikri::VarSubstitutor (whole_span_whitespace_test.cr)" do
  def subject_vars : Hash(String, JSON::Any)
    v = Hash(String, JSON::Any).new
    v["v"] = JSON::Any.new("1.156.0")
    v["n"] = JSON::Any.new(42_i64)
    v["list"] = JSON.parse(%(["a", "b"]))
    v
  end

  it "keeps a trailing-space-wrapped span's literal space" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    subst.substitute("{{ v }} ").must_equal("1.156.0 ")
  end

  it "keeps a leading-space-wrapped span's literal space" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    subst.substitute(" {{ v }}").must_equal(" 1.156.0")
  end

  it "keeps literal whitespace on both sides of the span" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    subst.substitute(" {{ v }} ").must_equal(" 1.156.0 ")
  end

  it "keeps a trailing newline after the span" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    subst.substitute("{{ v }}\n").must_equal("1.156.0\n")
  end

  it "renders a whitespace-wrapped container span as python repr text" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    # `msg: "{{ list }} "` is mixed text in ansible, so the container is
    # interpolated the way Jinja renders one inside literal text.
    subst.substitute("{{ list }} ", output: true).must_equal("['a', 'b'] ")
  end

  it "still native-types the exact whole span" do
    subst = Krikri::VarSubstitutor.new(vars: subject_vars, host_name: "h")
    # The exemption whitespace does NOT get: one bare `{{ }}` keeps the
    # expression's own value (a container here, a bare int inside a template).
    subst.substitute("{{ list }}").must_equal(%(["a","b"]))
    subst.substitute("{{ n }}").must_equal("42")
  end

  it "keeps the trailing space through a debug msg and a set_fact value" do
    status, out, err = run_whitespace_playbook(<<-YAML
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          victoriametrics_version2: "1.156.0"
        tasks:
          - name: Defined version
            ansible.builtin.debug:
              msg: "{{ victoriametrics_version2 }} "

          - name: Set fact trailing
            ansible.builtin.set_fact:
              out: "{{ victoriametrics_version2 }} "

          - name: Show fact
            ansible.builtin.debug:
              var: out
      YAML
    )
    assert status.success?, "playbook failed: #{err}"
    out.must_include(%("msg": "1.156.0 "))
    out.must_include(%("out": "1.156.0 "))
  end

  # The exemption a trailing NEWLINE does not get either, and the one shape
  # that made the difference between skipping and failing a task: Jinja's
  # lexer drops exactly one trailing newline before parsing, so a `|` block
  # scalar holding a single `{{ }}` is still one output node and keeps the
  # expression's own type. gwerlas.system writes its
  # `system_manage_storages` default that way; issue #2324 hit it through a
  # bare `when:` (strict conditional check) after issue #2317 hit the same
  # mechanism through a `set_fact` value.
  it "native-types a block-scalar whole span whose source ends in a newline" do
    v = Hash(String, JSON::Any).new
    v["parts"] = JSON.parse(%([]))
    v["flag"] = JSON::Any.new("{{\n  (\n    parts\n  ) | length > 0\n}}\n")
    Krikri::ConditionalEvaluator.evaluate("flag", v, strict: true).must_equal(false)
    Krikri::VariableSubstitutor::Rerender.whole_span_structured(v, v["flag"].as_s)
      .try(&.to_s).must_equal("false")
  end

  it "prints a block-scalar whole span as the value it holds, not the rendered text" do
    status, out, err = run_whitespace_playbook(<<-YAML
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          flag: |
            {{
              ([] + []) | length > 0
            }}
          names: |
            {{
              ['acl', 'apparmor']
            }}
        tasks:
          - name: Show flag
            ansible.builtin.debug:
              var: flag
          - name: Show names
            ansible.builtin.debug:
              var: names
      YAML
    )
    assert status.success?, "playbook failed: #{err}"
    out.must_include(%("flag": false))
    out.must_include(%("names": [\n        "acl",\n        "apparmor"\n    ]))
  end

  it "maps a zero-output-node block template to None but an empty span to \"\"" do
    Krikri::VariableSubstitutor::Rerender.rendered_value("{% if false %}x{% endif %}", "").raw.must_equal(nil)
    Krikri::VariableSubstitutor::Rerender.rendered_value("{# comment #}", "").raw.must_equal(nil)
    Krikri::VariableSubstitutor::Rerender.rendered_value("{{ '' }}", "").as_s.must_equal("")
  end

  # GitHub issue #3044 (andrewrothstein.stunnel): a whole-span block scalar
  # wrapped in Jinja whitespace-control markers (`{{- ... -}}`) must evaluate
  # the expression without the markers, while a `-` away from the delimiter
  # stays a unary minus (`{{ -n }}` is -5, not 5).
  it "extracts a whole-span expression without its adjacent trim markers" do
    Krikri::VarSubstitutor.whole_span_expression("{{- 42 -}}").must_equal("42")
    Krikri::VarSubstitutor.whole_span_expression("{{ 42 -}}").must_equal("42")
    Krikri::VarSubstitutor.whole_span_expression("{{- -n }}").must_equal("-n")
    Krikri::VarSubstitutor.whole_span_expression("{{ -n }}").must_equal("-n")
    Krikri::VarSubstitutor.whole_span_expression("{{ -n -}}").must_equal("-n")
  end

  it "evaluates trim-marked whole spans across templating, loops, when and assert" do
    status, out, err = run_whitespace_playbook(<<-YAML
      ---
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          a: 40
          b: 2
          l: [x, y]
          n: 5
        tasks:
          - name: Role-shaped block scalar
            ansible.builtin.set_fact:
              x: |-
                {{- a
                    + b -}}
          - name: Show value
            ansible.builtin.debug:
              var: x
          - name: Loop source
            ansible.builtin.debug:
              msg: "{{ item }}"
            loop: "{{- l -}}"
          - name: Conditional
            ansible.builtin.debug:
              msg: conditional
            when: "{{- a > b -}}"
          - name: Assertion
            ansible.builtin.assert:
              that: "{{- l | length == 2 -}}"
          - name: Unary minus
            ansible.builtin.debug:
              msg: "{{ -n }}"
      YAML
    )
    assert status.success?, "playbook failed: #{err}"
    out.must_include(%("x": 42))
    out.must_include("(item=x)")
    out.must_include("(item=y)")
    out.must_include(%("msg": "conditional"))
    out.must_include(%("msg": "All assertions passed"))
    out.must_include(%("msg": -5))
  end
end
