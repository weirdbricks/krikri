require "../minitest_helper"

require "socket"

# Issue #2378: a when:-skipped BATCH MEMBER whose `no_log:` renders to omit
# has its skipped result exported by the batch consumption path rather than
# the solo one, and that path printed the "skipping:" line real's callback
# crashes on exporting. Found on stylers.ansible-gitlab-runner, whose
# global-setup.yml guards four `lineinfile:` tasks with a
# `no_log: "{{ gitlab_runner_no_log_secrets | default(omit) }}"` against an
# undefined default: real's transcript has the task banners and no result
# lines at all, krikri printed a "skipping:" under each.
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

# One group of sequential command: tasks, so a skip in the middle of it is a
# batch member (a register-free run of plain modules shares one round trip).
private def run_batch_skip_playbook(tasks : Array(String)) : {Process::Status, String}
  playbook = PluginSpecHelper.tmp_path("batch-skip-no-log-#{Random::Secure.hex(4)}.yml")
  File.write(playbook, (["- hosts: target", "  gather_facts: false", "  tasks:"] + tasks).join("\n") + "\n")
  inventory = PluginSpecHelper.tmp_path("batch-skip-no-log-#{Random::Secure.hex(4)}.ini")
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{SSHD_HOST} ansible_user=#{SSHD_USER} ansible_port=#{SSHD_PORT} ansible_ssh_private_key_file=#{SSHD_KEY} ansible_ssh_common_args='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes -o ConnectTimeout=5'\n")

  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output, input: IO::Memory.new)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(inventory) if inventory && File.exists?(inventory)
end

describe "a batch member's skip under a no_log that renders to omit" do
  it "prints no skip line, only the export failure warning" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless sshd_reachable?

    status, run_out = run_batch_skip_playbook([
      "    - name: first member runs",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
      "    - name: middle member skipped with omitted no_log",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
      "      no_log: \"{{ hide_secrets | default(omit) }}\"",
      "      when: false",
      "    - name: last member runs",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
    ])

    status.success?.must_equal(true, run_out)
    run_out.wont_include("skipping:")
    run_out.must_include("[WARNING]: Callback dispatch 'v2_runner_on_skipped' failed for plugin 'default': Type 'type' is unsupported for variable storage.")
    run_out.must_include("<class 'ansible.module_utils.common.sentinel.Sentinel'>")
    run_out.scan("[WARNING]: Callback dispatch 'v2_runner_on_skipped'").size.must_equal(1)
    run_out.must_include("skipped=1")
  end

  # The batch path decides with the member's live vars: a DEFINED (falsy)
  # no_log leaves the result exportable, so the skip line prints as usual.
  it "keeps the skip line when the no_log variable is defined" do
    skip "no reachable test sshd (see this file's header for the throwaway setup)" unless sshd_reachable?

    _status, run_out = run_batch_skip_playbook([
      "    - name: first member runs",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
      "    - name: middle member skipped with a defined no_log",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
      "      no_log: \"{{ hide_secrets | default(omit) }}\"",
      "      vars:",
      "        hide_secrets: false",
      "      when: false",
      "    - name: last member runs",
      "      ansible.builtin.command: /bin/true",
      "      changed_when: false",
    ])

    run_out.must_include("skipping: [target]")
    run_out.wont_include("Callback dispatch")
    run_out.must_include("skipped=1")
  end
end
