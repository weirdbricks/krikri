require "../minitest_helper"

require "socket"

# The REMOTE (ssh) path's `async:` handling for LOOPED tasks - the second
# half of issue #2466 (amtega.rpmfusion -> amtega.packages' looped
# `ansible.builtin.dnf` install with `async: "{{ packages_timeout }}"` /
# `poll: "{{ packages_poll }}"`, round 29946717).
#
# Real ansible resolves async:/poll: per item and runs EVERY item as its own
# detached job (TaskExecutor._run_loop calls _execute per item), so each one
# prints its own "ASYNC OK/FAILED on <host>: jid=<jid>" line and its result
# carries ansible_job_id/results_file/started/finished. krikri's
# loop-batching eligibility test did not exclude async: tasks the way
# TaskBatcher.needs_controller_control_flow? already does for a non-looped
# one, so a remote loop went through ONE shared SSH round trip with every
# item executed synchronously: no ASYNC lines, no job keys - the round's
# `failed: ...` line lost the "ASYNC FAILED on testhost: jid=..." line real
# printed above it.
#
# Needs a real sshd reachable from the controller (the dev box has none, so
# it skips there); the throwaway server is the one task_timeout_ssh_loop_test
# .cr's header documents, at KRIKRI_TEST_SSHD_HOST/PORT/USER/KEY.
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

private def run_async_loop_over_ssh : {Process::Status, String}
  playbook = PluginSpecHelper.tmp_path("async-loop-ssh-#{Random::Secure.hex(4)}.yml")
  File.write(playbook, <<-YAML)
    - hosts: target
      gather_facts: false
      tasks:
        - name: looped async job
          ansible.builtin.command: "sleep 1"
          loop:
            - one
            - two
          async: 20
          poll: 1
    YAML
  # IdentitiesOnly=yes keeps a desktop session's ssh-agent keys from
  # exhausting the throwaway sshd's MaxAuthTries before this spec's own key
  # is offered (same reason task_timeout_ssh_loop_test.cr pins it).
  inventory = PluginSpecHelper.tmp_path("async-loop-ssh-#{Random::Secure.hex(4)}.ini")
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{SSHD_HOST} ansible_user=#{SSHD_USER} ansible_port=#{SSHD_PORT} ansible_ssh_private_key_file=#{SSHD_KEY} ansible_ssh_common_args='-o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5'\n")
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", inventory, playbook], output: output, error: output, input: IO::Memory.new)
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(inventory) if inventory && File.exists?(inventory)
end

describe "async loop over ssh (loop batching exclusion)" do
  it "runs every loop item as its own polled async job" do
    skip "no reachable test sshd (see task_timeout_ssh_loop_test.cr's header)" unless sshd_reachable?

    status, output = run_async_loop_over_ssh
    status.success?.must_equal(true, output)
    # One detached job - and therefore one ASYNC OK line - per item, in real's
    # default-callback shape (callback/default.py's v2_runner_on_async_ok).
    jids = output.scan(/ASYNC OK on target: jid=(j\S+)/).map(&.[1])
    jids.size.must_equal(2, output)
    jids.uniq.size.must_equal(2, output)
    output.includes?("changed: [target] => (item=one)").must_equal(true, output)
    output.includes?("changed: [target] => (item=two)").must_equal(true, output)
  end
end
