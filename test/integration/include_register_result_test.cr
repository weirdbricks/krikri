require "../minitest_helper"
require "file_utils"

# Runs the compiled binary against real playbooks: the bug is about the
# registered variable a later task's when: sees, which only exists after a
# full parse+execute pass through TaskExecutor's include paths.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

describe "register: on an include_tasks:/include_role: statement" do
  it "defines the variable for a later when:, so the dependent task runs" do
    # Issue #888: the include-family parsers returned before the main
    # parse path's register: handling, so the name stayed undefined and
    # every later `when: reg is succeeded` failed argument evaluation
    # where ansible-playbook recaps ok=N+1 failed=0 (live-verified vs
    # 2.19.11).
    tasks_file = File.tempname("include-register-tasks", ".yml")
    File.write(tasks_file, <<-YAML)
      - ansible.builtin.debug:
          msg: from included
      YAML
    playbook = File.tempname("include-register-when", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_tasks:
              file: #{tasks_file}
            register: include_reg
          - ansible.builtin.debug:
              msg: after
            when: include_reg is succeeded
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include(%("msg": "after"))
    output.to_s.must_match(/ok=3\s+changed=0\s+.*failed=0/)
  ensure
    File.delete(tasks_file) if tasks_file && File.exists?(tasks_file)
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "registers only changed/failed for a successful include (2.21.6 shape)" do
    # ansible-core 2.21.6's UnifiedTaskResult exports only changed and
    # failed for an include's own result: include_file/include_args are
    # internal fields with no export metadata, so the 2.19-era
    # include/include_args keys are gone (live-verified vs 2.21.6).
    tasks_file = File.tempname("include-register-shape-tasks", ".yml")
    File.write(tasks_file, "- ansible.builtin.debug:\n    msg: x\n")
    playbook = File.tempname("include-register-shape", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_tasks:
              file: #{tasks_file}
            register: include_reg
          - ansible.builtin.debug:
              var: include_reg
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include(%("changed": false))
    output.to_s.must_include(%("failed": false))
    output.to_s.wont_include(%("include":))
    output.to_s.wont_include(%("include_args":))
  ensure
    File.delete(tasks_file) if tasks_file && File.exists?(tasks_file)
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "registers the skip shape when the include's when: is false" do
    tasks_file = File.tempname("include-register-skip-tasks", ".yml")
    File.write(tasks_file, "- ansible.builtin.debug:\n    msg: never\n")
    playbook = File.tempname("include-register-skip", ".yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_tasks:
              file: #{tasks_file}
            register: skip_reg
            when: false
          - ansible.builtin.debug:
              var: skip_reg
          - ansible.builtin.debug:
              msg: saw the skip
            when: skip_reg is skipped
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output)

    status.success?.must_equal(true)
    output.to_s.must_include(%("msg": "saw the skip"))
    output.to_s.must_include(%("skip_reason": "Conditional result was False"))
  ensure
    File.delete(tasks_file) if tasks_file && File.exists?(tasks_file)
    File.delete(playbook) if playbook && File.exists?(playbook)
  end

  it "registers the failed result of an unconvertible bool keyword, so a later when: skips" do
    # Issue #1275: real converts the bool keywords before resolving the
    # role, fails the task on rolespec_validate even when an earlier
    # keyword (public:) is convertible, and registers the failed result -
    # so `when: reg is succeeded` skips where krikri failed it as
    # "'reg' is undefined" (live-verified vs 2.21.6 in and out of --check).
    src_dir = File.tempname("include-register-boolkw")
    Dir.mkdir_p(File.join(src_dir, "roles", "kpg_boolkw_role", "tasks"))
    File.write(File.join(src_dir, "roles", "kpg_boolkw_role", "tasks", "main.yml"), <<-YAML)
      - ansible.builtin.debug:
          msg: never runs
      YAML
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_role:
              name: kpg_boolkw_role
              public: true
              rolespec_validate: bluqcw
            register: role_reg
            ignore_errors: true
          - ansible.builtin.debug:
              var: role_reg
          - ansible.builtin.debug:
              msg: ran
            when: role_reg is succeeded
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)
    status.success?.must_equal(true)
    output.to_s.must_include(%("failed": true))
    output.to_s.must_include(
      %("msg": "Task failed: Error processing keyword 'rolespec_validate': The value 'bluqcw' could not be converted to 'bool'."))
    output.to_s.wont_include(%("msg": "never runs"))
    output.to_s.wont_include(%("msg": "ran"))

    [["--check"], [] of String].each do |extra|
      output = IO::Memory.new
      status = Process.run(BINARY, ["-i", INVENTORY] + extra + [playbook],
        output: output, error: output, chdir: src_dir)
      status.success?.must_equal(true)
      output.to_s.wont_include(%("msg": "ran"))
      output.to_s.must_match(/failed=0\s+skipped=1\s+rescued=0\s+ignored=1/)
    end
  ensure
    FileUtils.rm_rf(src_dir) if src_dir && Dir.exists?(src_dir)
  end

  it "registers only changed/failed for a successful include_role (2.21.6 shape)" do
    # Same layout the other role integration specs use: a tempdir with a
    # roles/ subtree next to the playbook, so the role resolves without any
    # roles-path plumbing. 2.21.6 no longer exports the rendered
    # include_args (see the include_tasks shape test above), and a
    # templated role name still resolves for the run itself.
    src_dir = File.tempname("include-register-role")
    Dir.mkdir_p(File.join(src_dir, "roles", "kpg_register_role", "tasks"))
    File.write(File.join(src_dir, "roles", "kpg_register_role", "tasks", "main.yml"), <<-YAML)
      - ansible.builtin.debug:
          msg: inside role
      YAML
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          role_name_var: kpg_register_role
        tasks:
          - ansible.builtin.include_role:
              name: "{{ role_name_var }}"
            register: role_reg
          - ansible.builtin.debug:
              var: role_reg
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)

    status.success?.must_equal(true)
    output.to_s.must_include(%("msg": "inside role"))
    output.to_s.must_include(%("changed": false))
    output.to_s.must_include(%("failed": false))
    output.to_s.wont_include(%("include_args":))
    output.to_s.wont_include(%("name": "kpg_register_role"))
  ensure
    FileUtils.rm_rf(src_dir) if src_dir && Dir.exists?(src_dir)
  end

  it "registers a failed include_role so a later when: sees it as unsucceeded" do
    # Issue #1274: a bad rolespec_validate fails the include_role task, and
    # real registers that failure like any other task's
    # (live-verified vs 2.21.6) - {failed: true, msg: ...} - so a
    # `when: reg is succeeded` on the next task SKIPS instead of erroring
    # out on an undefined name. The convertible public:/allow_duplicates:
    # here are what used to stop the keyword conversion scan early.
    src_dir = File.tempname("include-register-role-failed")
    Dir.mkdir_p(File.join(src_dir, "roles", "kpg_register_role", "tasks"))
    File.write(File.join(src_dir, "roles", "kpg_register_role", "tasks", "main.yml"), <<-YAML)
      - ansible.builtin.debug:
          msg: never runs
      YAML
    tasks_file = File.join(src_dir, "included.yml")
    File.write(tasks_file, "- ansible.builtin.debug:\n    msg: never includes\n")
    playbook = File.join(src_dir, "pb.yml")
    File.write(playbook, <<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - ansible.builtin.include_role:
              allow_duplicates: true
              name: kpg_register_role
              public: true
              rolespec_validate: bluqcw
            register: role_reg
            ignore_errors: true
          - ansible.builtin.include_tasks:
              file: #{tasks_file}
            when: role_reg is succeeded
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, chdir: src_dir)

    status.success?.must_equal(true)
    output.to_s.must_include(%("msg": "Task failed: Error processing keyword 'rolespec_validate'))
    output.to_s.wont_include("never runs")
    output.to_s.wont_include("never includes")
    output.to_s.wont_include("is undefined")
    output.to_s.must_match(/ok=1\s+changed=0\s+.*failed=0\s+skipped=1/)
    output.to_s.must_match(/ignored=1/)
  ensure
    FileUtils.rm_rf(src_dir) if src_dir && Dir.exists?(src_dir)
  end
end

describe "register: on a looped include_tasks: statement" do
  it "aggregates the 2.21.6 shape (no skipped:false, no per-item include keys)" do
    # live-verified vs ansible-core 2.21.6: a completed looped include's
    # aggregate carries results/msg/changed/failed but NO `skipped` key (it
    # exports only when true), and each result entry is just the loop
    # bindings plus changed/failed - include/include_args are gone with the
    # UnifiedTaskResult export change.
    dir = File.tempname("include-register-loop")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "a.yml"), "- debug: {msg: a}\n")
    File.write(File.join(dir, "b.yml"), "- debug: {msg: b}\n")
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          files: [a.yml, b.yml]
        tasks:
          - include_tasks: "{{ item }}"
            loop: "{{ files }}"
            register: loop_reg
          - debug:
              var: loop_reg
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "site.yml"], output: output, error: output, chdir: dir)

    status.success?.must_equal(true)
    text = output.to_s
    text.must_include(%("msg": "All items completed"))
    text.wont_include(%("skipped": false))
    text.wont_include(%("include":))
    text.wont_include(%("include_args":))
    text.scan(/"ansible_loop_var": "item"/).size.must_equal(2)
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "carries both reason keys on an empty loop and warns when one is read" do
    # 2.21's zero-item aggregate carries skip_reason AND the deprecated
    # skipped_reason; consuming the latter in a later template prints the
    # deprecation block (live-verified vs 2.21.6).
    dir = File.tempname("include-register-empty-loop")
    Dir.mkdir_p(dir)
    File.write(File.join(dir, "site.yml"), <<-YAML)
      - hosts: localhost
        gather_facts: false
        vars:
          files: []
        tasks:
          - include_tasks: "{{ item }}"
            loop: "{{ files }}"
            register: loop_reg
          - debug:
              var: loop_reg
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "site.yml"], output: output, error: output, chdir: dir)

    status.success?.must_equal(true)
    text = output.to_s
    text.must_include(%("skip_reason": "No items in the list"))
    text.must_include(%("skipped_reason": "No items in the list"))
    text.must_include(%("skipped": true))
    text.must_include("The 'skipped_reason' value is deprecated")
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
