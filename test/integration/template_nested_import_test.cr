require "../minitest_helper"
require "file_utils"

# krikri-jinja collects an imported template's module exports from its own
# top-level `{% macro %}`/`{% set %}` nodes only, so an `{% import %}` written
# on that template's own top line never bound: aalaesar.manage-bind's
# named.conf.options.j2 imports clauses.j2, whose macros call
# `macro_statements.version(...)` on the statements.j2 clauses.j2 imports, and
# the task died with "'macro_statements' is undefined" where real ansible-core
# rendered it (issue #2501, round 29947320). TemplateSearchPathLoader now
# appends the alias bindings for those imports to every file it serves.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def render_nested_import(files : Hash(String, String)) : {Bool, String, String?}
  dir = PluginSpecHelper.tmp_path("nested-import-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  files.each { |name, text| File.write(File.join(dir, name), text) }
  dest = File.join(dir, "rendered.out")
  playbook = File.join(dir, "play.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: render
          ansible.builtin.template:
            src: #{File.join(dir, "main.j2")}
            dest: #{dest}
    YAML

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", "localhost,", playbook], output: output, error: output, chdir: dir)
  rendered = File.exists?(dest) ? File.read(dest) : nil
  {status.success?, output.to_s, rendered}
end

describe "template:'s {% import %} inside an imported template" do
  it "binds the alias so the imported macro reaches the template it imports" do
    success, output, rendered = render_nested_import({
      "main.j2" => "{% import 'mid.j2' as mid %}\nX{{ mid.hello() }}X\n",
      "mid.j2"  => "{% import 'leaf.j2' as leaf %}\n{% macro hello() %}H{{ leaf.word() }}{% endmacro %}\n",
      "leaf.j2" => "{% macro word() %}W{% endmacro %}\n",
    })
    success.must_equal(true, output)
    rendered.must_equal("XHWX\n")
  end

  it "binds a from-import alias the same way" do
    success, output, rendered = render_nested_import({
      "main.j2" => "{% import 'mid.j2' as mid %}\n{{ mid.hello() }}\n",
      "mid.j2"  => "{% from 'leaf.j2' import word %}\n{% macro hello() %}H{{ word() }}{% endmacro %}\n",
      "leaf.j2" => "{% macro word() %}W{% endmacro %}\n",
    })
    success.must_equal(true, output)
    rendered.must_equal("HW\n")
  end
end
