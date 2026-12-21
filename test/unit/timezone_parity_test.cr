require "../minitest_helper"

# community.general.timezone 12.5.0 parity: alias-both warnings/overwrite,
# explicit-null planned filtering, systemd command/log/status/abort shapes
# and the nosystemd helper lookup ordering. The systemd tests use a fake
# timedatectl against scratch state files so no host timezone is changed.
private def timezone_parity_env(initial_tz : String = "America/New_York", initial_rtc : String = "no") : {Hash(String, String), String, String, String}
  base = PluginSpecHelper.tmp_path("timezone-parity-#{Random::Secure.hex(4)}")
  bin = File.join(base, "bin")
  Dir.mkdir_p(bin)
  state = File.join(base, "tdcstate")
  log = File.join(base, "tdclog")
  script = File.join(bin, "timedatectl")
  File.write(script, <<-'SH')
    #!/bin/sh
    [ -n "$FAKE_TDC_LOG" ] && printf '%s\n' "$*" >> "$FAKE_TDC_LOG"
    state="$FAKE_TDC_STATE"
    cmd="$1"
    case "$cmd" in
      "")
        exit "${FAKE_TDC_PROBE_RC:-0}" ;;
      status)
        if [ -n "$FAKE_TDC_STATUS_RC" ] && [ "$FAKE_TDC_STATUS_RC" != 0 ]; then printf '%s' "$FAKE_TDC_STATUS_ERR" >&2; exit "$FAKE_TDC_STATUS_RC"; fi
        if [ -n "$FAKE_TDC_STATUS_OVERRIDE" ]; then printf '%s' "$FAKE_TDC_STATUS_OVERRIDE"; exit 0; fi
        tz=$(cat "$state.tz" 2>/dev/null || echo America/New_York)
        rtc=$(cat "$state.rtc" 2>/dev/null || echo no)
        printf '               Local time: Tue 2026-12-20 22:00:00 UTC\n                Time zone: %s (EST, -0500)\n              RTC in local TZ: %s\n' "$tz" "$rtc"
        exit 0 ;;
      set-timezone)
        if [ -n "$FAKE_TDC_SET_RC" ] && [ "$FAKE_TDC_SET_RC" != 0 ]; then printf '%s' "$FAKE_TDC_SET_ERR" >&2; exit "$FAKE_TDC_SET_RC"; fi
        [ "${FAKE_TDC_NOOP_SET:-0}" = 1 ] || printf '%s' "$2" > "$state.tz"
        exit 0 ;;
      set-local-rtc)
        if [ -n "$FAKE_TDC_SET_RC" ] && [ "$FAKE_TDC_SET_RC" != 0 ]; then printf '%s' "$FAKE_TDC_SET_ERR" >&2; exit "$FAKE_TDC_SET_RC"; fi
        [ "${FAKE_TDC_NOOP_SET:-0}" = 1 ] || printf '%s' "$2" > "$state.rtc"
        exit 0 ;;
    esac
    exit 1
    SH
  File.chmod(script, 0o755)
  File.write("#{state}.tz", initial_tz)
  File.write("#{state}.rtc", initial_rtc)
  env = {
    "PATH"           => "#{bin}:/usr/bin:/bin",
    "FAKE_TDC_STATE" => state,
    "FAKE_TDC_LOG"   => log,
  }
  {env, state, log, bin}
end

private def timezone_parity_raw(params : Hash(String, JSON::Any), env : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run_raw("timezone", params, env: env)
end

private def timezone_parity_in_dirs?(name : String, dirs : Array(String)) : Bool
  dirs.any? do |dir|
    candidate = File.join(dir, name)
    File.exists?(candidate) && !File.directory?(candidate) && File::Info.executable?(candidate)
  end
end

describe "timezone plugin parity" do
  it "warns and lets rtc overwrite hwclock when both are given" do
    env, _state, _log, _bin = timezone_parity_env
    result = PluginSpecHelper.run("timezone", {
      "hwclock"             => "UTC",
      "rtc"                 => "local",
      "_ansible_check_mode" => "true",
    }, env: env)
    result["changed"].as_bool.must_equal(true)
    result["warnings"].as_a.map(&.as_s).must_equal(["Both option hwclock and its alias rtc are set."])
    result["diff"]["before"]["hwclock"].as_s.must_equal("UTC")
    result["diff"]["after"]["hwclock"].as_s.must_equal("local")
  end

  it "skips an explicit null name and rejects an explicit null hwclock choice" do
    env, _state, _log, _bin = timezone_parity_env
    null_name = timezone_parity_raw({
      "hwclock"             => JSON::Any.new("UTC"),
      "name"                => JSON::Any.new(nil),
      "_ansible_check_mode" => JSON::Any.new("true"),
    }, env)
    null_name["failed"]?.try(&.as_bool).must_be_nil
    null_name["changed"].as_bool.must_equal(false)
    null_name["diff"]["before"].as_h.keys.must_equal(["hwclock"])
    null_name["diff"]["after"]["hwclock"].as_s.must_equal("UTC")

    null_hwclock = timezone_parity_raw({
      "hwclock"             => JSON::Any.new(nil),
      "_ansible_check_mode" => JSON::Any.new("true"),
    }, env)
    null_hwclock["failed"].as_bool.must_equal(true)
    null_hwclock["msg"].as_s.must_equal("value of hwclock must be one of: local, UTC, got: None")
  end

  it "logs unquoted argv, caches status per phase and is idempotent" do
    env, state, log, bin = timezone_parity_env
    first = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC"}, env: env)
    first["changed"].as_bool.must_equal(true)
    first["msg"].as_s.must_equal("executed `#{bin}/timedatectl set-timezone Etc/UTC`")
    File.read("#{state}.tz").must_equal("Etc/UTC")
    File.read(log).lines.must_equal(["", "status", "set-timezone Etc/UTC", "status"])

    File.write(log, "")
    second = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC"}, env: env)
    second["changed"].as_bool.must_equal(false)
    second["msg"]?.must_be_nil
    second["diff"]["before"].as_h.must_equal(second["diff"]["after"].as_h)
    File.read(log).lines.must_equal(["", "status", "status"])
  end

  it "fails a systemd status command with run_command's shape" do
    env, _state, _log, bin = timezone_parity_env
    result = PluginSpecHelper.run("timezone", {"name" => "America/New_York"},
      env: env.merge({
        "FAKE_TDC_STATUS_RC"  => "1",
        "FAKE_TDC_STATUS_ERR" => "status boom\n",
      }))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("status boom")
    result["cmd"].as_s.must_equal("#{bin}/timedatectl status")
    result["rc"].as_i64.must_equal(1_i64)
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("status boom\n")
  end

  it "fails a systemd set command with run_command's shape" do
    env, _state, _log, bin = timezone_parity_env
    result = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC"},
      env: env.merge({
        "FAKE_TDC_SET_RC"  => "1",
        "FAKE_TDC_SET_ERR" => "set boom\n",
      }))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("set boom")
    result["cmd"].as_s.must_equal("#{bin}/timedatectl set-timezone Etc/UTC")
    result["rc"].as_i64.must_equal(1_i64)
    result["stderr"].as_s.must_equal("set boom\n")
  end

  it "crashes on an unparseable timedatectl status like Python" do
    env, _state, _log, _bin = timezone_parity_env
    result = PluginSpecHelper.run("timezone", {"name" => "America/New_York"},
      env: env.merge({"FAKE_TDC_STATUS_OVERRIDE" => "weird output\n"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: 'NoneType' object has no attribute 'group'")
  end

  it "formats the still-not-desired-state abort with Python dict reprs" do
    env, _state, _log, bin = timezone_parity_env
    result = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC"},
      env: env.merge({"FAKE_TDC_NOOP_SET" => "1"}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Error message:\n" \
      "still not desired state, though changes have made - planned: {'name': 'Etc/UTC'}, after: {'name': 'America/New_York'}\n" \
      "Other message(s):\n" \
      "executed `#{bin}/timedatectl set-timezone Etc/UTC`")
  end

  it "checks the zone before resolving nosystemd cp and reports the appended sbin dirs" do
    env, _state, _log, _bin = timezone_parity_env
    empty = PluginSpecHelper.tmp_path("timezone-parity-empty-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(empty)
    bad_zone = PluginSpecHelper.run("timezone", {"name" => "Krikri/NoSuchZone", "_ansible_check_mode" => "true"},
      env: env.merge({"PATH" => empty}))
    bad_zone["msg"].as_s.must_equal("Error message:\ngiven timezone \"Krikri/NoSuchZone\" is not available")

    missing_cp = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC", "_ansible_check_mode" => "true"},
      env: env.merge({"PATH" => empty}))
    missing_cp["msg"].as_s.starts_with?(%(Failed to find required executable "cp" in paths: #{empty}:)).must_equal(true)
  end

  it "requires hwclock for a name-only nosystemd task after cp" do
    sbin_dirs = ["/sbin", "/usr/sbin", "/usr/local/sbin"].select { |dir| Dir.exists?(dir) }
    skip "host has hwclock in a sbin dir" if timezone_parity_in_dirs?("hwclock", sbin_dirs)
    env, _state, _log, _bin = timezone_parity_env
    bin = PluginSpecHelper.tmp_path("timezone-parity-cp-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(bin)
    cp = File.join(bin, "cp")
    File.write(cp, "#!/bin/sh\nexit 0\n")
    File.chmod(cp, 0o755)
    skip "host has timedatectl in a sbin dir" if timezone_parity_in_dirs?("timedatectl", sbin_dirs)
    result = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC", "_ansible_check_mode" => "true"},
      env: env.merge({"PATH" => bin}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "hwclock" in paths: #{bin}:)).must_equal(true)
  end

  it "requires ln after cp/hwclock in the Debian nosystemd branch" do
    sbin_dirs = ["/sbin", "/usr/sbin", "/usr/local/sbin"].select { |dir| Dir.exists?(dir) }
    skip "host has ln in a sbin dir" if timezone_parity_in_dirs?("ln", sbin_dirs)
    skip "host has timedatectl in a sbin dir" if timezone_parity_in_dirs?("timedatectl", sbin_dirs)
    env, _state, _log, _bin = timezone_parity_env
    bin = PluginSpecHelper.tmp_path("timezone-parity-ln-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(bin)
    ["cp", "hwclock", "dpkg-reconfigure"].each do |name|
      script = File.join(bin, name)
      File.write(script, "#!/bin/sh\nexit 0\n")
      File.chmod(script, 0o755)
    end
    result = PluginSpecHelper.run("timezone", {"name" => "Etc/UTC", "_ansible_check_mode" => "true"},
      env: env.merge({"PATH" => bin}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "ln" in paths: #{bin}:)).must_equal(true)
  end
end
