require "../minitest_helper"
require "../../src/krikri/ssh_manager"

private CONTROL_SOCKET_HOME = ENV["HOME"]? || Path.home.to_s

# Real bug found benchmarking buluma.netdata (round 163 regression
# check): Krikri::SSHManager's per-command execution timeout was a
# hardcoded 300s (5 minutes) default shared by #exec/#exec_script/
# #daemon_send. Ansible has no default command-duration limit at
# all - a foreground task runs until it completes, however long that
# takes. netdata's own installer genuinely compiles from source and
# took a confirmed 1536s (~25.6 minutes) against ansible-playbook;
# crystal's identical task was killed at exactly 300s despite the
# remote command still actively running and eventually succeeding.
# This spec is a deliberately blunt guard against the default silently
# regressing back down to something too short for realistic real-world
# tasks (compiles, large package installs) - not a behavioral test of
# the timeout mechanism itself (that needs a real SSH round trip,
# already covered qualitatively by plugin_daemon_spec.cr's own local-
# pipe stand-in for the wire protocol).
describe "Krikri::SSHManager (ssh_manager_timeout_test.cr)" do
  it "defaults the per-command execution timeout to at least 30 minutes" do
    expect((Krikri::SSHManager::DEFAULT_EXEC_TIMEOUT_SECONDS) >= (1800)).must_equal(true)
  end

  describe ".run_with_timeout" do
    it "returns the block's result when the process finishes in time" do
      process = Process.new("sleep", ["0.05"])
      result = Krikri::SSHManager.run_with_timeout(process, 5) do |proc|
        status = proc.wait
        {exit_code: status.exit_code, stdout: "done", stderr: ""}
      end

      result[:exit_code].must_equal(0)
      result[:stdout].must_equal("done")
    end

    it "SIGKILLs the process and returns its real exit status when the timeout fires" do
      process = Process.new("sleep", ["30"])
      start = Time.instant

      result = Krikri::SSHManager.run_with_timeout(process, 1) do |proc|
        status = proc.wait
        {exit_code: status.exit_code, stdout: "", stderr: ""}
      end

      elapsed = Time.instant - start
      # Bounded by timeout + the 5s grace - the old unenforced-timeout
      # bug would have taken the full 30s (or hung forever).
      expect((elapsed) < (10.seconds)).must_equal(true)
      # The SIGKILLed child surfaces as an abnormal exit inside the
      # block (Crystal's Process#wait has no exit code for a signal
      # death), which run_with_timeout's rescue converts to 255.
      result[:exit_code].must_equal(255)
    end

    it "reports a 255 with the error message when the block raises" do
      process = Process.new("true", [] of String)
      result = Krikri::SSHManager.run_with_timeout(process, 5) do |_proc|
        raise "synthetic block failure"
      end

      result[:exit_code].must_equal(255)
      result[:stderr].must_include("synthetic block failure")
    end
  end
end

describe "Krikri::SSHManager (ssh_manager_timeout_test.cr: control socket)" do
  it "uses a stable, pid-independent control-socket directory" do
    # f500.ufw round72000 divergence: the control dir used to embed
    # Process.pid (0.9.770's per-process isolation), so a SECOND
    # krikri-playbook invocation (the benchmark harness's warm rerun)
    # could never find the first run's still-alive ControlPersist master
    # and had to dial a fresh incoming TCP connection - which a
    # host-locking role (`ufw default deny incoming` + `ufw --force
    # enable`, no allow rules) blocks outright, timing the warm run out
    # where Ansible's own warm rerun rides its stable ~/.ansible/cp
    # master and succeeds (verified live on fresh Atlantic.net hosts:
    # Ansible is locked out IDENTICALLY once its own master socket
    # is moved away - the lockout is the role's real effect, the
    # divergence was purely connection reuse). Pin the directory itself
    # as pid-independent; per-target socket names below it are
    # get_control_path's own concern.
    expected_dir = File.join(CONTROL_SOCKET_HOME, ".ansible", "cp")
    Krikri::SSHManager.control_path_dir.must_equal(expected_dir)
    Krikri::SSHManager.control_path_dir.wont_include(Process.pid.to_s)
  end
end
