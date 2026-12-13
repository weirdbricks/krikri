require "../minitest_helper"
require "file_utils"

# assert: with an undefined variable in that: prints Ansible 2.19.11's two-level
# [ERROR] block whose second Origin points at the failing that: item
# (live-compared byte for byte with ansible-playbook via
# scripts/output_parity.sh on the same playbook).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "assert that: conditional error block" do
  it "points the caused-by Origin at the failing list item and inline scalar" do
    playbook = File.tempname("assert-that-block", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          ok_var: true
        tasks:
          - name: second item undefined
            ansible.builtin.assert:
              that:
                - ok_var
                - nope_two
            ignore_errors: true
          - name: inline form
            ansible.builtin.assert:
              that: nope_four
            ignore_errors: true
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("[ERROR]: Task failed: Error while evaluating conditional: 'nope_two' is undefined")
    text.must_include("<<< caused by >>>")
    # list item: "- nope_two" on line 10, scalar at column 13 (heredoc keeps
    # 2 spaces of indent the playbook text carries)
    text.must_include("Origin: #{playbook}:10:13")
    # inline form: `that: nope_four` on line 14, scalar at column 15
    text.must_include("Origin: #{playbook}:14:15")
    text.must_include("^ column 13")
    text.must_include("^ column 15")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # A looped assert:'s failing that: is the ACTION's failure, not a
  # conditional-evaluation one, so real prints that chain once even when the
  # task carries a `when:` (issue #1645: standardtech_bot.substrate_deployer's
  # imported `when:` made a second, differently-Origin'd chain appear). The
  # loop's per-item chain emitter used to decide on the msg's wording, which
  # the action's failure shares, and printed a bogus block pinned at the
  # when: token as well.
  it "prints one chain for a looped that: syntax error under a when:" do
    playbook = PluginSpecHelper.tmp_path("playbook.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped that syntax error
            ansible.builtin.assert:
              quiet: true
              that: "{{ item }} is defined"
            when: true
            loop:
              - one
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.exit_code.must_equal(2)
    text = output.to_s
    location = File.expand_path(playbook)
    text.scan("[ERROR]: ").size.must_equal(1)
    text.must_include("Origin: #{location}:5:7")
    text.must_include("Origin: #{location}:8:15")
    text.wont_include("Origin: #{location}:9:13")

    File.delete(playbook) if File.exists?(playbook)
  end

  # A that: item that only meets the missing name INSIDE a var's value - the
  # role-default merge ansibleguy.sw_nextcloud asserts on (issue #2417) -
  # collapses the middle link and pins the bare record at that definition,
  # an Origin only the executor can resolve. Live-verified vs 2.21.6: the
  # head keeps the full wording, the middle link drops it, and the third
  # record names the missing var at the definition that reads it.
  it "pins the bare caused-by record at the definition a that: value reads" do
    dir = PluginSpecHelper.tmp_path("assert-that-var-cause")
    role = File.join(dir, "roles", "merge_cfg")
    FileUtils.mkdir_p(File.join(role, "defaults", "main"))
    FileUtils.mkdir_p(File.join(role, "tasks"))
    defaults = File.join(role, "defaults", "main", "main.yml")
    File.write(defaults, <<-YAML)
    ---
    cfg: "{{ defaults_cfg | combine(extra_cfg, recursive=true) }}"
    YAML
    tasks = File.join(role, "tasks", "main.yml")
    File.write(tasks, <<-YAML)
    ---

    - name: checking config
      ansible.builtin.assert:
        that:
          - cfg.hostnames | length > 0
    YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        defaults_cfg:
          hostnames: []
      roles:
        - merge_cfg
    YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("[ERROR]: Task failed: Error while evaluating conditional: 'extra_cfg' is undefined")
    text.must_include("<<< caused by >>>\n\nError while evaluating conditional.\nOrigin: #{tasks}:6:9")
    text.must_include("<<< caused by >>>\n\n'extra_cfg' is undefined\nOrigin: #{defaults}:2:6")
  end

  # Issue #2445's assert: side: a that: item testing a dotted LEAF of a
  # container reached through a single-variable template default (the
  # container itself loaded by include_vars:) is labelled by real with that
  # vars file's leaf value token. The dotted branch used to match only a
  # two-part `name.key` path, so a deeper leaf fell through to the item's own
  # token, and the leaf lookup now follows the same template chain the when:
  # path does. Live-verified vs 2.21.6.
  it "labels a deeper dotted that: leaf with the included vars file's value" do
    dir = PluginSpecHelper.tmp_path("assert-that-dotted-chain-leaf")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "vars_os.yml"), <<-YAML)
    ---
    _repos:
      log:
        path: '/var/log/probe'
    YAML
    playbook = File.join(dir, "site.yml")
    File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      vars:
        repos: "{{ _repos }}"
      tasks:
        - include_vars: "{{ playbook_dir }}/vars_os.yml"

        - name: assert that dotted leaf
          ansible.builtin.assert:
            that: 'repos.log.path'
    YAML

    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    # The included vars file's `path:` value token: line 4, column 11.
    origin = "#{File.join(dir, "vars_os.yml")}:4:11"
    text.must_include("Conditional result (True) was derived from value of type 'str' at '#{origin}'. Conditionals must have a boolean result.", text)
    text.wont_include("was derived from value of type 'str' at '#{playbook}:11:15'", text)
  end
end
