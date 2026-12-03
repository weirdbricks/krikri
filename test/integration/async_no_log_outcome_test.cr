require "../minitest_helper"

# Regression for issue #2271 (buluma.owncloud's "Initialize oCIS
# configuration": `command:` + `async: 120, poll: 5, no_log: true`).
#
# The default callback's `v2_runner_on_async_ok`/`-_failed` read the jid out
# of the callback-shaped result, and ansible's `as_result_dict` keeps only its
# PRESERVE set (plus the `censored` message) when the task is `no_log`
# (`_ansible_no_log`, `attempts`, `changed`, `deprecations`, `exception`,
# `retries`, `warnings`) - `ansible_job_id` is not in it, so both lines print
# `jid=None` (live-verified vs 2.21.6). An `ASYNC POLL` line keeps the real
# jid, since it rides the synthetic async_status task, whose own no_log is
# False.
private PROJECT_ROOT = File.expand_path("../..", __DIR__)
private BINARY       = File.join(PROJECT_ROOT, "bin", "krikri-playbook")
private INVENTORY    = File.join(PROJECT_ROOT, "test", "fixtures", "inventory-explicit-localhost.ini")

private def run_no_log_async_playbook : {Process::Status, String}
  home = PluginSpecHelper.tmp_path("home")
  Dir.mkdir_p(home)
  playbook = PluginSpecHelper.tmp_path("async-no-log.yml")
  File.write(playbook, <<-YAML)
    - hosts: localhost
      connection: local
      gather_facts: false
      tasks:
        - name: no_log async job
          ansible.builtin.command: "sleep 1"
          async: 30
          poll: 3
          no_log: true
        - name: failing no_log async job
          ansible.builtin.command: "sh -c 'exit 3'"
          async: 30
          poll: 3
          no_log: true
          ignore_errors: true
        - name: plain async job
          ansible.builtin.command: "sleep 1"
          async: 30
          poll: 3
    YAML
  output = IO::Memory.new
  status = Process.run(BINARY, ["-i", INVENTORY, playbook], output: output, error: output, env: {"HOME" => home})
  {status, output.to_s}
ensure
  File.delete(playbook) if playbook && File.exists?(playbook)
end

describe "async outcome line for a no_log task" do
  it "prints jid=None for both halves and keeps the jid when no_log is off" do
    status, output = run_no_log_async_playbook

    status.success?.must_equal(true, output)
    output.must_include("ASYNC OK on localhost: jid=None")
    output.must_include("ASYNC FAILED on localhost: jid=None")
    # The non-no_log job still names its job id, so the censor is scoped to
    # the task's own no_log rather than dropping the id everywhere.
    output.must_match(/ASYNC OK on localhost: jid=j\d+\.[0-9A-Za-z._-]+/)
  end
end
