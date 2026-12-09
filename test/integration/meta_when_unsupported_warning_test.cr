require "../minitest_helper"

# ansible-core's strategy raises `_cond_not_supported_warn` from
# _execute_meta for the meta actions that IGNORE a `when:` completely
# (noop / refresh_inventory / reset_connection): a
# `[WARNING]: <action> task does not support when conditional` line,
# printed BEFORE anything is decided, so it appears whether the
# conditional is true, false, or inherited from a false block - and once
# per run, because Display dedupes the formatted line. Every expectation
# below is live-verified against ansible-core 2.21.6 (issue #1003: a
# generator playbook whose `meta: noop` carried a when-false registered
# check printed the warning in real and nothing in krikri).
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private NOOP_WARNING = "[WARNING]: noop task does not support when conditional"

# Runs *tasks* (already indented for the play's task list) and returns the
# merged stdout+stderr plus the exit status. The warning goes to stderr and
# the `skipping:` lines to stdout, so both streams land in one buffer - the
# same way a user's terminal shows them.
private def run_meta_play(tasks : Array(String)) : {Bool, String}
  playbook = File.tempname("meta-when-unsupported", ".yml")
  body = [
    "- hosts: localhost",
    "  connection: local",
    "  gather_facts: false",
    "  tasks:",
  ] of String
  body.concat(tasks)
  File.write(playbook, body.join("\n") + "\n")
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, input: IO::Memory.new)
  {status.success?, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "a meta action that rejects when: conditionals" do
  it "warns for a when-false noop, and once per run even with a second such task" do
    success, text = run_meta_play([
      "  - name: noop with a false when",
      "    ansible.builtin.meta: noop",
      "    when: false",
      "  - name: noop with a true when",
      "    ansible.builtin.meta: noop",
      "    when: true",
      "  - name: after the noops",
      "    ansible.builtin.debug:",
      "      msg: reached after the noops",
    ])

    success.must_equal(true)
    text.scan(NOOP_WARNING).size.must_equal(1)
    # Real never evaluates the conditional for these actions, so a
    # when-false one prints no skipping line either.
    text.wont_include("skipping:")
    text.must_include("reached after the noops")
  end

  it "warns for refresh_inventory and reset_connection, but not for actions that support a when" do
    success, text = run_meta_play([
      "  - name: refresh with a when",
      "    ansible.builtin.meta: refresh_inventory",
      "    when: true",
      "  - name: reset with a when",
      "    ansible.builtin.meta: reset_connection",
      "    when: true",
      "  - name: flush with a false when",
      "    ansible.builtin.meta: flush_handlers",
      "    when: false",
      "  - name: clear facts with a false when",
      "    ansible.builtin.meta: clear_facts",
      "    when: false",
    ])

    success.must_equal(true)
    text.must_include("[WARNING]: refresh_inventory task does not support when conditional")
    text.must_include("[WARNING]: reset_connection task does not support when conditional")
    text.wont_include("[WARNING]: flush_handlers task does not support when conditional")
    text.wont_include("[WARNING]: clear_facts task does not support when conditional")
    # Those two DO evaluate their when:, so they skip visibly.
    text.must_include("skipping: [localhost]")
  end

  it "warns for a noop under a when-false block, whose condition the block hands down" do
    success, text = run_meta_play([
      "  - block:",
      "    - name: noop inside a false block",
      "      ansible.builtin.meta: noop",
      "    when: false",
      "  - name: after the block",
      "    ansible.builtin.debug:",
      "      msg: reached after the block",
    ])

    success.must_equal(true)
    text.must_include(NOOP_WARNING)
    text.wont_include("skipping:")
    text.must_include("reached after the block")
  end

  it "warns for a when-false block's meta children even when their own when: is an empty list" do
    success, text = run_meta_play([
      "  - block:",
      "    - name: noop with an empty own when inside a false block",
      "      ansible.builtin.meta: noop",
      "      when: []",
      "    - name: refresh with no own when inside a false block",
      "      ansible.builtin.meta: refresh_inventory",
      "    when: false",
      "  - name: after the block",
      "    ansible.builtin.debug:",
      "      msg: reached after the block",
    ])

    # Real extends the child's `when` with the block's clause and then tests
    # THAT list for truthiness, so a child whose own `when: []` contributes
    # nothing still has the block's entry and warns (live-verified vs
    # ansible-core 2.21.6) - the child's own clause must not shadow it.
    success.must_equal(true)
    text.must_include(NOOP_WARNING)
    text.must_include("[WARNING]: refresh_inventory task does not support when conditional")
    text.wont_include("skipping:")
    text.must_include("reached after the block")
  end

  it "stays silent when the only when: anywhere is an empty list" do
    success, text = run_meta_play([
      "  - block:",
      "    - name: ungated noop inside a block with no when",
      "      ansible.builtin.meta: noop",
      "    - name: noop whose own when is an empty list",
      "      ansible.builtin.meta: noop",
      "      when: []",
      "  - name: after the block",
      "    ansible.builtin.debug:",
      "      msg: reached after the block",
    ])

    success.must_equal(true)
    text.wont_include(NOOP_WARNING)
    text.must_include("reached after the block")
  end
end

# Real's Task.when extends through its PARENT CHAIN, so a static state-
# ment's `when:` - an import_tasks:/import_role: line or a roles: entry -
# reaches the tasks it spliced in AND, because a dynamically loaded file's
# blocks skip only their OWN (dynamic) statement as parent, the files a
# nested include_tasks: loads from them (issue #2498: mikroways.workstation's
# geerlingguy.docker include_tasks:'d `meta: reset_connection` under a
# when-gated import_role: still warned in real). The include statement's own
# `when:` never travels that way. All live-verified vs ansible-core 2.21.6.
private def run_meta_tree(files : Hash(String, String)) : {Bool, String}
  work = PluginSpecHelper.tmp_path("meta-when-tree")
  FileUtils.rm_rf(work)
  Dir.mkdir_p(work)
  files.each do |relative, content|
    path = File.join(work, relative)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, content)
  end
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, "playbook.yml"],
    output: output, error: output, chdir: work, input: IO::Memory.new)
  {status.success?, output.to_s}
end

private ROLE_INCLUDER = <<-YAML
  ---
  - name: includer
    include_tasks: users.yml
    when: at_least_one_user_to_modify is defined
  YAML

describe "a meta action under a static statement's when:" do
  it "warns for an include_tasks: file inside a when-gated import_role:" do
    success, text = run_meta_tree({
      "playbook.yml" => <<-YAML,
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: set the gate
            ansible.builtin.set_fact:
              docker_enabled: true
              at_least_one_user_to_modify: true
          - name: Install docker
            import_role:
              name: dock
            when: docker_enabled
      YAML
      "roles/dock/tasks/main.yml"  => ROLE_INCLUDER,
      "roles/dock/tasks/users.yml" => <<-YAML,
        ---
        - name: Reset ssh connection to apply user changes.
          meta: reset_connection
        YAML
    })

    success.must_equal(true)
    text.must_include("[WARNING]: reset_connection task does not support when conditional")
  end

  it "warns for an include_tasks: file inside a when-gated import_tasks:" do
    success, text = run_meta_tree({
      "playbook.yml" => <<-YAML,
        - hosts: localhost
          connection: local
          gather_facts: false
          tasks:
            - name: set the gate
              ansible.builtin.set_fact:
                docker_enabled: true
                at_least_one_user_to_modify: true
            - name: imported file
              import_tasks: imported.yml
              when: docker_enabled
        YAML
      "imported.yml" => ROLE_INCLUDER,
      "users.yml"    => <<-YAML,
      ---
      - name: ungated noop in the included file
        ansible.builtin.meta: noop
      YAML
    })

    success.must_equal(true)
    text.must_include(NOOP_WARNING)
  end

  it "warns for an include_tasks: file inside a when-gated roles: entry" do
    success, text = run_meta_tree({
      "playbook.yml" => <<-YAML,
      - hosts: localhost
        connection: local
        gather_facts: false
        vars:
          docker_enabled: true
          at_least_one_user_to_modify: true
        roles:
          - role: dock
            when: docker_enabled
      YAML
      "roles/dock/tasks/main.yml"  => ROLE_INCLUDER,
      "roles/dock/tasks/users.yml" => <<-YAML,
        ---
        - name: refresh inside the included file
          ansible.builtin.meta: refresh_inventory
        YAML
    })

    success.must_equal(true)
    text.must_include("[WARNING]: refresh_inventory task does not support when conditional")
  end

  it "stays silent when only the include statement itself carries the when:" do
    success, text = run_meta_tree({
      "playbook.yml" => <<-YAML,
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: set the gate
            ansible.builtin.set_fact:
              at_least_one_user_to_modify: true
          - include_tasks: users.yml
            when: at_least_one_user_to_modify is defined
      YAML
      "users.yml" => <<-YAML,
      ---
      - name: Reset ssh connection to apply user changes.
        meta: reset_connection
      YAML
    })

    success.must_equal(true)
    text.wont_include("does not support when conditional")
  end
end
