require "file_utils"
require "../minitest_helper"

# A template's leading `#jinja2:` directive line goes through Ansible's
# ast.literal_eval + TemplateOverrides dataclass type validation, so a
# QUOTED string where a bool is required fails the task outright:
#
#   [ERROR]: Task failed: Syntax error in template:
#   TemplateOverrides.trim_blocks must be <class 'bool'> instead of
#   <class 'str'>
#   ...
#   <<< caused by >>>
#   Syntax error in template: <same>
#   Origin: <the template file>
#
# found via apolloclark.packetbeat's packetbeat-6.6.yml (round 1500121),
# whose `#jinja2: trim_blocks: "true", lstrip_blocks: "true"` header made
# ansible-playbook fail while this engine coerced the string leniently
# and passed.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_directive_source(source : String)
  src = File.tempname("directive-src", ".j2")
  dest = File.tempname("directive-dest")
  playbook = File.tempname("directive", ".yml")
  File.write(src, source)
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        greeting: hi
        x: XVAL
      tasks:
        - name: Copy config file
          ansible.builtin.template:
            src: #{src}
            dest: #{dest}
    YAML

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
  dest_content = File.exists?(dest) ? File.read(dest) : ""
  {status, output.to_s, dest_content}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(src) if src && File.exists?(src)
  File.delete(dest) if dest && File.exists?(dest)
end

private def run_directive_playbook(header_line : String)
  status, output, _ = run_directive_source("#{header_line}\nhello {{ greeting }}\n")
  {status, output}
end

describe "template #jinja2: directive value validation" do
  it "fails a quoted bool with TemplateOverrides' own type error and the template-file Origin" do
    status, output = run_directive_playbook(%(#jinja2: trim_blocks: "true"))

    status.exit_code.must_equal(2)
    error_text = "Syntax error in template: TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>"
    output.must_include("[ERROR]: Task failed: #{error_text}")
    output.must_include("<<< caused by >>>")
    output.must_include("#{error_text}\nOrigin: ")
    output.must_include("\"msg\": \"Task failed: #{error_text}\"")
    output.wont_include("Unhandled exception")
  end

  it "reports a non-string wrong-typed value with its own Python type name" do
    status, output = run_directive_playbook("#jinja2: trim_blocks: 1")

    status.exit_code.must_equal(2)
    output.must_include("TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'int'>")
  end

  it "reports non-decimal and underscore integer literals as int" do
    ["0x1", "0o1", "0b1", "1_000"].each do |literal|
      status, output = run_directive_playbook("#jinja2: trim_blocks: #{literal}")

      status.exit_code.must_equal(2)
      output.must_include("TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'int'>")
    end
  end

  it "names trim_blocks before lstrip_blocks whatever order the header lists them in" do
    status, output = run_directive_playbook(%(#jinja2: lstrip_blocks: "false", trim_blocks: "true"))

    status.exit_code.must_equal(2)
    output.must_include("TemplateOverrides.trim_blocks must be <class 'bool'> instead of <class 'str'>")
    output.wont_include("lstrip_blocks")
  end

  it "fails an unparseable value before any type check, whatever pair precedes it" do
    status, output = run_directive_playbook(%(#jinja2: trim_blocks: "true", lstrip_blocks: true))

    status.exit_code.must_equal(2)
    output.must_include("Syntax error in template: malformed node or string on line 1: <ast.Name object at 0x")
    output.wont_include("TemplateOverrides")
  end

  it "reports invalid Python syntax like ast.literal_eval's SyntaxError" do
    status, output = run_directive_playbook("#jinja2: trim_blocks: True+")

    status.exit_code.must_equal(2)
    output.must_include("Syntax error in template: invalid syntax (<unknown>, line 1)")
    output.wont_include("malformed node or string")
  end

  it "still accepts a real Python bool literal" do
    status, output = run_directive_playbook("#jinja2: trim_blocks: True")

    status.exit_code.must_equal(0)
    output.wont_include("TemplateOverrides")
  end

  it "applies delimiter overrides from the header" do
    status, output, dest = run_directive_source(%(#jinja2:variable_start_string:"[%",variable_end_string:"%]"\n[% x %]\n))

    status.exit_code.must_equal(0)
    output.wont_include("TemplateOverrides")
    dest.must_equal("XVAL\n")
  end

  it "applies line_statement_prefix and line_comment_prefix from the header" do
    status, output, dest = run_directive_source(
      "#jinja2:line_statement_prefix:\"#\",line_comment_prefix:\"##\"\n" \
      "# for i in [1,2]\nitem {{ i }} ## ignored\n# endfor\n")

    status.exit_code.must_equal(0)
    output.wont_include("TemplateOverrides")
    dest.must_equal("item 1\nitem 2\n")
  end

  it "fails an unknown override key" do
    status, output = run_directive_playbook("#jinja2: bogus: 1")

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: Invalid '#jinja2:' override key 'bogus'.")
  end

  it "fails a header with no trailing newline" do
    status, output, _ = run_directive_source("#jinja2: trim_blocks: True")

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: Missing newline after '#jinja2:' override.")
  end

  it "fails an empty override pair" do
    status, output = run_directive_playbook("#jinja2: trim_blocks: True, ")

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: Empty '#jinja2:' override pair not allowed.")
  end

  it "fails an override pair missing its separator" do
    status, output = run_directive_playbook("#jinja2: trim_blocks")

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: Missing key-value separator `:` in '#jinja2:' override pair ' trim_blocks'.")
  end

  it "fails a wrong-typed string override" do
    status, output = run_directive_playbook("#jinja2: variable_start_string: 1")

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: TemplateOverrides.variable_start_string must be <class 'str'> instead of <class 'int'>")
  end

  it "fails an invalid newline_sequence override" do
    status, output = run_directive_playbook(%(#jinja2: newline_sequence: "x"))

    status.exit_code.must_equal(2)
    output.must_include("Task failed: Syntax error in template: TemplateOverrides.newline_sequence must be one of ('\\n', '\\r\\n', '\\r') instead of 'x'")
  end
end
