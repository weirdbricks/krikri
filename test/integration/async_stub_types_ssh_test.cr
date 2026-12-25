require "../minitest_helper"

require "socket"

# Regression for issue #3527: the REMOTE (ssh) async launch stub and the
# synthetic poll: 0 result carried integer flags (started: 1, finished: 0,
# failed: 0) instead of JSON booleans, unlike ansible-core 2.21.6's
# async_wrapper (which writes {"started": true, "finished": false, ...}
# and returns failed: false, started: true, finished: false, results_file).
# Polling the still-running stub with async_status then emitted "Value for
# result key 'finished' of type int was converted to bool." and embedded it
# in status.warnings; the local connection path already used booleans and
# did not reproduce.
#
# Needs a real sshd reachable from the controller (the dev box has none, so
# it skips there) - see task_timeout_ssh_loop_test.cr's header for the
# throwaway server setup.
private ASYNC_STUB_PROJECT_ROOT = File.expand_path("../..", __DIR__)
private ASYNC_STUB_BINARY       = File.join(ASYNC_STUB_PROJECT_ROOT, "bin", "krikri-playbook")

private ASYNC_STUB_SSHD_HOST = ENV["KRIKRI_TEST_SSHD_HOST"]? || "127.0.0.1"
private ASYNC_STUB_SSHD_PORT = (ENV["KRIKRI_TEST_SSHD_PORT"]? || "2224").to_i
private ASYNC_STUB_SSHD_USER = ENV["KRIKRI_TEST_SSHD_USER"]? || "root"
private ASYNC_STUB_SSHD_KEY  = ENV["KRIKRI_TEST_SSHD_KEY"]? || "/tmp/kkt-key"

private def async_stub_sshd_reachable? : Bool
  return false unless File.exists?(ASYNC_STUB_SSHD_KEY)
  TCPSocket.new(ASYNC_STUB_SSHD_HOST, ASYNC_STUB_SSHD_PORT, connect_timeout: 1).close
  true
rescue
  false
end

private def run_async_stub_playbook_over_ssh : {Process::Status, String}
  home = PluginSpecHelper.tmp_path("async-stub-home")
  Dir.mkdir_p(home)
  playbook = PluginSpecHelper.tmp_path("async-stub-ssh.yml")
  File.write(playbook, <<-YAML)
    - name: async stub types
      hosts: target
      gather_facts: false
      tasks:
        - name: Start a background command
          ansible.builtin.command: sleep 8
          async: 20
          poll: 0
          register: bg

        - name: Poll it while still running
          ansible.builtin.async_status:
            jid: "{{ bg.ansible_job_id }}"
          register: status

        - name: Show results
          ansible.builtin.debug:
            msg: >-
              bg.failed={{ bg.failed | type_debug }}
              bg.started={{ bg.started | type_debug }}
              bg.finished={{ bg.finished | type_debug }}
              status.finished={{ status.finished | type_debug }}
              status.started={{ status.started | type_debug }}
              status.warnings={{ status.warnings | default([]) | to_json }}
              bg.results_file={{ bg.results_file }}
              bg.msg={{ bg.msg is defined }}
              bg.finished_value={{ bg.finished }}
              status.finished_value={{ status.finished }}
              ids_match={{ bg.ansible_job_id == status.ansible_job_id }}
    YAML
  inventory = PluginSpecHelper.tmp_path("async-stub-ssh.ini")
  # IdentitiesOnly=yes keeps a desktop session's ssh-agent keys from
  # exhausting the throwaway sshd's MaxAuthTries before this spec's own
  # key is offered (same reason task_timeout_ssh_loop_test.cr pins it).
  File.write(inventory, "[target]\ntarget ansible_connection=ssh ansible_host=#{ASYNC_STUB_SSHD_HOST} ansible_user=#{ASYNC_STUB_SSHD_USER} ansible_port=#{ASYNC_STUB_SSHD_PORT} ansible_ssh_private_key_file=#{ASYNC_STUB_SSHD_KEY} ansible_ssh_common_args='-o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o ControlMaster=no -o ControlPath=none'\n")
  output = IO::Memory.new
  status = Process.run(ASYNC_STUB_BINARY, ["-i", inventory, playbook], output: output, error: output,
    input: IO::Memory.new, env: {"HOME" => home})
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
  File.delete(inventory) if inventory && File.exists?(inventory)
end

describe "remote async stub types" do
  it "uses JSON booleans in the launch stub and the poll: 0 result, and polls without a conversion warning" do
    skip "no reachable test sshd (see task_timeout_ssh_loop_test.cr's header)" unless async_stub_sshd_reachable?

    status, output = run_async_stub_playbook_over_ssh
    status.success?.must_equal(true, output)
    # The poll: 0 registered result carries real booleans, the target's
    # results_file, and no legacy "Job started" msg (ansible-core 2.21.6).
    output.must_include("bg.failed=bool")
    output.must_include("bg.started=bool")
    output.must_include("bg.finished=bool")
    output.must_include("bg.results_file=/")
    output.must_match(/bg\.results_file=\/[^\s]*\/\.ansible_async\/j/)
    output.must_include("bg.msg=False")
    output.must_include("bg.finished_value=False")
    # Polling the still-running stub carries booleans, with no int->bool
    # conversion warning (the warning was embedded in status.warnings).
    output.wont_include("was converted to bool")
    output.must_include("status.finished=bool")
    output.must_include("status.started=bool")
    output.must_include("status.warnings=[]")
    output.must_include("status.finished_value=False")
    output.must_include("ids_match=True")
  end
end
