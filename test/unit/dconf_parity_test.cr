require "../minitest_helper"

# community.general.dconf 12.5.0 parity: value coercion, required_if
# key-presence, GLib Variant.parse equality rules and failure shapes.
# Every test runs the plugin against a fake dconf so the developer's dconf
# database and D-Bus session are never touched.
private def dconf_parity_env : {Hash(String, String), String, String}
  base = PluginSpecHelper.tmp_path("dconf-parity-#{Random::Secure.hex(4)}")
  bin = File.join(base, "bin")
  state = File.join(base, "state")
  Dir.mkdir_p(bin)
  Dir.mkdir_p(state)
  log = File.join(base, "log")
  dconf = File.join(bin, "dconf")
  File.write(dconf, <<-'SH')
    #!/bin/sh
    [ -n "$FAKE_DCONF_LOG" ] && printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$FAKE_DCONF_LOG"
    key="$2"
    file="$FAKE_DCONF_STATE_DIR/$(printf '%s' "$key" | tr '/' '_')"
    case "$1" in
      read)
        if [ -n "$FAKE_DCONF_READ_RC" ] && [ "$FAKE_DCONF_READ_RC" != 0 ]; then printf '%s' "$FAKE_DCONF_READ_ERR" >&2; exit "$FAKE_DCONF_READ_RC"; fi
        [ -f "$file" ] && cat "$file"; exit 0 ;;
      write)
        if [ -n "$FAKE_DCONF_WRITE_RC" ] && [ "$FAKE_DCONF_WRITE_RC" != 0 ]; then printf '%s' "$FAKE_DCONF_WRITE_ERR" >&2; exit "$FAKE_DCONF_WRITE_RC"; fi
        printf '%s\n' "$3" > "$file"; exit 0 ;;
      reset)
        if [ -n "$FAKE_DCONF_RESET_RC" ] && [ "$FAKE_DCONF_RESET_RC" != 0 ]; then printf '%s' "$FAKE_DCONF_RESET_ERR" >&2; exit "$FAKE_DCONF_RESET_RC"; fi
        rm -f "$file"; exit 0 ;;
    esac
    SH
  File.write(File.join(bin, "dbus-send"), "#!/bin/sh\nexit \"${FAKE_DBUS_SEND_RC:-0}\"\n")
  File.write(File.join(bin, "dbus-run-session"), <<-SH)
    #!/bin/sh
    if [ "${FAKE_DBUS_RUN_RC:-0}" != 0 ]; then printf '%s' "${FAKE_DBUS_RUN_ERR:-}" >&2; exit "$FAKE_DBUS_RUN_RC"; fi
    exec "$@"
    SH
  [dconf, File.join(bin, "dbus-send"), File.join(bin, "dbus-run-session")].each do |path|
    File.chmod(path, 0o755)
  end
  env = {
    "PATH"                 => "#{bin}:/usr/bin:/bin",
    "FAKE_DCONF_STATE_DIR" => state,
    "FAKE_DCONF_LOG"       => log,
  }
  {env, state, log}
end

private def dconf_parity_raw(params : Hash(String, JSON::Any), env : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run_raw("dconf", params, env: env)
end

private def dconf_parity_str_params(key : String, value : String, extra : Hash(String, String) = {} of String => String) : Hash(String, JSON::Any)
  params = {
    "key"   => JSON::Any.new(key),
    "value" => JSON::Any.new(value),
  }
  extra.each { |name, item| params[name] = JSON::Any.new(item) }
  params
end

describe "dconf plugin parity" do
  it "accepts an explicit null value as present and omits the value argv" do
    env, _state, log = dconf_parity_env
    result = dconf_parity_raw({
      "key"   => JSON::Any.new("/k"),
      "value" => JSON::Any.new(nil),
    }, env)
    result["changed"].as_bool.must_equal(true)
    result["failed"]?.try(&.as_bool).must_be_nil
    lines = File.read(log).lines
    lines.must_equal(["read|/k|", "write|/k|"])
  end

  it "crashes like GLib when a null value is compared against an existing key" do
    env, state, _log = dconf_parity_env
    File.write(File.join(state, "_has"), "true\n")
    result = dconf_parity_raw({
      "key"                 => JSON::Any.new("/has"),
      "value"               => JSON::Any.new(nil),
      "_ansible_check_mode" => JSON::Any.new("true"),
    }, env)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: Argument 1 does not allow None as a value")
  end

  it "coerces booleans and containers to Python str spellings" do
    env, _state, log = dconf_parity_env
    runs = [
      {"/b", JSON::Any.new(false), "write|/b|false"},
      {"/l", JSON::Any.new([JSON::Any.new("a"), JSON::Any.new("b")]), "write|/l|['a', 'b']"},
      {"/lm", JSON::Any.new([JSON::Any.new("a"), JSON::Any.new(1_i64), JSON::Any.new(true)]), "write|/lm|['a', 1, True]"},
      {"/d", JSON::Any.new({"a" => JSON::Any.new(1_i64)}), "write|/d|{'a': 1}"},
    ]
    runs.each do |(key, value, _expected)|
      result = dconf_parity_raw({
        "key"   => JSON::Any.new(key.as(String)),
        "value" => value,
      }, env)
      result["changed"].as_bool.must_equal(true)
    end
    File.read(log).lines.must_equal([
      "read|/b|", "write|/b|false",
      "read|/l|", "write|/l|['a', 'b']",
      "read|/lm|", "write|/lm|['a', 1, True]",
      "read|/d|", "write|/d|{'a': 1}",
    ])
  end

  it "compares GVariant values with GLib's parse rules" do
    env, state, _log = dconf_parity_env
    cases = [
      {"true", "true", false},
      {"boolean true", "true", false},
      {"5", "5", false},
      {"uint32 5", "5", false},
      {"uint32 5", "int32 5", false},
      {"5", "uint32 5", false},
      {"1.5", "1.50", false},
      {"1.5", "1", true},
      {"1.0", "1", false},
      {"1.0", "1.", false},
      {"0.5", ".5", false},
      {"1e3", "1000.0", false},
      {"0.0", "-0.0", true},
      {"'hi'", "'hi'", false},
      {"'hi'", "\"hi\"", false},
      {"'hi'", "hi", true},
      {"'caf\\u00e9'", "'café'", false},
      {"'A'", "'\\u0041'", false},
      {"'a\\nb'", "'a\nb'", false},
      {"[]", "@as []", true},
      {"010", "8", false},
      {"0x10", "16", false},
      {"5", "+5", false},
      {"[1, 2]", "[1,2]", false},
      {"[1, 2]", "[2,1]", true},
      {"[1.0, 2.0]", "[1, 2]", false},
      {"[uint32 1, 2]", "[1, 2]", false},
      {"[1, 2]", "[1, 2,]", true},
      {"[1, 2]", "[1, 'a']", true},
      {"('a', 1)", "('a',1)", false},
      {"(1,)", "( 1 , )", false},
      {"(1,)", "(1)", true},
      {"(1, 2)", "(1, 2,)", true},
      {"{'a': 1}", "{'a':1}", false},
      {"{'a': 1, 'b': 2}", "{'b': 2, 'a': 1}", true},
      {"@a{si} {}", "{}", false},
      {"@ms nothing", "nothing", false},
      {"4294967295", "uint32 4294967295", true},
      {"uint32 4294967295", "4294967295", false},
    ]
    cases.each do |(canonical, user, changed)|
      File.write(File.join(state, "_k"), "#{canonical}\n")
      result = dconf_parity_raw({
        "key"                 => JSON::Any.new("/k"),
        "value"               => JSON::Any.new(user),
        "_ansible_check_mode" => JSON::Any.new("true"),
      }, env)
      result["failed"]?.try(&.as_bool).must_be_nil("canonical=#{canonical.inspect} user=#{user.inspect} failed")
      result["changed"].as_bool.must_equal(changed, "canonical=#{canonical.inspect} user=#{user.inspect}")
    end
  end

  it "keeps dconf failure result fields out/err and dbus-run-session error" do
    env, state, _log = dconf_parity_env
    read_failure = PluginSpecHelper.run_raw("dconf", {
      "key"   => JSON::Any.new("/rf"),
      "state" => JSON::Any.new("read"),
    }, env: env.merge({
      "FAKE_DCONF_READ_RC"  => "1",
      "FAKE_DCONF_READ_ERR" => "read boom\n",
    }))
    read_failure["failed"].as_bool.must_equal(true)
    read_failure["msg"].as_s.must_equal("dconf failed while reading the value with error: read boom\n")
    read_failure["out"].as_s.must_equal("")
    read_failure["err"].as_s.must_equal("read boom\n")

    write_failure = dconf_parity_raw(dconf_parity_str_params("/wf", "v"), env.merge({
      "FAKE_DCONF_WRITE_RC"  => "1",
      "FAKE_DCONF_WRITE_ERR" => "write boom\n",
    }))
    write_failure["failed"].as_bool.must_equal(true)
    write_failure["msg"].as_s.must_equal("dconf failed while writing key /wf, value v with error: write boom\n")
    write_failure["out"].as_s.must_equal("")
    write_failure["err"].as_s.must_equal("write boom\n")

    File.write(File.join(state, "_eq"), "true\n")
    reset_failure = PluginSpecHelper.run_raw("dconf", {
      "key"   => JSON::Any.new("/eq"),
      "state" => JSON::Any.new("absent"),
    }, env: env.merge({
      "FAKE_DCONF_RESET_RC"  => "1",
      "FAKE_DCONF_RESET_ERR" => "reset boom\n",
    }))
    reset_failure["failed"].as_bool.must_equal(true)
    reset_failure["msg"].as_s.must_equal("dconf failed while resetting the value with error: reset boom\n")

    dbus_failure = dconf_parity_raw(dconf_parity_str_params("/wf2", "v"), env.merge({
      "FAKE_DBUS_SEND_RC" => "1",
      "FAKE_DBUS_RUN_RC"  => "127",
      "FAKE_DBUS_RUN_ERR" => "no bus\n",
    }))
    dbus_failure["failed"].as_bool.must_equal(true)
    dbus_failure["msg"].as_s.must_equal("Failed to run passed-in command, dbus-run-session faced an internal error: no bus\n")
  end

  it "fails a missing dconf binary with get_bin_path's wording" do
    env, _state, _log = dconf_parity_env
    empty = PluginSpecHelper.tmp_path("dconf-parity-empty-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(empty)
    result = PluginSpecHelper.run_raw("dconf", {
      "key"   => JSON::Any.new("/x"),
      "state" => JSON::Any.new("read"),
    }, env: env.merge({"PATH" => empty}))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.starts_with?(%(Failed to find required executable "dconf" in paths: #{empty}:)).must_equal(true)
  end
end
