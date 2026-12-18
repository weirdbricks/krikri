require "../minitest_helper"
require "file_utils"

# A block's own scalar `when:` is inherited by EVERY task under
# block:/rescue:/always:, so real ansible-core 2.19's two-level [ERROR]
# chain still prints when the block's FIRST child fails that inherited
# conditional - with the "caused by" Origin pinned at the BLOCK's when:
# VALUE token, not at the child's own file where no `when:` exists (issue
# #570). The run-time merge alone (inherit_when_condition) couldn't
# produce it: the parser must hand the executor the block's when: token
# position the same way the static-import path does.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "when: block-inherited conditional failure chain" do
  it "prints real's chain with the block's when: token Origin" do
    root = PluginSpecHelper.tmp_path("block-when-chain")
    playbook = File.join(root, "pb.yml")
    FileUtils.mkdir_p(root)
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - name: block conditional
            block:
              - name: first inner task
                debug:
                  msg: hi
              - name: second inner task
                debug:
                  msg: there
            when: ansible_network_os == 'nxos'
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: 'ansible_network_os' is undefined")
    # first link: the failing child's own mapping - real labels the fatal
    # line with the child's `- name:` token (column 11 = right after
    # `        - `)
    text.must_include("Task failed.\nOrigin: #{playbook}:8:11\n\n6     - name: block conditional\n7       block:\n8         - name: first inner task\n            ^ column 11")
    # second link: the BLOCK's when: VALUE token (column 13 = right after
    # `      when: `), not the child's file where no `when:` sits
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional: 'ansible_network_os' is undefined\nOrigin: #{playbook}:14:13\n\n12           debug:\n13             msg: there\n14       when: ansible_network_os == 'nxos'\n               ^ column 13")
    text.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: A 'when' expression failed: Error while evaluating conditional: 'ansible_network_os' is undefined\"}")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end

  # Issue #577 (mrlesmithjr.mariadb_galera_cluster): a when: reading a var whose
  # OWN value does a NON-empty dict-subscript miss (`groups[<no such
  # group>]`) gets the same three-record chain real 2.19.11 already
  # prints for the empty-key miss - with the third stanza's Origin at the
  # defining var's value token, here the play-var line in the playbook
  # (live-verified 2.19.11).
  it "chains the defining var's Origin for a non-empty dict miss inside a when-read var" do
    root = PluginSpecHelper.tmp_path("block-when-chain-577")
    playbook = File.join(root, "pb.yml")
    FileUtils.mkdir_p(root)
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          galera_cluster_nodes_group: "galera-cluster-nodes"
          galera_mysql_first_node: "{{ groups[galera_cluster_nodes_group][0] }}"
        tasks:
          - name: first node wait
            debug:
              msg: hi
            when: inventory_hostname == galera_mysql_first_node
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: object of type 'dict' has no attribute 'galera-cluster-nodes'")
    text.scan("<<< caused by >>>").size.must_equal(2)
    # third stanza: the defining var's value line carries the Origin
    # (line 7 is the `galera_mysql_first_node:` play-var line)
    text.must_include("Origin: #{playbook}:7:")
    text.must_include("galera_mysql_first_node: \"{{ groups[galera_cluster_nodes_group][0] }}\"")
  ensure
    FileUtils.rm_rf(root) if root
  end

  # Issue #2350 (mrlesmithjr.mariadb_galera_cluster): that third-record
  # chain's SHORTENED middle link keeps 2.21's clause label - real prints
  # "A 'when' expression failed: Error while evaluating conditional."
  # before the bare attribute cause (live-verified vs 2.21.6), where
  # krikri printed the bare sentence alone.
  it "labels the shortened middle link with the failing clause" do
    root = PluginSpecHelper.tmp_path("block-when-chain-2350")
    playbook = File.join(root, "pb.yml")
    FileUtils.mkdir_p(root)
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        connection: local
        vars:
          galera_cluster_nodes_group: "galera-cluster-nodes"
          galera_mysql_first_node: "{{ groups[galera_cluster_nodes_group][0] }}"
        tasks:
          - name: first node wait
            debug:
              msg: hi
            when: inventory_hostname == galera_mysql_first_node
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional.\nOrigin: #{playbook}:12:13")
    text.wont_include("<<< caused by >>>\n\nError while evaluating conditional.")
    text.must_include("<<< caused by >>>\n\nobject of type 'dict' has no attribute 'galera-cluster-nodes'\nOrigin: #{playbook}:7:30")
    text.scan("<<< caused by >>>").size.must_equal(2)
  ensure
    FileUtils.rm_rf(root) if root
  end

  # Issue #996 (serlophug.ceph-config): a block's when: in LIST form is
  # still inherited by its children, and a child failing one of those
  # clauses gets the same two-level chain - but with the "caused by"
  # Origin pinned on the FAILING CLAUSE's own item line, not on the
  # block's `when:` key (live-verified 2.21.6: the list item's value
  # token, tasks/main.yml:57:7 for the role's `- not containerized_
  # deployment|bool`). A looped child prints the chain once, before its
  # per-item failed lines.
  it "pins a list-form block when: clause failure on the clause's own item line" do
    root = PluginSpecHelper.tmp_path("block-when-list-chain")
    playbook = File.join(root, "pb.yml")
    FileUtils.mkdir_p(root)
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: false
        connection: local
        tasks:
          - block:
              - name: inner task
                debug:
                  msg: hi
                with_items:
                  - a
                  - b
            when:
              - not containerized_deployment|bool
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: 'containerized_deployment' is undefined")
    # first link: the failing child's own `- name:` token
    text.must_include("Task failed.\nOrigin: #{playbook}:7:11\n\n5   tasks:\n6     - block:\n7         - name: inner task\n            ^ column 11")
    # second link: the list item carrying the failing clause (column 11 =
    # right after `        - `), NOT the block's `when:` key line
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional: 'containerized_deployment' is undefined\nOrigin: #{playbook}:14:11\n\n12             - b\n13       when:\n14         - not containerized_deployment|bool\n             ^ column 11")
    # the chain prints once for the whole loop, before both item lines
    text.scan("<<< caused by >>>").size.must_equal(1)
    text.scan("failed: [localhost] (item=").size.must_equal(2)
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end

  # Issue #3023 (laniakea.galaxy_interactive_tools): a when: reading a var
  # whose value subscripts a literal dict with a FACT
  # (`ansible_facts.os_family`) must still reproduce the dict-miss message
  # in the third chain record; without the host's facts the re-render fails
  # on an undefined name instead and the record is dropped.
  it "chains the defining var's Origin for a fact-backed dict miss" do
    root = PluginSpecHelper.tmp_path("block-when-chain-3023")
    playbook = File.join(root, "pb.yml")
    FileUtils.mkdir_p(root)
    File.write(playbook, <<-YAML)
      ---
      - hosts: localhost
        gather_facts: true
        connection: local
        vars:
          gie_proxy_install: true
          gie_proxy_setup_libpq: |-
            {{
                {
                  'RedHat': true,
                  'Other': false,
                }[ansible_facts.os_family | default('Other')]
            }} and gie_proxy_install
        tasks:
          - name: Install `libpq` and build tools
            debug:
              msg: hi
            when: gie_proxy_setup_libpq
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: object of type 'dict' has no attribute 'Debian'")
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional.\nOrigin: #{playbook}:18:13")
    text.must_include("<<< caused by >>>\n\nobject of type 'dict' has no attribute 'Debian'\nOrigin: #{playbook}:7:28")
    text.scan("<<< caused by >>>").size.must_equal(2)
  ensure
    FileUtils.rm_rf(root) if root
  end
end
