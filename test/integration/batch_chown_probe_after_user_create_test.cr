require "../minitest_helper"

require "socket"

# Issue #2129 (buluma.postgres on a cold Rocky target): a role's package
# install creates the postgres user and the very next batched task becomes
# it. krikri probes whether root can chown the module's temporary files to
# that user BEFORE any member of the batch ran, so on a cold host the user
# did not exist yet and the probe booked ansible's "Failed to change
# ownership of the temporary files" fatal for a step ansible runs fine.
# _fixup_perms2 asks as each task starts, after the tasks before it took
# effect. This replays that shape with a user module standing in for the
# package install (the corpus cannot create a user in-process).
#
# Needs a real sshd reachable from the controller (batching only engages
# off the local connection) where root may create users and sudo exists -
# it skips otherwise. batch_refusal_fails_members_test.cr and
# task_timeout_ssh_loop_test.cr document the throwaway server; override
# KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY to point elsewhere.

private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")

private SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private CHOWN_FAILURE_LEAD = "Failed to change ownership of the temporary files"

private def sshd_reachable? : Bool
  return false unless File.exists?(SSHD_KEY)
  TCPSocket.new(SSHD_HOST, SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

private def ssh_exec(command : String) : {Bool, String}
  io = IO::Memory.new
  status = Process.run("ssh", ["-o", "StrictHostKeyChecking=no",
                               "-o", "UserKnownHostsFile=/dev/null", "-o", "IdentitiesOnly=yes",
                               "-i", SSHD_KEY, "-o", "ConnectTimeout=5", "-p", SSHD_PORT.to_s,
                               "#{SSHD_USER}@#{SSHD_HOST}", command], output: io, error: Process::Redirect::Close)
  {status.success?, io.to_s.strip}
end

describe "a batched become step whose user an earlier step created (issue #2129)" do
  it "probes the chown at the task's own turn, not once before the batch" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless sshd_reachable?
    has_sudo, _ = ssh_exec("command -v sudo")
    skip "the test sshd has no sudo to become the user with" unless has_sudo

    user = "krikri2129"
    ssh_exec("userdel -r #{user} >/dev/null 2>&1 || true")

    playbook = PluginSpecHelper.tmp_path("batch-chown-timing-#{Random::Secure.hex(4)}.yml")
    File.write(playbook, [
      "- hosts: target",
      "  gather_facts: false",
      "  tasks:",
      "    - name: create the user the next task becomes",
      "      ansible.builtin.user:",
      "        name: #{user}",
      "        shell: /bin/bash",
      "        create_home: true",
      "    - name: become the freshly created user",
      "      ansible.builtin.command: id -un",
      "      become: true",
      "      become_user: #{user}",
      "",
    ].join("\n"))
    inventory = PluginSpecHelper.tmp_path("batch-chown-timing-#{Random::Secure.hex(4)}.ini")
    File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{SSHD_HOST} ansible_user=#{SSHD_USER} ansible_port=#{SSHD_PORT} ansible_ssh_private_key_file=#{SSHD_KEY} ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -o ConnectTimeout=5'\n")

    output = IO::Memory.new
    status = Process.run(BINARY, ["--no-persistent-daemon", "-i", inventory, playbook], output: output, error: output, input: IO::Memory.new)
    run_out = output.to_s

    # The probe runs again once the user-creation step has run, so the
    # become step executes instead of failing before its module starts.
    run_out.includes?(CHOWN_FAILURE_LEAD).must_equal(false, run_out)
    status.success?.must_equal(true, run_out)
    run_out.scan(/changed: \[target\]/).size.must_equal(2, run_out)

    created, _ = ssh_exec("id -un #{user}")
    created.must_equal(true, "the become step never ran as #{user}:\n#{run_out}")
  ensure
    ssh_exec("userdel -r #{user} >/dev/null 2>&1 || true") if user
    File.delete(playbook) if playbook && File.exists?(playbook)
    File.delete(inventory) if inventory && File.exists?(inventory)
  end
end
