require "../minitest_helper"

# community.general.yum_versionlock argument-validation order: real
# AnsibleModule validates required/choices at construction, BEFORE the
# module resolves the yum binary or runs `yum versionlock list` - so an
# invalid invocation fails with the argument-spec message even on a host
# without yum (same order the dnf_versionlock sibling implements, see
# alternatives_validation_spec.cr's own block).
describe "yum_versionlock validation order" do
  it "fails with the required-arguments message when name is missing" do
    result = PluginSpecHelper.run("yum_versionlock", {"state" => "present"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "fails with the choices message for an invalid state, before the yum binary check" do
    result = PluginSpecHelper.run("yum_versionlock", {
      "name"  => "bash",
      "state" => "krikri_state",
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, got: krikri_state")
  end

  it "fails the choices check for a numeric state (check_type_str)" do
    result = PluginSpecHelper.run_raw("yum_versionlock", {
      "name"  => JSON::Any.new("bash"),
      "state" => JSON.parse("123"),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, got: 123")
  end

  it "treats a null state as the empty choice, not the default" do
    result = PluginSpecHelper.run_raw("yum_versionlock", {
      "name"  => JSON::Any.new("bash"),
      "state" => JSON::Any.new(nil),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, got: ")
  end

  it "refuses a dict name with the cannot-convert-to-list wording, before the choices check" do
    result = PluginSpecHelper.run_raw("yum_versionlock", {
      "name"  => JSON.parse(%({"a": 1})),
      "state" => JSON::Any.new("bogus"),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type dict and we were unable to convert to list: <class 'dict'> cannot be converted to a list")
  end

  it "refuses a null name with the NoneType cannot-convert wording" do
    result = PluginSpecHelper.run_raw("yum_versionlock", {
      "name"  => JSON::Any.new(nil),
      "state" => JSON::Any.new("present"),
    })
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("argument 'name' is of type NoneType and we were unable to convert to list: <class 'NoneType'> cannot be converted to a list")
  end

  it "still fails on the missing yum binary for a valid invocation" do
    empty = PluginSpecHelper.tmp_path("yum-versionlock-empty-path")
    Dir.mkdir(empty)
    searched = [empty, "/usr/bin", "/bin"] +
               %w[/sbin /usr/sbin /usr/local/sbin].select { |dir| Dir.exists?(dir) }
    result = PluginSpecHelper.run("yum_versionlock", {"name" => "bash"},
      env: {"PATH" => "#{empty}:/usr/bin:/bin"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Failed to find required executable "yum" in paths: #{searched.join(":")}))
  end
end

# community.general.yum_versionlock never writes the locklist itself - it
# shells out to yum's versionlock plugin, and on DNF hosts that plugin
# stamps its own wall-clock "# Added lock on <ctime>" comment ahead of the
# NEVRA line. Those bytes are the moment yum ran, so two runs of the same
# play (let alone two engines in two containers, seconds apart) can never
# produce the same file: issue #1712 is that timestamp, not a krikri gap
# (two real ansible runs disagree identically; see KNOWN_MISSING.md). What
# the module DOES own is delegating rather than hand-writing, and skipping
# the add on a second run so no second timestamped block appears.
describe "yum_versionlock delegating the locklist to yum's plugin" do
  it "runs a yum found on PATH and leaves the timestamped locklist to yum" do
    shim_dir = PluginSpecHelper.tmp_path("yum-versionlock-shim")
    Dir.mkdir(shim_dir)
    fake_yum = File.join(shim_dir, "yum")
    File.write(fake_yum, <<-'SH')
      #!/bin/sh
      lock="${KRIKRI_VERSIONLOCK_FILE}"
      [ "$1" = "-q" ] && shift
      [ "$1" = "versionlock" ] || exit 1
      shift
      case "$1" in
        list)
          [ -f "$lock" ] && grep -v '^#' "$lock"
          exit 0 ;;
        add)
          shift
          for pkg in "$@"; do
            printf '\n# Added lock on %s\n%s-0:5.2.26-6.el10.*\n' "$(date '+%a %b %d %H:%M:%S %Y')" "$pkg" >> "$lock"
          done
          exit 0 ;;
      esac
      exit 1
      SH
    File.chmod(fake_yum, 0o755)
    locklist = PluginSpecHelper.tmp_path("versionlock.list")
    env = {
      "PATH"                    => "#{shim_dir}:#{ENV["PATH"]}",
      "KRIKRI_VERSIONLOCK_FILE" => locklist,
    }

    result = PluginSpecHelper.run("yum_versionlock", {"name" => "bash"}, env: env)

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["meta"]["packages"].as_a.map(&.as_s).must_equal(["bash"])
    result["meta"]["state"].as_s.must_equal("present")
    File.read(locklist).must_match(/\A\n# Added lock on \w{3} \w{3} [ \d]\d \d\d:\d\d:\d\d \d{4}\nbash-0:5\.2\.26-6\.el10\.\*\n\z/)

    again = PluginSpecHelper.run("yum_versionlock", {"name" => "bash"}, env: env)

    again["failed"]?.must_be_nil
    again["changed"].as_bool.must_equal(false)
    File.read(locklist).must_match(/\A\n# Added lock on .*\nbash-0:5\.2\.26-6\.el10\.\*\n\z/)
  end
end

# Issue #2607: check_type_list's exact conversion for the `name`
# option. Every expected value was live-verified against
# ansible-core 2.21.6 + community.general's yum_versionlock with a
# fake yum CLI (canned two-entry locklist): a comma string splits
# with NO trimming, an explicit "" is one empty spec, a
# JSON-looking string stays one literal spec, a YAML list keeps
# its members verbatim through their check_type_str conversion,
# a nested member keeps Python's repr, and run_command expands
# ~/​$VAR in the argv while meta keeps the unexpanded text.
private YUM_VERSIONLOCK_CANNED_LOCKLIST = "httpd-0:2.4.57-2.el9.*\nnginx-1:1.24.0-1.el9.*\n"

private def yum_versionlock_fixture(suffix : String)
  shim_dir = PluginSpecHelper.tmp_path("yum-versionlock-#{suffix}-bin")
  Dir.mkdir_p(shim_dir)
  shim = File.join(shim_dir, "yum")
  File.write(shim, <<-'SH')
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_YUM_LOG:?}"
    q="$1"; [ "$q" = "-q" ] && shift
    [ "$1" = "versionlock" ] || exit 1
    shift
    case "$1" in
      list) printf 'httpd-0:2.4.57-2.el9.*\nnginx-1:1.24.0-1.el9.*\n'; exit 0 ;;
      add|delete) exit 0 ;;
    esac
    exit 1
    SH
  File.chmod(shim, 0o755)
  log = PluginSpecHelper.tmp_path("yum-versionlock-#{suffix}.log")
  File.write(log, "")
  env = {
    "PATH"           => "#{shim_dir}:#{ENV["PATH"]}",
    "KRIKRI_YUM_LOG" => log,
  }
  {shim: shim, log: log, env: env}
end

private def yum_versionlock_argv(log : String) : Array(String)
  File.read(log).lines
end

describe "yum_versionlock name conversion (check_type_list)" do
  it "splits a comma string with no trimming" do
    fixture = yum_versionlock_fixture("comma")
    result = PluginSpecHelper.run("yum_versionlock", {"name" => "httpd, nginx"}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["meta"]["packages"].as_a.map(&.as_s).must_equal(["httpd", " nginx"])
    yum_versionlock_argv(fixture[:log]).must_include("-q versionlock add  nginx")
  end

  it "treats an empty name string as one empty spec" do
    fixture = yum_versionlock_fixture("empty")
    result = PluginSpecHelper.run("yum_versionlock", {"name" => ""}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["meta"]["packages"].as_a.map(&.as_s).must_equal([""])
    yum_versionlock_argv(fixture[:log]).must_include("-q versionlock add ")
  end

  it "keeps a literal JSON-looking string as a single spec" do
    fixture = yum_versionlock_fixture("json-string")
    result = PluginSpecHelper.run("yum_versionlock", {"name" => %(["nginx"])}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(true)
    result["meta"]["packages"].as_a.map(&.as_s).must_equal([%(["nginx"])])
    yum_versionlock_argv(fixture[:log]).must_include(%(-q versionlock add ["nginx"]))
  end

  it "keeps a YAML list's members verbatim, commas included" do
    fixture = yum_versionlock_fixture("list-verbatim")
    result = PluginSpecHelper.run_raw("yum_versionlock",
      {"name" => JSON.parse(%([" nginx", "a,b"]))}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["meta"]["packages"].as_a.map(&.as_s).must_equal([" nginx", "a,b"])
    yum_versionlock_argv(fixture[:log]).must_include("-q versionlock add  nginx a,b")
  end

  it "converts typed members like check_type_str and reprs a nested member" do
    fixture = yum_versionlock_fixture("typed")
    result = PluginSpecHelper.run_raw("yum_versionlock",
      {"name" => JSON.parse(%([1.5, false, null, {"x": 2}, [3]]))}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["meta"]["packages"].as_a.map(&.as_s).must_equal(["1.5", "False", "", "{'x': 2}", "[3]"])
    yum_versionlock_argv(fixture[:log]).must_include("-q versionlock add 1.5 False  {'x': 2} [3]")
  end

  it "expands tilde and dollar specs for yum while meta keeps the raw text" do
    fixture = yum_versionlock_fixture("expand")
    env = fixture[:env].merge({
      "KRIKRI_YUM_SPEC" => "newspec",
      "HOME"            => "/home/krikri-test-home",
    })
    result = PluginSpecHelper.run("yum_versionlock",
      {"name" => "~/newspec,$KRIKRI_YUM_SPEC", "_ansible_check_mode" => "false"}, env: env)

    result["failed"]?.must_be_nil
    result["meta"]["packages"].as_a.map(&.as_s).must_equal(["~/newspec", "$KRIKRI_YUM_SPEC"])
    yum_versionlock_argv(fixture[:log]).must_include("-q versionlock add /home/krikri-test-home/newspec newspec")
  end

  it "does not match an absent tilde spec against the expanded locklist name" do
    fixture = yum_versionlock_fixture("absent-expand")
    result = PluginSpecHelper.run_raw("yum_versionlock",
      {"name" => JSON.parse(%(["~/nginx"])), "state" => JSON::Any.new("absent")},
      env: fixture[:env].merge({"HOME" => "/home/krikri-test-home"}))

    # Real matches the RAW spec against the locklist (run_command's
    # expansion only reaches the yum argv), so ~/nginx matches
    # nothing and the task is unchanged.
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    yum_versionlock_argv(fixture[:log]).none?(&.includes?("versionlock delete")).must_equal(true)
  end

  it "reports an unexecutable yum as run_command's exec failure" do
    broken_dir = PluginSpecHelper.tmp_path("yum-versionlock-broken-bin")
    Dir.mkdir_p(broken_dir)
    broken = File.join(broken_dir, "yum")
    File.write(broken, "not an executable format\n")
    File.chmod(broken, 0o755)

    result = PluginSpecHelper.run("yum_versionlock", {"name" => "bash"},
      env: {"PATH" => "#{broken_dir}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Error executing command.")
    result["rc"].as_i.must_equal(8)
    result["cmd"].as_s.must_equal("#{broken} versionlock list")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("")
    result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'#{broken}'")
  end
end
