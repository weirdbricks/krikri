require "../minitest_helper"
require "file_utils"

# The generic `service` module's own result and failure shapes, and the
# `sysvinit` module the ansible_service_mgr fact (or `use: sysvinit`)
# really resolves to.
#
# modules/service.py's main() exits with {name, [enabled], state, changed}
# and no msg, and fails a refused state action with the command's stderr as
# the WHOLE msg (or its stdout when stderr is empty), treating an upstart
# "Job is already running" as success. This plugin used to invent
# "Failed to <verb> service: <err>" and a {changed, msg} result for every
# non-systemd manager.
#
# The generic module's failure paths here run through `use: openrc`
# (rc-service shims on PATH), which is the same non-systemd branch the
# generic module's own SysV/OpenRC detection lands on; a systemd host
# cannot reach it any other way.

# rc-service/rc-update shims: every invocation logs its "$@", the status
# verb answers KRIKRI_STATUS, and any other verb fails with the
# configured stderr/stdout/exit code (the shims are what make an
# otherwise root-only SysV/OpenRC mutation hermetic).
private def with_openrc_shims(status : String, action_exit : Int32 = 0, action_stderr : String = "", action_stdout : String = "", &)
  dir = File.join(Dir.tempdir, "krikri-service-shape-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)

  File.write(File.join(dir, "rc-service"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    if [ "$2" = status ]; then
      echo " * status: $KRIKRI_SVC_STATUS"
      exit 0
    fi
    [ -n "$KRIKRI_ACTION_STDOUT" ] && printf '%s\n' "$KRIKRI_ACTION_STDOUT"
    [ -n "$KRIKRI_ACTION_STDERR" ] && printf '%s\n' "$KRIKRI_ACTION_STDERR" >&2
    exit $KRIKRI_ACTION_EXIT
  SHIM

  File.write(File.join(dir, "rc-update"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "rc-update $@" >> "$KRIKRI_SVC_CALLS"
    exit 0
  SHIM

  %w[rc-service rc-update].each do |shim|
    File.chmod(File.join(dir, shim), 0o755)
  end

  env = {
    "PATH"                 => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS"     => log,
    "KRIKRI_SVC_STATUS"    => status,
    "KRIKRI_ACTION_EXIT"   => action_exit.to_s,
    "KRIKRI_ACTION_STDERR" => action_stderr,
    "KRIKRI_ACTION_STDOUT" => action_stdout,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(dir) if dir
end

private def service_shape_calls(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

describe "service plugin - generic service module failure wording" do
  it "fails a refused start with the command's stderr as the whole msg" do
    with_openrc_shims("stopped", action_exit: 1, action_stderr: "init script refused") do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "krikri-fake-svc",
        "state"                   => "started",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_environment"            => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("init script refused\n")
    end
  end

  it "falls back to the command's stdout when it wrote no stderr" do
    with_openrc_shims("stopped", action_exit: 1, action_stdout: "start blew up") do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "krikri-fake-svc",
        "state"                   => "started",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_environment"            => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("start blew up\n")
    end
  end

  it "counts an upstart 'Job is already running' stderr as success" do
    with_openrc_shims("stopped", action_exit: 1, action_stderr: "init: Job is already running: krikri-fake-svc") do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "krikri-fake-svc",
        "state"                   => "started",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_environment"            => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
    end
  end
end

describe "service plugin - generic service module result shape" do
  it "reports name/enabled/state/changed with no msg and no status dict" do
    with_openrc_shims("stopped") do |env, log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "krikri-fake-svc",
        "state"                   => "started",
        "enabled"                 => "true",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_environment"            => env,
      })

      hash = result.as_h
      hash.has_key?("msg").must_equal(false)
      hash.has_key?("status").must_equal(false)
      result["name"].as_s.must_equal("krikri-fake-svc")
      result["enabled"].as_bool.must_equal(true)
      result["state"].as_s.must_equal("started")
      result["changed"].as_bool.must_equal(true)
      service_shape_calls(log).includes?("krikri-fake-svc start").must_equal(true)
    end
  end
end

describe "service plugin - sysvinit module routing" do
  it "fails a name with no init script using the sysvinit module's own fail_if_missing wording" do
    result = PluginSpecHelper.run("service", {
      "name"  => "krikri-no-such-svc",
      "state" => "started",
      "use"   => "sysvinit",
    })

    result["failed"].as_bool.must_equal(true)
    # basic.py's fail_if_missing over the module's empty extra: a trailing
    # ": " and no "host" (the generic service module's suffix).
    result["msg"].as_s.must_equal("Could not find the requested service krikri-no-such-svc: ")
  end

  it "reports the sysvinit module's name/changed/status shape under --check" do
    skip "no /etc/init.d/cron on this host" unless File.exists?("/etc/init.d/cron")
    result = PluginSpecHelper.run("service", {
      "name"                => "cron",
      "state"               => "started",
      "enabled"             => "true",
      "use"                 => "sysvinit",
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    hash = result.as_h
    # modules/sysvinit.py exits with {name, changed, status} - no
    # top-level enabled/state/msg, and one status entry per section.
    {"enabled", "state", "msg"}.each { |key| hash.has_key?(key).must_equal(false) }
    result["name"].as_s.must_equal("cron")
    status = result["status"].as_h
    status.has_key?("enabled").must_equal(true)
    status.has_key?("started").must_equal(true)
    # The top-level changed is the OR of the two sections' (the module's
    # `result['changed'] = service.changed | service.svc_change`).
    result["changed"].as_bool.must_equal(
      status["enabled"].as_h["changed"].as_bool || status["started"].as_h["changed"].as_bool
    )
    # Check mode ran no command, so the state entry carries only the
    # changed flag over null rc/stdout/stderr.
    started = status["started"].as_h
    started["rc"].raw.must_be_nil
    started["stdout"].raw.must_be_nil
    started["stderr"].raw.must_be_nil
  end
end
