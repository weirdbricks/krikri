require "../minitest_helper"

# A variable whose own value is a template (`indicator: "{{
# indicator_map[dist][major] | default(indicator_map['default']) }}"`) is
# re-rendered where a template file reads it: ansible-core templates a
# variable's value at its point of USE. The name-collection walk that decides
# which names to prepare asked the frame gate whether a `{% for %}` body was
# entered, and that gate answers "never" while it is unarmed - which it is
# during collection - so a name read ONLY inside a loop body stayed raw and its
# `{{ ... }}` source was written into the rendered file. robertdebock.dns's
# "Add zones to configuration" is the real case: its named.conf.j2 reads
# `dns_primary_indicator` inside the zone loop, and the leaked source made
# named-checkconf reject the candidate ("expected unquoted string near '{'",
# issue #2456).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private COMPUTED_VAR_PLAY_HEADER = [
  "- hosts: localhost",
  "  connection: local",
  "  gather_facts: false",
  "  vars:",
  "    dist: Rocky",
  "    major: '9'",
  "    indicator_map:",
  "      default: primary",
  "      RedHat:",
  "        '8': master",
  "      Rocky:",
  "        '8': master",
  "    indicator: \"{{ indicator_map[dist][major] | default(indicator_map['default']) }}\"",
  "  tasks:",
]

# Renders *template_body* through a template: task and returns what the file
# ended up holding, plus the run's console output for a failure report.
private def render_template(template_body : String) : {String, String}
  src = PluginSpecHelper.tmp_path("loop-computed-var-#{Random::Secure.hex(4)}.j2")
  dest = PluginSpecHelper.tmp_path("loop-computed-var-#{Random::Secure.hex(4)}.conf")
  File.write(src, template_body)
  playbook = PluginSpecHelper.tmp_path("loop-computed-var-#{Random::Secure.hex(4)}.yml")
  File.write(playbook, (COMPUTED_VAR_PLAY_HEADER + [
    "    - name: Add zones to configuration",
    "      ansible.builtin.template:",
    "        src: #{src}",
    "        dest: #{dest}",
  ]).join("\n") + "\n")

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, input: IO::Memory.new)
  status.success?.must_equal(true, output.to_s)
  rendered = File.read(dest)
  {rendered, output.to_s}
ensure
  {src, dest, playbook}.each { |path| File.delete(path) if path && File.exists?(path) }
end

describe "template file reading a computed variable" do
  it "re-renders the variable's own template for a read inside a {% for %} body" do
    rendered, output = render_template(
      "{% for zone in ['localhost'] %}\nzone \"{{ zone }}\" {\n  type {{ indicator }};\n};\n{% endfor %}\n"
    )
    rendered.must_include("  type primary;\n", output)
    rendered.includes?("{{").must_equal(false, rendered)
  end

  it "re-renders it for a read inside an {% if %} branch nested in the loop" do
    rendered, output = render_template(
      "{% for zone in ['localhost'] %}\n{% if zone == 'localhost' %}\n  type {{ indicator }};\n{% endif %}\n{% endfor %}\n"
    )
    rendered.must_include("  type primary;\n", output)
    rendered.includes?("{{").must_equal(false, rendered)
  end
end
