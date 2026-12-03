require "../minitest_helper"
require "file_utils"

# Real-Ansible parity: `register:` and `set_fact:` sit at the SAME
# precedence tier ("set_facts / registered vars"), so within that tier the
# LAST write wins - verified against ansible-core 2.21.6 in both orders.
# This engine kept the two in separate stores with the set_fact tier always
# applied last, so a register could never take a name back from an earlier
# set_fact. Found via RedHatOfficial.rhel9_cis_server_l1 (round 29938266): an
# `authselect` set_fact string shadowed a later `register:` of the same name
# and `authselect_current_profile.stdout` failed a command task's arg
# finalization with "object of type 'str' has no attribute 'stdout'" where
# real ansible ran the task fine.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

describe "set_fact and register precedence" do
  it "lets a later register beat an earlier set_fact of the same name, and a later set_fact win again" do
    Dir.mkdir_p(File.join(PROJECT_ROOT, "test", "tmp"))
    playbook = File.join(PROJECT_ROOT, "test", "tmp", "set-fact-register-precedence.yml")
    File.write(playbook, <<-YAML)
      - hosts: all
        connection: local
        gather_facts: false
        tasks:
          - name: set the name as a string fact first
            ansible.builtin.set_fact:
              shadowed: "set-fact-string"

          - name: register a command result onto the same name
            ansible.builtin.command: echo hello
            register: shadowed
            changed_when: false

          - name: read the registered attribute
            ansible.builtin.debug:
              msg: "stdout={{ shadowed.stdout }}"

          - name: set the fact again after the register
            ansible.builtin.set_fact:
              shadowed: "fact-after-register"

          - name: read the plain value
            ansible.builtin.debug:
              msg: "plain={{ shadowed }}"
      YAML

    output = IO::Memory.new
    status = Process.run(BINARY, ["-i", File.join(__DIR__, "..", "fixtures", "inventory-localhost-local.ini"), playbook], output: output, error: output)
    captured = output.to_s

    status.success?.must_equal(true, captured)
    captured.wont_include("has no attribute", captured)
    captured.must_include("stdout=hello", captured)
    captured.must_include("plain=fact-after-register", captured)
  end
end
