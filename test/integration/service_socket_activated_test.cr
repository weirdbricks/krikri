require "../minitest_helper"
require "file_utils"

# Regression spec for issue #2316 (githubixx.harden_linux, round29939611),
# and the correction of issue #2285 (lean_delivery.jenkins_slave,
# round29938528).
#
# Ubuntu 24.04 makes sshd socket-activated: ssh.socket is `Accept=no` and
# `RequiredBy=ssh.service`, so it keeps listening whether or not ssh.service
# runs, while ssh.service's own ActiveState is what Ansible's service module
# reads (`systemctl show ssh`) and all it acts on. The role's "Restart ssh"
# handler loops `stopped` and then `started` over that same unit: Ansible
# stops ssh, reads ActiveState as inactive for the start, and reports
# `changed` for both items. Reading the listening socket as "already
# started" reported `ok` for the second one, which is the divergence this
# case pins.
#
# The same state is why #2285's earlier socket shortcut cannot hold: a
# listening socket says nothing about the unit. Ansible's module never asks
# the socket, so neither may this plugin.
#
# Checked against the noble image the round boots
# (`/usr/lib/systemd/system/ssh.socket` and `ssh.service`), and against real
# ansible-core 2.21.6 through this shim: the module reads ActiveState alone
# and runs `systemctl start ssh` for the stopped unit.

# A `systemctl` shim reporting Ubuntu 24.04's LoadState/TriggeredBy for the
# single status probe, always answering the socket as active, and keeping the
# unit's own ActiveState in a file so a probe can be taken with the unit up
# or stopped exactly as the handler's loop leaves it. The shim dir goes first
# on PATH, ahead of the plugin's extra bin dirs, so detection and dispatch use
# it, and every invocation is logged so the decision and the command it
# produced are both observable.
private def with_socket_activated_shims(running : Bool, &)
  dir = File.join(Dir.tempdir, "krikri-service-socket-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  marker = File.join(dir, "running")
  FileUtils.mkdir_p(dir)
  File.write(marker, "") if running

  File.write(File.join(dir, "systemctl"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      show)
        if [ -f "$KRIKRI_SVC_RUNNING" ]; then active=active; else active=inactive; fi
        printf 'LoadState=loaded\nActiveState=%s\nUnitFileState=enabled\nTriggeredBy=ssh.socket\n' "$active"
        ;;
      is-active)
        printf 'active\n'
        ;;
      start)
        : > "$KRIKRI_SVC_RUNNING"
        ;;
      stop)
        rm -f "$KRIKRI_SVC_RUNNING"
        ;;
      *)
        exit 0
        ;;
    esac
  SHIM

  File.chmod(File.join(dir, "systemctl"), 0o755)

  env = {
    "PATH"               => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS"   => log,
    "KRIKRI_SVC_RUNNING" => marker,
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
    "name"         => "ssh",
    "state"        => state,
    "use"          => "systemd",
    "_environment" => env,
  })
end

describe "service plugin - socket-activated systemd unit" do
  it "starts an inactive ssh.service whose socket is listening" do
    with_socket_activated_shims(running: false) do |env, log|
      result = run_socket_activated_service(env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      read_svc_called_actions(log).includes?("start ssh").must_equal(true)
    end
  end

  it "leaves a running ssh.service alone" do
    with_socket_activated_shims(running: true) do |env, log|
      result = run_socket_activated_service(env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      read_svc_called_actions(log).includes?("start ssh").must_equal(false)
    end
  end
end
