require "../minitest_helper"
require "file_utils"

# Proactive parameter-coverage pass for the service module's remaining
# real-Ansible options: arguments, pattern, sleep (plus runlevel's
# under-systemd ignore, which the action plugin lumps in with them).
#
# All three are documented `service:` options, but on a systemd-managed
# host Ansible's service ACTION plugin
# (the Ansible module, UNUSED_PARAMS['systemd']) strips
# each one that was given and warns `Ignoring "<param>" as it is not
# used in "systemd"` before the systemd module ever sees it.
# Live-verified against ansible-core 2.19.4 on this systemd machine:
#   service: {name: cron, state: started, arguments: "--test-arg",
#             sleep: 5, pattern: "cron"}
# succeeds normally and carries all three warnings in the fixed
# pattern/runlevel/sleep/arguments order.
#
# The plugin talks to the host only through #remote_exec, so every
# example here runs against REAL shim binaries (a fake systemctl /
# service / rc-service first on PATH via the plugin's `_environment`
# seam, as the apt param-coverage spec does) and asserts on the
# argument lines those shims log - the systemd no-op behavior, the
# exact warning texts, and the SysV/OpenRC command construction are
# genuinely executed, not shape-matched. The SysV examples need an init
# script to exist for the requested name (the plugin's fail_if_missing
# probes the real /etc/init.d) and guard on /etc/init.d/cron, which
# every Debian-family machine this suite runs on has.

# Writes shim `systemctl`/`service`/`rc-service` binaries that log one
# line per invocation ("$@", arguments only) and yields the
# `_environment` blob plus the log path. The shim dir comes first on
# PATH, ahead of the plugin's own extra bin dirs, so detection and
# dispatch both pick the shims up.
private def with_service_shims(load_state : String, active_state : String, actions_exit : Int32 = 0, actions_stderr : String = "", &)
  dir = File.join(Dir.tempdir, "krikri-service-param-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)

  File.write(File.join(dir, "systemctl"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      show)
        printf 'LoadState=%s\nActiveState=%s\n' "$KRIKRI_LOAD_STATE" "$KRIKRI_ACTIVE_STATE"
        ;;
      *)
        [ -n "$KRIKRI_ACTION_STDERR" ] && printf '%s\n' "$KRIKRI_ACTION_STDERR" >&2
        exit $KRIKRI_ACTION_EXIT
        ;;
    esac
  SHIM

  File.write(File.join(dir, "service"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    exit 0
  SHIM

  # The engine implements Ansible's in-process restart sleep as a
  # `sleep N` shellout, so a shim makes it observable in the same log
  # (and keeps the spec fast - no real sleeping).
  File.write(File.join(dir, "sleep"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "sleep $@" >> "$KRIKRI_SVC_CALLS"
  SHIM

  File.write(File.join(dir, "rc-service"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      status) echo " * status: started" ;;
    esac
    exit 0
  SHIM

  %w[systemctl service rc-service sleep].each do |shim|
    File.chmod(File.join(dir, shim), 0o755)
  end

  env = {
    "PATH"                 => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS"     => log,
    "KRIKRI_LOAD_STATE"    => load_state,
    "KRIKRI_ACTIVE_STATE"  => active_state,
    "KRIKRI_ACTION_EXIT"   => actions_exit.to_s,
    "KRIKRI_ACTION_STDERR" => actions_stderr,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(dir) if dir
end

private def read_calls(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

# The plugin's init-script probe tests the REAL /etc/init.d (real's
# sysv_exists does os.access X_OK on /etc/init.d/<unit>), so the positive
# cases need a name that is an executable init script on this host.
# console-setup.sh / keyboard-setup.sh are the Debian-family init scripts
# systemd typically has no unit for (LoadState=not-found); the shim
# decides the LoadState the plugin sees, so only the file's existence is
# host-dependent.
private def init_script_only_service : String?
  %w[console-setup.sh keyboard-setup.sh].each do |name|
    return name if File::Info.executable?(File.join("/etc/init.d", name))
  end
  nil
end

# Same shim layout as with_service_shims, but the systemctl UNIT
# actions (anything but the `show` status probe) exit 1 with a fake
# stderr - for asserting the failure-wording the plugin wraps around
# them (ansible's systemd_service.py "Unable to %s service %s: %s").
private def with_failing_service_shims(&)
  dir = File.join(Dir.tempdir, "krikri-service-fail-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)

  File.write(File.join(dir, "systemctl"), <<-'SHIM'.lstrip)
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      show)
        printf 'LoadState=loaded\nActiveState=inactive\n'
        ;;
      *)
        echo "Job for krikri-fake-svc.service failed because the control process exited with error code." >&2
        exit 1
        ;;
    esac
  SHIM

  %w[systemctl].each do |shim|
    File.chmod(File.join(dir, shim), 0o755)
  end

  env = {
    "PATH"             => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS" => log,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(dir) if dir
end

SYSTEMD_PATTERN_WARNING   = "Ignoring \"pattern\" as it is not used in \"systemd\""
SYSTEMD_SLEEP_WARNING     = "Ignoring \"sleep\" as it is not used in \"systemd\""
SYSTEMD_ARGUMENTS_WARNING = "Ignoring \"arguments\" as it is not used in \"systemd\""

describe "service plugin - parameter coverage" do
  describe "systemd-managed host (Ansible's UNUSED_PARAMS behavior)" do
    it "accepts arguments:/pattern:/sleep:, changes nothing, and emits Ansible's exact warnings" do
      with_service_shims("loaded", "active") do |env, log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-fake-svc",
          "state"        => "started",
          "arguments"    => "--test-arg",
          "sleep"        => "5",
          "pattern"      => "krikri",
          "use"          => "systemd",
          "_environment" => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        warnings = result["warnings"].as_a.map(&.as_s)
        warnings.must_equal([
          SYSTEMD_PATTERN_WARNING,
          SYSTEMD_SLEEP_WARNING,
          SYSTEMD_ARGUMENTS_WARNING,
        ])

        # The params never reach systemctl: the only invocation is the
        # status probe, with none of the given values anywhere in it.
        calls = read_calls(log)
        calls.size.must_equal(1)
        calls.first.starts_with?("show krikri-fake-svc").must_equal(true)
        calls.join("\n").wont_include("--test-arg")
      end
    end

    it "carries the warnings on a failure result too, like Ansible's action plugin ordering" do
      with_service_shims("not-found", "inactive") do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-nope-svc",
          "state"        => "started",
          "sleep"        => "5",
          "use"          => "systemd",
          "_environment" => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Could not find the requested service krikri-nope-svc: host")
        result["warnings"].as_a.map(&.as_s).must_equal([SYSTEMD_SLEEP_WARNING])
      end
    end

    it "emits no warning when none of the systemd-unused params are given" do
      with_service_shims("loaded", "active") do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-fake-svc",
          "state"        => "started",
          "use"          => "systemd",
          "_environment" => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result.as_h.has_key?("warnings").must_equal(false)
      end
    end

    # daemon_reload is not a documented `service:` option, but real
    # Ansible accepts it: the action plugin dispatches to the systemd
    # module, whose run() runs `systemctl daemon-reload` FIRST - before
    # its `systemctl show` and any enable/start - and it neither warns
    # nor counts as changed (evrardjp.keepalived's "Ensuring keepalived
    # is enabled and started").
    it "runs daemon-reload before the status probe and start, with no warning and changed: false" do
      with_service_shims("loaded", "inactive") do |env, log|
        result = PluginSpecHelper.run("service", {
          "name"          => "krikri-fake-svc",
          "state"         => "started",
          "daemon_reload" => "true",
          "use"           => "systemd",
          "_environment"  => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result.as_h.has_key?("warnings").must_equal(false)

        calls = read_calls(log)
        reload = calls.index { |call| call.starts_with?("daemon-reload") }
        show = calls.index { |call| call.starts_with?("show krikri-fake-svc") }
        start = calls.index { |call| call.starts_with?("start krikri-fake-svc") }
        reload.wont_be_nil
        show.wont_be_nil
        start.wont_be_nil
        (reload.not_nil! < show.not_nil!).must_equal(true)
        (show.not_nil! < start.not_nil!).must_equal(true)
      end
    end

    it "reports changed: false when the service is already started (daemon-reload alone never changes)" do
      with_service_shims("loaded", "active") do |env, log|
        result = PluginSpecHelper.run("service", {
          "name"          => "krikri-fake-svc",
          "state"         => "started",
          "daemon_reload" => "true",
          "use"           => "systemd",
          "_environment"  => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(false)
        result.as_h.has_key?("warnings").must_equal(false)
        read_calls(log).join("\n").must_include("daemon-reload")
      end
    end
  end

  describe "non-systemd managers (Ansible gives the params real effect there)" do
    it "does not emit the systemd warnings when use: sysvinit is pinned" do
      skip "no /etc/init.d/cron on this host" unless File.exists?("/etc/init.d/cron")
      with_service_shims("loaded", "active") do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"                => "cron",
          "state"               => "started",
          "use"                 => "sysvinit",
          "_ansible_check_mode" => "true",
          "_environment"        => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result.as_h.has_key?("warnings").must_equal(false)
      end
    end

    it "runs the init script directly with arguments: for the sysvinit module's stop/start restart" do
      dir = File.join(Dir.tempdir, "krikri-sysvinit-args-#{Random.rand(1_000_000)}")
      FileUtils.mkdir_p(dir)
      script = File.join(dir, "fake-init")
      log = File.join(dir, "calls.log")
      File.write(script, "#!/bin/sh\necho \"$*\" >> \"#{log}\"\nexit 0\n")
      File.chmod(script, 0o755)
      result = PluginSpecHelper.run("service", {
        "name"      => script,
        "pattern"   => "/",
        "state"     => "restarted",
        "arguments" => "--my-flag",
        "sleep"     => "0",
        "use"       => "sysvinit",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      calls = File.exists?(log) ? File.read_lines(log) : [] of String
      calls.must_equal(["stop --my-flag", "start --my-flag"])
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "appends arguments: to the OpenRC command form" do
      with_service_shims("loaded", "active") do |env, log|
        result = PluginSpecHelper.run("service", {
          "name"                    => "krikri-fake-svc",
          "state"                   => "restarted",
          "arguments"               => "--my-flag",
          "use"                     => "openrc",
          "_service_bins_from_path" => "true",
          "_service_no_systemd"     => "true",
          "_environment"            => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        calls = read_calls(log)
        calls.must_include("krikri-fake-svc restart --my-flag")
        # No sleep call: Ansible's OpenRC restart is native, no
        # stop-then-start split to sleep between.
        calls.join("\n").wont_include("sleep ")
      end
    end
  end

  # Real systemd_service.py wraps every failed systemctl unit action in
  # "Unable to %s service %s: %s" - state branch with (action, unit,
  # err), enabled branch with (action, unit, out + err). The plugin
  # previously said "Failed to start service:" / "Failed to restart
  # service:" (Oefenweb.rstudio_server round 1300029 surfaced both
  # wordings side by side: real's start task vs krikri's restart
  # handler).
  describe "systemd failure wording (systemd_service.py: Unable to %s service %s)" do
    it "uses Unable-to wording with the unit name on a failed state: started" do
      with_failing_service_shims do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-fake-svc",
          "state"        => "started",
          "use"          => "systemd",
          "_environment" => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "Unable to start service krikri-fake-svc: Job for krikri-fake-svc.service failed because the control process exited with error code.\n"
        )
      end
    end

    # The shim unit is inactive, and Ansible starts (not restarts) an
    # inactive unit for state: restarted, so the failure says "start".
    it "uses Unable-to wording with the unit name on a failed state: restarted" do
      with_failing_service_shims do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-fake-svc",
          "state"        => "restarted",
          "use"          => "systemd",
          "_environment" => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "Unable to start service krikri-fake-svc: Job for krikri-fake-svc.service failed because the control process exited with error code.\n"
        )
      end
    end

    it "uses Unable-to wording with stdout AND stderr on a failed enabled: yes" do
      with_failing_service_shims do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => "krikri-fake-svc",
          "enabled"      => "true",
          "use"          => "systemd",
          "_environment" => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal(
          "Unable to enable service krikri-fake-svc: Job for krikri-fake-svc.service failed because the control process exited with error code.\n"
        )
      end
    end
  end

  # The systemd module warns (module.warn) for EVERY task carrying a name
  # that resolves only as a SysV init script while systemd has no loadable
  # unit for it (its `is_initd and not is_systemd` check, before any
  # enabled/state handling and check mode included). netzwirt.nexus-oss
  # trips it for real: the role plants /etc/init.d/nexus with plain cp and
  # its start handler then prints this warning and fails - the warning line
  # was the whole byte diff between the engines' outputs (issue #851).
  describe "init-script-only service (systemd module's is_initd warning)" do
    it "warns when the unit resolves only as an init script, and still starts it" do
      name = init_script_only_service
      skip "no init-script-only service on this host" unless name
      with_service_shims("not-found", "inactive") do |env, log|
        result = PluginSpecHelper.run("service", {
          "name"         => name,
          "state"        => "started",
          "use"          => "systemd",
          "_environment" => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result["changed"].as_bool.must_equal(true)
        result["warnings"].as_a.map(&.as_s).must_equal([
          "The service (#{name}) is actually an init script but the system is managed by systemd",
        ])
        read_calls(log).must_include("start #{name}")
      end
    end

    it "does not warn when systemd knows the unit alongside the init script" do
      name = init_script_only_service
      skip "no init-script-only service on this host" unless name
      with_service_shims("loaded", "active") do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => name,
          "state"        => "started",
          "use"          => "systemd",
          "_environment" => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        result.as_h.has_key?("warnings").must_equal(false)
      end
    end

    # module.warn() precedes whatever exit the module takes, so the
    # warning rides a failing start as well - and after the action
    # plugin's controller-side "Ignoring ..." warnings, which real prints
    # while the module runs, before the module's own warn surfaces.
    it "carries the warning on a failed start, after the unused-param warnings" do
      name = init_script_only_service
      skip "no init-script-only service on this host" unless name
      with_service_shims("not-found", "inactive", actions_exit: 1, actions_stderr: "start failed") do |env, _log|
        result = PluginSpecHelper.run("service", {
          "name"         => name,
          "state"        => "started",
          "sleep"        => "5",
          "use"          => "systemd",
          "_environment" => env,
        })

        result["failed"].as_bool.must_equal(true)
        result["msg"].as_s.must_equal("Unable to start service #{name}: start failed\n")
        result["warnings"].as_a.map(&.as_s).must_equal([
          SYSTEMD_SLEEP_WARNING,
          "The service (#{name}) is actually an init script but the system is managed by systemd",
        ])
      end
    end
  end
end
