require "../minitest_helper"
require "../../src/krikri/ssh_manager"

# Issue #3448: daemon_send_batch's inner rescues already stamp one
# failure per lost batch and evict the daemon; its outer rescue then
# stamped the SAME failure again. One lost batch therefore cost two
# breaker counts, so a reused connection was marked unavailable after
# two batches instead of three consecutive failures. Pin one count per
# lost batch via daemon_unavailable? on a seeded dead daemon: after one
# lost batch the breaker (MAX=3) must not be tripped, and after exactly
# three lost batches it must be.
private module BatchDoubleCountScope
  @@host_mutex = Mutex.new
  @@host_by_fiber = {} of Fiber => String

  def self.host : String
    @@host_mutex.synchronize do
      @@host_by_fiber[Fiber.current] ||= "daemon-batch-double-#{Random::Secure.hex(4)}.invalid"
    end
  end
end

private def batch_double_host : String
  BatchDoubleCountScope.host
end

private def batch_dead_process : Process
  process = Process.new("/bin/sh", ["-c", "exit 0"],
    input: Process::Redirect::Pipe, output: Process::Redirect::Pipe,
    error: Process::Redirect::Close)
  process.wait
  process
end

private def batch_steps : Array(NamedTuple(module_name: String, config: JSON::Any, ignore_errors: Bool))
  [{module_name: "command", config: JSON.parse(%({"params": {"_raw_params": "echo hi"}})), ignore_errors: false}]
end

private def send_one_lost_batch(host : String) : Nil
  Krikri::SSHManager.seed_daemon_process_for_spec(host, "spec-user", nil, nil, batch_dead_process)
  raised = false
  begin
    Krikri::SSHManager.daemon_send_batch(host, "spec-user", nil, "/var/tmp/krikri/command", batch_steps, timeout: 5)
  rescue
    raised = true
  end
  raised.must_equal(true, "a lost batch against a dead daemon must raise")
end

describe "SSHManager.daemon_send_batch failure counting (issue #3448)" do
  it "counts one breaker failure per lost batch, not two" do
    host = batch_double_host
    begin
      send_one_lost_batch(host)
      Krikri::SSHManager.daemon_unavailable?(host, "spec-user", nil, nil).must_equal(false,
        "one lost batch is one failure; two would already approach the breaker")

      send_one_lost_batch(host)
      Krikri::SSHManager.daemon_unavailable?(host, "spec-user", nil, nil).must_equal(false,
        "two lost batches are two failures, still below MAX_DAEMON_FAILURES=3; double-counting trips here")

      send_one_lost_batch(host)
      Krikri::SSHManager.daemon_unavailable?(host, "spec-user", nil, nil).must_equal(true,
        "three consecutive lost batches must trip the breaker")
    ensure
      Krikri::SSHManager.clear_daemon_for_spec(host, "spec-user", nil, nil)
      Krikri::SSHManager.clear_daemon_failures(host, "spec-user", nil)
    end
  end
end
