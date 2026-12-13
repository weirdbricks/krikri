require "file_utils"
require "../minitest_helper"

# The three #2284 magic vars buluma.debug's `debug: var=vars` showed real
# ansible printing and krikri omitting: ansible_config_file and
# ansible_dependent_role_names on every task, and ansible_collection_name
# (as null) on a task inside a role that does not come from a collection.
# All three were live-verified against ansible-core 2.21.6.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private def run_scope_playbook(role_tasks_yaml : String, play_tasks_yaml : String) : String
  dir = File.tempname("scope-magic-vars")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "inv.ini"), "[g]\nlocal ansible_connection=local\n")
  File.write(File.join(dir, "pb.yml"), <<-YAML)
    - hosts: g
      gather_facts: false
      roles:
        - collector
      tasks:
    #{play_tasks_yaml}
    YAML
  role_tasks_dir = File.join(dir, "roles", "collector", "tasks")
  Dir.mkdir_p(role_tasks_dir)
  File.write(File.join(role_tasks_dir, "main.yml"), role_tasks_yaml)

  stdout_io = IO::Memory.new
  Process.run(BINARY, ["-i", "inv.ini", "pb.yml"], output: stdout_io, error: stdout_io, chdir: dir)
  stdout_io.to_s
ensure
  FileUtils.rm_rf(dir) if dir && Dir.exists?(dir)
end

describe "collection/config/dependent-role magic vars" do
  it "defines ansible_config_file and ansible_dependent_role_names on a role task" do
    out = run_scope_playbook(<<-ROLE, <<-PLAY)
      - name: t
        ansible.builtin.debug:
          var: ansible_config_file
      - name: d
        ansible.builtin.debug:
          var: ansible_dependent_role_names
      ROLE
        - name: play
          ansible.builtin.debug:
            msg: "play"
      PLAY

    # No ansible.cfg is in play for this scratch run, so real reports null;
    # the dependent-role list is empty even for a plain static role.
    out.must_include(%("ansible_config_file": null))
    out.must_include(%("ansible_dependent_role_names": []))
  end

  it "defines ansible_collection_name as null on a role task" do
    out = run_scope_playbook(<<-ROLE, <<-PLAY)
      - name: t
        ansible.builtin.debug:
          var: ansible_collection_name
      ROLE
        - name: play
          ansible.builtin.debug:
            msg: "play"
      PLAY

    # A role that did not come from a collection still gets the key, as
    # null - that is what real prints for buluma.debug's role task.
    out.must_include(%("ansible_collection_name": null))
  end
end
