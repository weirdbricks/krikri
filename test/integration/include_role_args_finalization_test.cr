require "../minitest_helper"
require "file_utils"

# ansible-core finalizes a DYNAMIC include_role:'s args before the role is
# ever resolved, walking them in SORTED key order, so a statement whose
# `name:` and `defaults_from:` both template from undefined variables fails
# on `defaults_from` with the three-link "Finalization of task args" chain.
# Live-verified against ansible-core 2.21.6 for issue #2233
# (ansible-network.cloud_vpn's load_responder_defaults.yaml); this engine
# used to render just the name and report "The role 'undefined' was not
# found in: ..." instead.
private INVENTORY    = File.expand_path("../fixtures/inventory-explicit-localhost.ini", __DIR__)
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private RESPONDER_DEFAULTS_TASK = <<-YAML
  ---

  - name: Load responder provider defaults
    include_role:
      name: "{{ cloud_vpn_responder_provider_role }}"
      defaults_from: "cloud_vpn/providers/{{ cloud_vpn_responder_provider }}/responder"
      tasks_from: "cloud_vpn/noop"
      public: true
  YAML

describe "include_role: templated args finalization" do
  it "fails on the alphabetically first templated arg before resolving the role" do
    src_dir = File.tempname("include-role-args-finalization")
    Dir.mkdir_p(File.join(src_dir, "roles", "outer", "tasks"))
    File.write(File.join(src_dir, "roles", "outer", "tasks", "main.yml"), RESPONDER_DEFAULTS_TASK)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        roles:
          - outer
        tasks:
          - name: Following task
            debug:
              msg: should not run
      YAML

    stdout = IO::Memory.new
    stderr = IO::Memory.new
    status = Process.run(BINARY, ["-i", INVENTORY, "pb.yml"], output: stdout, error: stderr, chdir: src_dir)
    out = stdout.to_s
    task_file = File.join(src_dir, "roles", "outer", "tasks", "main.yml")

    # `defaults_from` sorts before `name`, so that is the arg real reports -
    # even though `name:`'s own variable is undefined too.
    out.must_include("[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.include_role' failed: " \
                     "Error while resolving value for 'defaults_from': 'cloud_vpn_responder_provider' is undefined\n")
    out.wont_include("was not found in:")
    multihost_fatal = %(fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Finalization of task args ) +
                      %(for 'ansible.builtin.include_role' failed: Error while resolving value for 'defaults_from': ) +
                      %('cloud_vpn_responder_provider' is undefined"})
    out.must_include(multihost_fatal)
    out.wont_include("should not run")

    # Each chain link carries its own Origin: the task's `name:` line, the
    # directive key line, then the failing value's own token (column 20).
    out.must_include("Task failed.\nOrigin: #{task_file}:3:3")
    out.must_include("Finalization of task args for 'ansible.builtin.include_role' failed.\nOrigin: #{task_file}:4:3")
    out.must_include("Error while resolving value for 'defaults_from': 'cloud_vpn_responder_provider' is undefined\n" \
                     "Origin: #{task_file}:6:20")
    out.must_match(/ok=0\s+changed=0\s+unreachable=0\s+failed=1\s+skipped=0\s+rescued=0\s+ignored=0/)
    stderr.to_s.wont_include("[ERROR]")
    status.exit_code.must_equal(2)

    FileUtils.rm_rf(src_dir)
  end

  it "stays an ordinary task failure, so ignore_errors: lets the play continue" do
    src_dir = File.tempname("include-role-args-finalization-ignored")
    Dir.mkdir_p(src_dir)
    File.write(File.join(src_dir, "pb.yml"), <<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Ignored include
            include_role:
              name: "{{ nuller_provider_role }}"
              defaults_from: "providers/{{ nuller_provider }}"
            ignore_errors: true
          - name: Following task
            debug:
              msg: after
      YAML

    output = `cd #{src_dir} && #{BINARY} -i #{INVENTORY} pb.yml 2>&1`
    exit_code = $?.exit_code

    output.must_include(%(Error while resolving value for 'defaults_from': 'nuller_provider' is undefined))
    output.must_include("...ignoring")
    output.must_include(%("msg": "after"))
    output.must_match(/ok=2\s+changed=0\s+unreachable=0\s+failed=0\s+skipped=0\s+rescued=0\s+ignored=1/)
    exit_code.must_equal(0)

    FileUtils.rm_rf(src_dir)
  end
end
