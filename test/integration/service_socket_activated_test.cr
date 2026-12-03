require "../minitest_helper"
require "file_utils"

# Regression spec for issue #2285 (lean_delivery.jenkins_slave, round29938528):
# the role's "Start and enable openssh server" reported ok under
# ansible-playbook and changed under krikri-playbook on the warm run against a
# pair of identical Ubuntu 24.04 hosts.
#
# Ubuntu 24.04 makes sshd socket-activated - ssh.socket is enabled and
# ssh.service carries `TriggeredBy=ssh.socket`, so the service unit is inactive
# whenever no connection is open and systemd starts it again on the next
# connect. Ansible's systemd module reads ActiveState while its own ssh session
# IS the running ssh.service, so it reads "active" and reports ok; this plugin
# read "inactive" between sessions and started the unit (changed) on every run.
# Live-verified against ansible-core 2.21.6 on a booted noble cloud image: the
# task reported ok there and changed under krikri-playbook, and a
# `systemctl start ssh` under krikri was what changed.

# A `systemctl` shim reporting the given LoadState/ActiveState/TriggeredBy for
# the single status probe, an `is-active <unit>` answer for the socket, and
# logging every invocation so the decision and the command it produced are both
# observable. The shim dir goes first on PATH, ahead of the plugin's extra bin
# dirs, so detection and dispatch use it.
private def with_socket_activated_shims(triggered_by : String, socket_active : String, &)
  dir = File.join(Dir.tempdir, "krikri-service-socket-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)

  File.write(File.join(dir, "systemctl"), <<-'SHIM')
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      show)
        printf 'LoadState=%s\nActiveState=%s\nTriggeredBy=%s\n' "$KRIKRI_LOAD_STATE" "$KRIKRI_ACTIVE_STATE" "$KRIKRI_TRIGGERED_BY"
        ;;
      is-active)
        printf '%s\n' "$KRIKRI_SOCKET_ACTIVE"
        ;;
      *)
        exit 0
        ;;
    esac
  SHIM

  File.chmod(File.join(dir, "systemctl"), 0o755)

  env = {
    "PATH"                 => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS"     => log,
    "KRIKRI_LOAD_STATE"    => "loaded",
    "KRIKRI_ACTIVE_STATE"  => "inactive",
    "KRIKRI_TRIGGERED_BY"  => triggered_by,
    "KRIKRI_SOCKET_ACTIVE" => socket_active,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(dir) if dir
end

private def read_svc_called_actions(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

private def run_socket_activated_service(env : String, state : String = "started") : JSON::Any
  PluginSpecHelper.run("service", {
    "name"         => "krikri-fake-svc",
    "state"        => state,
    "use"          => "systemd",
    "_environment" => env,
  })
end

describe "service plugin - socket-activated systemd unit" do
  it "reports no change for a started socket-activated unit, like Ansible's live session read" do
    with_socket_activated_shims("ssh.socket", "active") do |env, log|
      result = run_socket_activated_service(env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      read_svc_called_actions(log).includes?("start krikri-fake-svc").must_equal(false)
    end
  end

  it "still starts an inactive unit whose triggering socket is not listening" do
    with_socket_activated_shims("ssh.socket", "inactive") do |env, log|
      result = run_socket_activated_service(env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      read_svc_called_actions(log).includes?("start krikri-fake-svc").must_equal(true)
    end
  end

  it "still starts an inactive unit that no socket triggers" do
    with_socket_activated_shims("[not set]", "active") do |env, log|
      result = run_socket_activated_service(env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      read_svc_called_actions(log).includes?("start krikri-fake-svc").must_equal(true)
    end
  end
end
