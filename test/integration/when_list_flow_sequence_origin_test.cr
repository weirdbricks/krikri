require "../minitest_helper"
require "file_utils"

# A FLOW-style `when:` list (`when: ["nope", false]`) is a single YAML
# node, but real ansible-core 2.21.6 labels the failing clause with that
# ITEM's own token - exactly as it does for the block list form - while
# krikri pinned the Origin at the sequence's `[` (issue #2901). The
# clause's text is matched the same way the block list's item lines are:
# quote pairing, node properties and folded line breaks included.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-localhost-local.ini")

private def run_flow_when_playbook(name : String, yaml : String)
  root = PluginSpecHelper.tmp_path(name)
  FileUtils.mkdir_p(root)
  playbook = File.join(root, "pb.yml")
  File.write(playbook, yaml)
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, input: IO::Memory.new)
  {status, output.to_s, playbook, root}
end

describe "when: flow-sequence clause Origin" do
  it "labels the failing item of an inline when: list" do
    status, text, playbook, root = run_flow_when_playbook("when-flow-list", <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - debug: msg="ran"
            when: ["nope", false]
      YAML

    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: 'nope' is undefined")
    text.must_include("Task failed.\nOrigin: #{playbook}:5:7")
    # column 14 = the failing item's own opening quote, not the `[` at 13
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional: 'nope' is undefined\nOrigin: #{playbook}:6:14")
    text.must_include("6       when: [\"nope\", false]\n               ^ column 14")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "labels a failing item on a later line of a wrapped flow: list" do
    status, text, playbook, root = run_flow_when_playbook("when-flow-list-wrapped", <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - debug: msg="ran"
            when: ["wrapped_nope",
                   false]
      YAML

    status.success?.must_equal(false)
    text.must_include("Origin: #{playbook}:6:14")
    text.must_include("^ column 14")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end

  it "labels the failing item of an assert that: flow list" do
    status, text, playbook, root = run_flow_when_playbook("that-flow-list", <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - assert:
              that: ["that_nope", true]
      YAML

    status.success?.must_equal(false)
    text.must_include("<<< caused by >>>\n\nError while evaluating conditional: 'that_nope' is undefined\nOrigin: #{playbook}:6:16")
    text.must_include("^ column 16")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end
end
