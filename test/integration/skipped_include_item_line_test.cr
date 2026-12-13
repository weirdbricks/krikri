require "../minitest_helper"
require "file_utils"

# Regression spec for issue #2394's second half (ansibleguy.linux_users,
# rocky host, round round29942280): a task-level skip of an include has no
# item to label, so real prints the bare `skipping: [host]` line even
# under `no_log:` - the `(item=...)` suffix belongs to a PER-ITEM skip
# only. krikri's include skip branches asked
# `skipped_loop_item_censored_label` first, so any pre-item skip of a
# no_log include invented `(item=(censored due to no_log))` where real
# printed nothing extra.
#
# Found through the role's own task list: the grandparent import's false
# `when:` (SYS_AUTH.groups is defined) cascaded onto the looped
# `include_tasks:` in debian/group.yml, whose loop source `user_groups` is
# unset - real swallows that undefined loop source when the conditional
# says skip and prints one bare skip line per task, where krikri printed a
# censored item line for each. Live-verified vs ansible-core 2.21.6 for
# every shape pinned below.
private SLI_ROOT = File.expand_path("../..", __DIR__)
private SLI_BIN  = File.join(SLI_ROOT, "bin", "krikri-playbook")
private SLI_INV  = File.join(SLI_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private SLI_STUB_INCLUDE = <<-YAML
  - name: stub include task
    ansible.builtin.debug:
      msg: stub include ok
  YAML

private SLI_STUB_ROLE_TASKS = <<-YAML
  - name: stub role task
    ansible.builtin.debug:
      msg: stub role ok
  YAML

# The #2394 shape: a looped include whose loop source is unset, inline into
# a play by a static import whose own when: skips the whole file.
private SLI_IMPORTED_CHILDREN = <<-YAML
  - name: looped include with an unset source
    ansible.builtin.include_tasks: inc.yml
    with_dict: "{{ user_groups }}"
    no_log: true
    when: grp.state == 'present'
  YAML

private def run_skip_line_playbook(playbook_yaml : String, files = {} of String => String) : String
  src_dir = File.tempname("skipped-include-item-line")
  Dir.mkdir_p(src_dir)
  files.each do |name, body|
    path = File.join(src_dir, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
  playbook = File.join(src_dir, "pb.yml")
  File.write(playbook, playbook_yaml)
  output = IO::Memory.new
  Process.run(SLI_BIN, ["-i", SLI_INV, playbook], output: output, error: output, chdir: src_dir)
  output.to_s
ensure
  FileUtils.rm_rf(src_dir) if src_dir
end

describe "a skipped include's line carries an item only for a per-item skip" do
  it "prints no item suffix for a plain include_tasks skipped under no_log" do
    output = run_skip_line_playbook(<<-YAML, {"inc.yml" => SLI_STUB_INCLUDE})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain include skipped
            ansible.builtin.include_tasks: inc.yml
            no_log: true
            when: 1 == 2
      YAML

    output.must_include("skipping: [localhost]")
    output.wont_include("(item=")
  end

  it "prints no item suffix for a plain include_role skipped under no_log" do
    output = run_skip_line_playbook(<<-YAML, {"roles/stubrole/tasks/main.yml" => SLI_STUB_ROLE_TASKS})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: plain include_role skipped
            ansible.builtin.include_role:
              name: stubrole
            no_log: true
            when: 1 == 2
      YAML

    output.must_include("skipping: [localhost]")
    output.wont_include("(item=")
  end

  it "prints no item suffix for a looped include under a skipped import" do
    output = run_skip_line_playbook(<<-YAML, {"children.yml" => SLI_IMPORTED_CHILDREN, "inc.yml" => SLI_STUB_INCLUDE})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: import children
            ansible.builtin.import_tasks: children.yml
            when: 1 == 2
      YAML

    output.must_include("skipping: [localhost]")
    output.wont_include("(item=")
  end

  it "still labels a per-item skip of a looped include_tasks under no_log" do
    output = run_skip_line_playbook(<<-YAML, {"inc.yml" => SLI_STUB_INCLUDE})
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: looped include skipped per item
            ansible.builtin.include_tasks: inc.yml
            no_log: true
            loop:
              - one
            when: 1 == 2
      YAML

    output.must_include("skipping: [localhost] => (item=(censored due to no_log))")
  end
end
