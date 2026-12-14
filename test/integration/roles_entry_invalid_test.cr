require "../minitest_helper"
require "file_utils"

# A `roles:` entry that is neither a string nor a mapping is
# RoleInclude.load's "Invalid role definition." refusal, and a mapping with
# no usable name is RoleDefinition._load_role_name's "role definitions must
# contain a role name" - both abort the whole run before any play banner
# (issue #2839). The numeric shape is pinned byte-for-byte by the divergence
# corpus case 2839-invalid-role-definition; this file covers the shapes that
# case's single transcript cannot reach, because real refuses the playbook at
# the first bad entry it meets.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(__DIR__, "..", "fixtures", "inventory-explicit-localhost.ini")

# Writes one play whose `roles:` line is *entry*, runs the binary over it,
# and returns the combined output plus its status. The playbook path is
# returned too: real's Origin block names it.
private def run_roles_entry(entry : String) : {String, Int32, String}
  dir = PluginSpecHelper.tmp_path("roles-entry-invalid-#{Random::Secure.hex(4)}")
  Dir.mkdir_p(dir)
  playbook = File.join(dir, "pb.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      gather_facts: false
      roles: [#{entry}]
    YAML
  output = `cd #{dir} && #{BINARY} -i #{INVENTORY} pb.yml 2>&1`
  {output, $?.exit_code, playbook}
end

describe "roles: entry shapes real refuses as role definitions" do
  it "refuses a bool entry with real's untagged <unknown> origin and Python repr" do
    # Real 2.21.6 (live-verified): a bool rides no _AnsibleTagged class, so
    # the refusal has no source position and renders Origin: <unknown> plus
    # the value's repr instead of an excerpt.
    output, exit_code, _playbook = run_roles_entry("true")

    output.must_include("[ERROR]: Invalid role definition.\nOrigin: <unknown>\n\nTrue\n")
    output.wont_include("Failed to parse play")
    output.wont_include("No valid plays found")
    exit_code.must_equal(4)
  end

  it "refuses a list entry at its value token" do
    output, exit_code, playbook = run_roles_entry("[a, b]")

    output.must_include("[ERROR]: Invalid role definition.")
    output.must_include("Origin: #{playbook}:3:11")
    output.must_include("^ column 11")
    output.wont_include("Failed to parse play")
    exit_code.must_equal(4)
  end

  it "refuses a null entry with the bare [ERROR] line and no Origin block" do
    # Real passes obj=None to the parser error, whose SourceContext is
    # None, so the block is the message line alone (live-verified 2.21.6).
    output, exit_code, _playbook = run_roles_entry("~")

    output.strip.must_equal("[ERROR]: Invalid role definition.")
    exit_code.must_equal(4)
  end

  it "refuses a mapping with no role name at rc=1, not as a parser error" do
    output, exit_code, playbook = run_roles_entry("{foo: bar}")

    output.must_include("[ERROR]: role definitions must contain a role name")
    output.must_include("Origin: #{playbook}:3:11")
    output.wont_include("Failed to parse play")
    output.wont_include("No valid plays found")
    exit_code.must_equal(1)
  end

  it "still loads a string entry" do
    dir = PluginSpecHelper.tmp_path("roles-entry-string-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(File.join(dir, "roles", "ok", "tasks"))
    File.write(File.join(dir, "roles", "ok", "tasks", "main.yml"), "- debug: msg=ok\n")
    File.write(File.join(dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        roles: [ok]
      YAML
    output = `cd #{dir} && #{BINARY} -i #{INVENTORY} pb.yml 2>&1`
    exit_code = $?.exit_code

    output.must_include("TASK [ok : debug]")
    output.must_include("\"msg\": \"ok\"")
    exit_code.must_equal(0)
  end
end
