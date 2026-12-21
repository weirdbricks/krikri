require "../minitest_helper"
require "file_utils"

# Issue #3153 regressions from the byte-to-byte ansible.builtin.service
# audit: generic service module check-mode early exits, OpenRC crashed
# zap / rc-update convergence, generic-systemd status/failure wording,
# generic systemd restart semantics and systemctl CLI flags. The shims
# live under each test's temp dir; the probe seams pin PATH-order binary
# lookup and the modeled host manager without disturbing the real one.
private def with_service_audit_shims(files : Hash(String, String), extra_env : Hash(String, String) = {} of String => String, &)
  dir = File.join(Dir.tempdir, "krikri-service-audit-#{Random.rand(1_000_000)}")
  log = File.join(dir, "calls.log")
  FileUtils.mkdir_p(dir)
  files.each do |name, body|
    path = File.join(dir, name)
    File.write(path, body.lstrip)
    File.chmod(path, 0o755)
  end
  env = {
    "PATH"             => "#{dir}:/usr/bin:/bin",
    "KRIKRI_SVC_CALLS" => log,
  }.merge(extra_env)
  yield env.to_json, log
ensure
  FileUtils.rm_rf(dir) if dir
end

private def service_audit_calls(log : String) : Array(String)
  File.exists?(log) ? File.read_lines(log) : [] of String
end

private def generic_systemctl_shim(show_out : String, show_rc : Int32 = 0, show_err : String = "", enabled_out : String = "enabled", enabled_rc : Int32 = 0) : String
  <<-SHIM
    #!/bin/sh
    echo "$@" >> "$KRIKRI_SVC_CALLS"
    case "$1" in
      show)
        printf '%b' "#{show_out}"
        printf '%b' "#{show_err}" >&2
        exit #{show_rc}
        ;;
      is-enabled)
        printf '%b' "#{enabled_out}"
        exit #{enabled_rc}
        ;;
      *)
        exit 0
        ;;
    esac
    SHIM
end

describe "service plugin - issue 3153 audit regressions" do
  it "generic systemd enabled-only does not run show or fail a missing unit" do
    shim = generic_systemctl_shim("", show_rc: 9, enabled_out: "disabled\n", enabled_rc: 1)
    with_service_audit_shims({"systemctl" => shim}) do |env, log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "enabled"                 => "true",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_environment"            => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["name"].as_s.must_equal("fake-svc")
      result["enabled"].as_bool.must_equal(true)
      calls = service_audit_calls(log)
      calls.must_equal(["is-enabled fake-svc", "enable fake-svc"])
    end
  end

  it "generic service check mode state change exits with the module's tiny shape" do
    shim = generic_systemctl_shim("LoadState=loaded\\nActiveState=inactive\\n")
    with_service_audit_shims({"systemctl" => shim}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "started",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_ansible_check_mode"     => "true",
        "_environment"            => env,
      })

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("service state changed")
      result.as_h.has_key?("name").must_equal(false)
      result.as_h.has_key?("state").must_equal(false)
    end
  end

  it "generic service check mode enabled change exits with only changed" do
    shim = generic_systemctl_shim("LoadState=loaded\\nActiveState=active\\n", enabled_out: "disabled\\n", enabled_rc: 1)
    with_service_audit_shims({"systemctl" => shim}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "enabled"                 => "true",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_ansible_check_mode"     => "true",
        "_environment"            => env,
      })

      keys = result.as_h.keys
      keys.sort!
      keys.must_equal(["changed"])
      result["changed"].as_bool.must_equal(true)
    end
  end

  it "generic service check mode early exit keeps alias warnings" do
    shim = generic_systemctl_shim("LoadState=loaded\\nActiveState=inactive\\n")
    with_service_audit_shims({"systemctl" => shim}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "started",
        "arguments"               => "--one",
        "args"                    => "--two",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_ansible_check_mode"     => "true",
        "_environment"            => env,
      })

      result["msg"].as_s.must_equal("service state changed")
      result["warnings"].as_a.map(&.as_s).must_equal(["Both option arguments and its alias args are set."])
    end
  end

  it "generic systemd status failure and missing ActiveState wording" do
    shim = generic_systemctl_shim("", show_rc: 1, show_err: "show-broken\\n")
    with_service_audit_shims({"systemctl" => shim}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "started",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_environment"            => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failure 1 running systemctl show for 'fake-svc': show-broken\n")
    end

    shim2 = generic_systemctl_shim("LoadState=loaded\\nSubState=dead\\n")
    with_service_audit_shims({"systemctl" => shim2}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "started",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_environment"            => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No ActiveState value in systemctl show output for 'fake-svc'")
    end
  end

  it "generic systemd restart stops then starts with arguments, never restart" do
    shim = generic_systemctl_shim("LoadState=loaded\\nActiveState=active\\n")
    with_service_audit_shims({"systemctl" => shim}) do |env, log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "restarted",
        "arguments"               => "--myarg",
        "use"                     => "service",
        "_service_bins_from_path" => "true",
        "_service_force_systemd"  => "true",
        "_environment"            => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["state"].as_s.must_equal("started")
      service_audit_calls(log).must_equal([
        "show fake-svc",
        "stop fake-svc --myarg",
        "start fake-svc --myarg",
      ])
    end
  end

  it "OpenRC start zaps a crashed service before starting it" do
    rc_service = <<-SHIM
      #!/bin/sh
      echo "$@" >> "$KRIKRI_SVC_CALLS"
      if [ "$2" = status ]; then
        echo " * status: stopped"
        echo "crashed" >&2
        exit 0
      fi
      exit 0
      SHIM
    rc_update = "#!/bin/sh\necho \"rc-update $@\" >> \"$KRIKRI_SVC_CALLS\"\nexit 0\n"
    with_service_audit_shims({"rc-service" => rc_service, "rc-update" => rc_update}) do |env, log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "state"                   => "started",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_environment"            => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      calls = service_audit_calls(log)
      calls.must_equal([
        "fake-svc status",
        "fake-svc status",
        "fake-svc zap",
        "fake-svc start",
      ])
    end
  end

  it "OpenRC rc-update show with no entry needs enabling in check mode" do
    rc_service = "#!/bin/sh\nif [ \"$2\" = status ]; then echo ' * status: stopped'; fi\nexit 0\n"
    rc_update = "#!/bin/sh\nexit 0\n"
    with_service_audit_shims({"rc-service" => rc_service, "rc-update" => rc_update}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "enabled"                 => "true",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_ansible_check_mode"     => "true",
        "_environment"            => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("name").must_equal(false)
    end

    with_service_audit_shims({"rc-service" => rc_service, "rc-update" => rc_update}) do |env, _log|
      result = PluginSpecHelper.run("service", {
        "name"                    => "fake-svc",
        "enabled"                 => "false",
        "use"                     => "openrc",
        "_service_bins_from_path" => "true",
        "_service_no_systemd"     => "true",
        "_ansible_check_mode"     => "true",
        "_environment"            => env,
      })

      result["changed"].as_bool.must_equal(false)
      result["name"].as_s.must_equal("fake-svc")
      result["enabled"].as_bool.must_equal(false)
    end
  end

  it "systemd module passes scope, no-block and force flags to every systemctl call" do
    shim = <<-SHIM
      #!/bin/sh
      echo "$@" >> "$KRIKRI_SVC_CALLS"
      case "$1 $2 $3 $4 $5" in
        *" show "*)
          printf 'LoadState=loaded\\nActiveState=inactive\\n'
          ;;
      esac
      exit 0
      SHIM
    with_service_audit_shims({"systemctl" => shim}) do |env, log|
      result = PluginSpecHelper.run("service", {
        "name"         => "fake-svc",
        "state"        => "started",
        "scope"        => "user",
        "no_block"     => "true",
        "force"        => "true",
        "use"          => "systemd",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      service_audit_calls(log).must_equal([
        "--user --no-block --force show fake-svc",
        "--user --no-block --force start fake-svc",
      ])
    end
  end
end
