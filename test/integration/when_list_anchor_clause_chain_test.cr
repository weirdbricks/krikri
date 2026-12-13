require "../minitest_helper"
require "file_utils"

# A `when:` LIST item can carry a YAML anchor (`- &first inventory_hostname
# == hosts|first`, tecnativa.docker's swarm/present.yml, issue #2311) so the
# role can reuse the condition. Real 2.21.6 still prints the whole [ERROR]
# chain, pinning the caused-by Origin at the anchor token itself; the clause
# locator compared the raw item (anchor included) against the parsed clause
# and dropped the block entirely.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-localhost-local.ini")

describe "when: list item carrying a YAML anchor (chain Origin)" do
  it "prints real's chain with the anchored item's own Origin" do
    root = PluginSpecHelper.tmp_path("when-list-anchored-clause")
    FileUtils.mkdir_p(root)
    playbook = File.join(root, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          clusters: []
          managers: []
        tasks:
          - name: init a new docker swarm
            debug:
              msg: never
            when:
              - not clusters
              - &first inventory_hostname == managers|first
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook],
      output: output, error: output, input: IO::Memory.new)

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("[ERROR]: Task failed: A 'when' expression failed: Error while evaluating conditional: No first item, sequence was empty.")
    text.must_include("Task failed.\nOrigin: #{playbook}:8:7")
    # Real labels the clause's line at the anchor's own column (11 = the
    # `&` after `        - `), not at the expression that follows it.
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional: No first item, sequence was empty.\nOrigin: #{playbook}:13:11")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end
end

describe "when: list item carrying a YAML anchor in a role's task file" do
  it "locates the anchored clause in the role's own file" do
    root = PluginSpecHelper.tmp_path("role-when-list-anchored-clause")
    role_dir = File.join(root, "j2311")
    FileUtils.mkdir_p(File.join(role_dir, "tasks"))
    main_file = File.join(role_dir, "tasks", "main.yml")
    File.write(main_file, <<-YAML)
      ---
      - name: init a new docker swarm
        debug:
          msg: never
        when:
          - not docker_swarm_clusters
          - &first inventory_hostname == docker_swarm_manager_hosts|first
      YAML
    FileUtils.mkdir_p(File.join(role_dir, "defaults"))
    File.write(File.join(role_dir, "defaults", "main.yml"), <<-YAML)
      ---
      docker_swarm_clusters: []
      docker_swarm_manager_hosts: []
      YAML
    playbook = File.join(root, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        connection: local
        roles:
          - j2311
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook],
      output: output, error: output, input: IO::Memory.new,
      env: {"ANSIBLE_ROLES_PATH" => root})

    text = output.to_s
    status.success?.must_equal(false)
    text.must_include("Task failed.\nOrigin: #{main_file}:2:3")
    text.must_include("<<< caused by >>>\n\nA 'when' expression failed: Error while evaluating conditional: No first item, sequence was empty.\nOrigin: #{main_file}:7:7")
    text.wont_include("Unhandled exception")
  ensure
    FileUtils.rm_rf(root) if root
  end
end
