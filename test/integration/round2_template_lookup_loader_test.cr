require "../minitest_helper"
require "file_utils"

# Round 2 gap WS-038/040/042/043/045/046: lookup('template') renders its
# file through krikri-jinja's shared default engine, which has no loader,
# so {% include %}/{% extends %}/{% import %} in the looked-up .j2
# degraded to an empty result. The lookup route now builds ansible's
# template search path (looked-up file's directory first, then each
# ansible_search_path entry's templates/ and root).
private def round2_run_template_lookup(files : Hash(String, String), lookup_name : String,
                                       task_vars : Hash(String, String) = {} of String => String) : {Bool, String}
  dir = PluginSpecHelper.tmp_path("round2-tpl-lookup-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  files.each { |name, content| File.write(File.join(dir, name), content) }
  lines = [
    "- hosts: localhost",
    "  connection: local",
    "  gather_facts: false",
    "  tasks:",
    "    - name: render",
  ]
  unless task_vars.empty?
    lines << "      vars:"
    task_vars.each { |key, value| lines << "        #{key}: \"#{value}\"" }
  end
  lines << "      ansible.builtin.debug:"
  lines << "        msg: \"{{ lookup('template', '#{lookup_name}') }}\""
  playbook = File.join(dir, "play.yml")
  File.write(playbook, lines.join("\n") + "\n")
  binary = File.join(File.expand_path("../..", __DIR__), "bin", "krikri-playbook")
  output = IO::Memory.new
  status = Process.run(binary, ["-i", "localhost,", playbook], output: output, error: output, chdir: dir)
  {status.success?, output.to_s}
end

describe "lookup('template') search-path loader (round 2)" do
  it "renders a template that includes a sibling partial with caller context" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "A{% include 'part.j2' %}B",
      "part.j2" => "({{ v }})",
    }, "main.j2", {"v" => "7"})
    ok.must_equal(true, output)
    output.must_include(%("msg": "A(7)B"))
  end

  it "renders an include with whitespace trim markers around it" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "A {%- include 'part.j2' -%} B",
      "part.j2" => "X\n",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%("msg": "AXB"))
  end

  it "renders extends with block override and super()" do
    ok, output = round2_run_template_lookup({
      "child.j2" => "{% extends 'base.j2' %}{% block body %}C{{ super() }}{% endblock %}",
      "base.j2"  => "[{% block body %}base{% endblock %}]",
    }, "child.j2")
    ok.must_equal(true, output)
    output.must_include(%("msg": "[Cbase]"))
  end

  it "renders import and from-import macros from a sibling template" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% import 'lib.j2' as lib %}{% from 'lib.j2' import greet as g %}{{ lib.greet('bob') }}:{{ g('ann') }}",
      "lib.j2"  => "{% macro greet(n) %}hi {{ n }}{% endmacro %}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%("msg": "hi bob:hi ann"))
  end
end

describe "lookup('template') native container typing" do
  it "returns a set-tag list as a native list, not its text" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% set x = [1, 2] %}{{ x }}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%(    "msg": [\n        1,\n        2\n    ]))
  end

  it "returns a set-tag dict as a native mapping" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% set x = {'a': 1} %}{{ x }}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%(    "msg": {\n        "a": 1\n    }))
  end

  it "returns a set-tag tuple as a native list" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% set x = (1, 2) %}{{ x }}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%(    "msg": [\n        1,\n        2\n    ]))
  end

  it "returns a set-tag string list as a native list" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% set x = ['a', 'b'] %}{{ x }}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%(    "msg": [\n        "a",\n        "b"\n    ]))
  end

  it "stores the single output chunk of a set block natively" do
    ok, output = round2_run_template_lookup({
      "main.j2" => "{% set x %}{{ [1, 2] }}{% endset %}{{ x is string }}:{{ x | length }}",
    }, "main.j2")
    ok.must_equal(true, output)
    output.must_include(%(    "msg": "False:2"))
  end
end
