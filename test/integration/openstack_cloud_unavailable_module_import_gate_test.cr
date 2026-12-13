require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_lib_gate"

# Every openstack.cloud module connects through the collection's
# OpenStackModule, whose __init__ fails the task with
# "openstacksdk is required for this module" when the target's Python cannot
# import the sdk - before any OpenStack work. krikri ports none of them, so a
# role's `os_keypair:` (ansible-core redirects the legacy bare spellings into
# openstack.cloud) took the unavailable-module skip instead: the run skipped
# the rest of the role's block and exited 4 where real failed the task and
# halted the host with 2 (opentelekomcloud.keypair, issue #2401). This engine
# therefore runs the synthesized gate in
# PythonModuleRunner.openstack_cloud_import_gate_source, which reproduces the
# failure. When the sdk DOES import, the module would go on to talk to an
# OpenStack cloud this engine does not implement, so the designed
# unavailable-module skip applies.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def openstack_sdk_imports_cleanly? : Bool
  Krikri.missing_python_library("openstack", "openstack").nil?
end

private def run_openstack_playbook(yaml : String, check : Bool = false, env = nil) : {Process::Status, String}
  playbook = File.tempname("openstack-import-gate", ".yml")
  File.write(playbook, yaml)
  args = ["-i", INVENTORY]
  args << "--check" if check
  args << playbook
  output = IO::Memory.new
  # One pipe for both streams, so the task's own lines and the fatal line
  # read in the order a terminal shows them.
  status = Process.run("sh", ["-c", "exec \"$0\" \"$@\" 2>&1", BINARY] + args,
    output: output, input: IO::Memory.new, env: env)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

# The role's own block (opentelekomcloud.keypair's tasks/main.yml), with the
# second task standing in for everything real never reaches once the first
# one fails the host.
private KEYPAIR_TASK = <<-YAML
  - hosts: localhost
    connection: local
    gather_facts: false
    vars:
      keypair_name: test-KeyPair
    tasks:
      - name: Create KeyPair
        os_keypair:
          state: present
          name: "{{ keypair_name }}"
        register: keypair_output
      - name: Save private key
        ansible.builtin.debug:
          msg: SHOULD-NOT-RUN
  YAML

private VOLUME_TASK = <<-YAML
  - hosts: localhost
    connection: local
    gather_facts: false
    tasks:
      - name: Ensure the volume exists
        openstack.cloud.volume:
          name: vol1
          size: 1
          state: present
  YAML

describe "unported openstack.cloud import gate" do
  it "fails the task with the collection's own sdk message instead of skipping" do
    skip "python on this host can import openstack" if openstack_sdk_imports_cleanly?

    status, output = run_openstack_playbook(KEYPAIR_TASK)

    # Real's own exit for a failed task (2), not the engine-limit exit 4 the
    # unavailable-module skip produces.
    status.exit_code.must_equal(2)
    output.must_include("[ERROR]: Task failed: Module failed: openstacksdk is required for this module")
    # The SDK gate is a real module contact, so the fatal dump leads with
    # the discovered-interpreter fact real stamps on it too.
    output.must_include("fatal: [localhost]: FAILED! => {\"ansible_facts\": {\"discovered_interpreter_python\": \"#{Krikri.discovered_target_python}\"}, \"changed\": false, \"msg\": \"openstacksdk is required for this module\"}")
    output.must_include("Origin:")
    output.must_include("failed=1")
    output.wont_include("skipped=1")
    # A failed task halts the host, so the rest of the block never shows a
    # banner either.
    output.wont_include("SHOULD-NOT-RUN")
    # The engine-limit warning and its exit-4 accounting stay out: the task
    # failed like a module failure, it was not "unavailable".
    output.wont_include("uses unimplemented plugin")
  end

  it "gates the openstack.cloud.keypair FQCN spelling too" do
    skip "python on this host can import openstack" if openstack_sdk_imports_cleanly?

    status, output = run_openstack_playbook(<<-YAML)
      - hosts: localhost
        connection: local
        gather_facts: false
        tasks:
          - name: Create KeyPair
            openstack.cloud.keypair:
              state: present
              name: test-KeyPair
      YAML

    status.exit_code.must_equal(2)
    output.must_include("openstacksdk is required for this module")
    output.must_include("failed=1")
    output.wont_include("uses unimplemented plugin")
  end

  it "keeps the plain skip under --check for a module with no check-mode support" do
    # `keypair` declares no supports_check_mode, so real's basic.py answers a
    # --check run with its plain skip and does no work: no sdk failure, and
    # none of the exit-4 accounting an unported module usually carries.
    status, output = run_openstack_playbook(KEYPAIR_TASK, check: true)

    status.exit_code.must_equal(0)
    output.must_include("skipping: [localhost]")
    output.must_include("skipped=1")
    # Nothing halted the host, so the next task still runs.
    output.must_include("SHOULD-NOT-RUN")
    output.wont_include("openstacksdk is required")
    output.wont_include("uses unimplemented plugin")
  end

  it "gates a module that DOES support check mode under --check" do
    skip "python on this host can import openstack" if openstack_sdk_imports_cleanly?

    # `volume` passes supports_check_mode=True, so real runs it under --check
    # and hits the same missing sdk there.
    status, output = run_openstack_playbook(VOLUME_TASK, check: true)

    status.exit_code.must_equal(2)
    # The SDK gate is a real module contact, so the fatal dump leads with
    # the discovered-interpreter fact real stamps on it too.
    output.must_include("fatal: [localhost]: FAILED! => {\"ansible_facts\": {\"discovered_interpreter_python\": \"#{Krikri.discovered_target_python}\"}, \"changed\": false, \"msg\": \"openstacksdk is required for this module\"}")
    output.wont_include("uses unimplemented plugin")
  end

  it "falls back to the unavailable-module skip when the sdk imports" do
    # A stub `openstack` on PYTHONPATH makes the gate's import succeed; the
    # module would then go on to talk to an OpenStack cloud this engine does
    # not implement, so the designed unavailable-module skip (and its exit-4
    # accounting) applies, as before the gate.
    fake_lib = PluginSpecHelper.tmp_path("openstack-gate-fake-lib")
    FileUtils.mkdir_p(fake_lib)
    File.write(File.join(fake_lib, "openstack.py"), "__version__ = \"4.0.0\"\n")

    status, output = run_openstack_playbook(KEYPAIR_TASK, env: ENV.to_h.merge({"PYTHONPATH" => fake_lib}))

    status.exit_code.must_equal(4)
    output.must_include("uses unimplemented plugin: os_keypair")
    output.must_include("skipping: [localhost]")
    output.wont_include("openstacksdk is required")
  end
end
