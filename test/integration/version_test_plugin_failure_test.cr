require "../minitest_helper"
require "file_utils"
require "../../src/krikri/krikri_jinja_filters"

# The `version`/`version_compare` test walks distutils LooseVersion's
# component list: digit runs are ints, [a-z]+ runs are strings, dots are
# components, prefix-exhaustion is less, and the first int-vs-str
# mismatch is a task-failing TypeError. ansible-core wraps a test plugin
# failure in the finalization chain as "The test plugin
# 'ansible.builtin.<name>' failed: <cause>"; the cause gets its own
# innermost "<<< caused by >>>" stanza (no Origin) only when it wrapped a
# Python exception (the comparison's own try/except), never for a
# validation error raised directly. Byte-compared via
# scripts/output_parity.sh.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "version test LooseVersion semantics" do
  it "compares alpha components, prefixes, and fails on mixed types" do
    Krikri::KrikriJinjaFilters.compare_versions("1.2.3", "1.2.0") > 0 || raise "expected > 0"
    Krikri::KrikriJinjaFilters.compare_versions("1.2.3", "1.2.3a") < 0 || raise "expected < 0"
    Krikri::KrikriJinjaFilters.compare_versions("8.9p1", "8.9") > 0 || raise "expected > 0"
    Krikri::KrikriJinjaFilters.compare_versions("1.2", "1.10") < 0 || raise "expected < 0"
    error = nil
    begin
      Krikri::KrikriJinjaFilters.compare_versions("hello world", "0.9")
    rescue e : KrikriJinja::TemplateError
      error = e
    end
    error.nil?.must_equal(false)
    assert (error.not_nil!.message || "").includes?("Version comparison failed: '<' not supported between instances of 'str' and 'int'")
  end
end

describe "test plugin failure finalization chain" do
  it "wraps a failing version test in the full three-stanza chain" do
    playbook = File.tempname("test-plugin-fail", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          s: "hello world"
        tasks:
          - debug: msg="{{ s is version_compare('0.9', '>=') }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': The test plugin 'ansible.builtin.version_compare' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'")
    text.must_include("Error while resolving value for 'msg': The test plugin 'ansible.builtin.version_compare' failed.\nOrigin: #{playbook}:6:14")
    text.must_include("<<< caused by >>>\n\nVersion comparison failed: '<' not supported between instances of 'str' and 'int'")
    text.must_include("fatal: [localhost]: FAILED! => {\"msg\": \"Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': The test plugin 'ansible.builtin.version_compare' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'\"}")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # mozitat.proxmoxy's check-mode failure: a version test on an empty
  # value raises its validation error directly, so real ansible keeps the
  # whole message on the params stanza and adds no fourth link
  # (live-verified vs 2.21.6, issue #1365).
  it "keeps a directly raised version validation error inline" do
    playbook = File.tempname("test-plugin-empty", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          pve_version: ""
        tasks:
          - debug: msg="{{ pve_version is version('5', '>=') }}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("Error while resolving value for 'msg': The test plugin 'ansible.builtin.version' failed: Input version value cannot be empty\nOrigin: #{playbook}:6:14")
    text.wont_include("<<< caused by >>>\n\nInput version value cannot be empty\n")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # hampusstrom.headscale (issue #2439): the same test-plugin failure inside
  # a `{% %}` BLOCK TAG rather than a `{{ }}` span. The block tag renders
  # through krikri-jinja, whose default test re-wraps the plugin's failure as
  # its own runtime TemplateError ("line 0: ..."), and the arg-finalization
  # ladder used to re-raise that opaquely - the task failed with the engine's
  # text and only the task-level Origin block. Real 2.21.6 prints the identical
  # four-stanza chain a `{{ }}` failure gets (live-captured).
  it "wraps a failing version test inside a block-tag set_fact arg" do
    playbook = File.tempname("test-plugin-block-tag", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          installed_version: |-
            headscale version v0.25.0
            commit: 8f2a1c4
          latest_version: "0.26.0"
        tasks:
          - name: Mark upgrade required
            ansible.builtin.set_fact:
              upgrade_required: "{% if installed_version is version(latest_version, 'lt') %}true{% else %}false{% endif %}"
      YAML
    output = IO::Memory.new
    Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)
    text = output.to_s

    text.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'upgrade_required': The test plugin 'ansible.builtin.version' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'")
    text.must_include("Error while resolving value for 'upgrade_required': The test plugin 'ansible.builtin.version' failed.\nOrigin: #{playbook}:11:27")
    text.must_include("<<< caused by >>>\n\nVersion comparison failed: '<' not supported between instances of 'str' and 'int'")
    text.must_include("fatal: [localhost]: FAILED! => {\"changed\": false, \"msg\": \"Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for 'upgrade_required': The test plugin 'ansible.builtin.version' failed: Version comparison failed: '<' not supported between instances of 'str' and 'int'\"}")
    text.wont_include("line 0:")
  ensure
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  # A scratch collection for the lookup file (without it the lookup is simply
  # "not found", issue #3562) and an `hvac` that cannot be imported, so the
  # result does not depend on what the controller has installed.
  it "splits a hashi_vault load failure into its own innermost stanza" do
    root = PluginSpecHelper.tmp_path("hashi-vault-fail")
    lookup_dir = File.join(root, "ansible_collections", "community", "hashi_vault", "plugins", "lookup")
    Dir.mkdir_p(lookup_dir)
    File.write(File.join(lookup_dir, "hashi_vault.py"), "# never imported\n")
    Dir.mkdir_p(File.join(root, "nohvac"))
    File.write(File.join(root, "nohvac", "hvac.py"), "raise ImportError('hidden')\n")
    playbook = File.join(root, "play.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - debug: msg="{{ lookup('hashi_vault', 'secret=kv/data/x') }}"
            ignore_errors: true
          - debug:
              msg: "{% if true %}{{ lookup('community.hashi_vault.hashi_vault', 'secret=x', errors='ignore') }}{% endif %}"
      YAML
    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output,
      env: {"ANSIBLE_COLLECTIONS_PATH" => root, "PYTHONPATH" => File.join(root, "nohvac")})
    text = output.to_s

    text.must_include("Error while resolving value for 'msg': The lookup plugin 'hashi_vault' failed to load.\nOrigin: #{playbook}:4:14")
    text.must_match(/<<< caused by >>>\n\nFailed to import the required Python library \(hvac\) on .+'s Python .+\n\nfatal: /)
    text.must_include("The lookup plugin 'community.hashi_vault.hashi_vault' failed to load.")
    status.exit_code.must_equal(2)
  end
end
