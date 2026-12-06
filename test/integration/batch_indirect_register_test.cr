require "../minitest_helper"

require "socket"

# Issue #2387: a batch member that reaches an earlier member's `register:`
# only INDIRECTLY - through a variable whose own value is still unrendered -
# was invisible to TaskBatcher.references_register?, which scans only the
# member's own YAML fields. Batch-build then finalized that member's args
# (and evaluated its when:) against vars the earlier member had not written
# yet, failing it with
#
#   Finalization of task args for 'ansible.builtin.command' failed: Error
#   while resolving value for 'creates': 'luajit_relver' is undefined
#
# where real ansible-playbook ran the task `changed`. Found on
# andrewrothstein.luajit (round 29942091), whose role vars/main.yml spells
# `luajit_target_exe` in terms of the preceding slurp's `register:
# luajit_relver`.
#
# This spec needs a real sshd reachable from the controller (batching only
# engages off the local connection) - it skips without one. The same
# throwaway server task_timeout_ssh_loop_test.cr's header documents works;
# override KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY to point elsewhere.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private def sshd_reachable? : Bool
  return false unless File.exists?(SSHD_KEY)
  TCPSocket.new(SSHD_HOST, SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

private def run_indirect_register_playbook(lines : Array(String)) : {Process::Status, String}
  playbook = PluginSpecHelper.tmp_path("batch-indirect-register-#{Random::Secure.hex(4)}.yml")
  File.write(playbook, lines.join("\n") + "\n")
  inventory = PluginSpecHelper.tmp_path("batch-indirect-register-#{Random::Secure.hex(4)}.ini")
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{SSHD_HOST} ansible_user=#{SSHD_USER} ansible_port=#{SSHD_PORT} ansible_ssh_private_key_file=#{SSHD_KEY} ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -o ConnectTimeout=5'\n")

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output, input: IO::Memory.new)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(inventory) if inventory && File.exists?(inventory)
end

private INDIRECT_REGISTER_PLAY_HEADER = [
  "- hosts: target",
  "  gather_facts: false",
  "  vars:",
  "    slurped_txt: '{{ slurped.content | b64decode | trim }}'",
  "    target_exe: '/tmp/krikri-{{ slurped_txt }}'",
  "  tasks:",
  "    - name: Reading relver",
  "      ansible.builtin.slurp:",
  "        src: /etc/hostname",
  "      register: slurped",
]

describe "a batch member that reaches an earlier member's register through a variable" do
  it "runs its args against the register the earlier member wrote" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless sshd_reachable?

    status, run_out = run_indirect_register_playbook(INDIRECT_REGISTER_PLAY_HEADER + [
      "    - name: Installing from the unrendered path",
      "      ansible.builtin.command: /bin/true",
      "      args:",
      "        creates: '{{ target_exe }}'",
    ])

    status.success?.must_equal(true, run_out)
    run_out.wont_include("[ERROR]")
    run_out.wont_include("is undefined")
    run_out.must_include("changed: [target]")
    run_out.must_include("failed=0")
  end

  # The same dependency through `when:` - the batch path evaluates a
  # member's conditional at build time too, so it hit the identical
  # "'slurped' is undefined" failure.
  it "evaluates its when: against the register the earlier member wrote" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless sshd_reachable?

    status, run_out = run_indirect_register_playbook(INDIRECT_REGISTER_PLAY_HEADER + [
      "    - name: Guarded by the slurped value",
      "      ansible.builtin.command: /bin/true",
      "      when: slurped_txt | length > 0",
      "      changed_when: false",
    ])

    status.success?.must_equal(true, run_out)
    run_out.wont_include("[ERROR]")
    run_out.wont_include("is undefined")
    run_out.must_include("ok: [target]")
    run_out.must_include("changed=0")
  end
end
