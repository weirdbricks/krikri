require "../minitest_helper"

# Issue #2619: community.general.dnf_versionlock's module body on a host
# where dnf exists. A real dnf host is not available here, so these specs
# drive a fake dnf4 CLI through the module's PATH lookup, exactly what the
# module's run_command/get_bin_path calls would reach. Every expected value
# below was live-verified against ansible-core 2.21.6 + community.general
# 13.2.0 with that same fake CLI (idempotent add, raw/excluded/absent/clean,
# check mode, empty and JSON-looking names, non-zero exits, unparsable
# NEVRA, ENOEXEC, $VAR expansion).
#
# The versionlock conf is an absolute /etc path no unprivileged test can
# create, so KRIKRI_DNF_VERSIONLOCK_CONF points the gate at a fixture (see
# the plugin's own comment); it is unset in every real run.
private DNF_VERSIONLOCK_SHIM = <<-'SH'
  #!/bin/sh
  state="${KRIKRI_DNF_STATE:?}"
  printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
  q="$1"; shift
  sub="$1"; shift
  case "$sub" in
  versionlock)
    action="$1"; shift
    raw=""
    if [ "$1" = "--raw" ]; then raw="--raw"; shift; fi
    case "$action" in
    list)
      [ -f "$state" ] && cat "$state"
      ;;
    add|exclude|delete)
      for s in "$@"; do
        if [ "${s#*boom}" != "$s" ]; then
          echo "fake dnf: cannot lock $s" >&2
          exit 3
        fi
        case "$action" in
        add) printf '%s\n' "$s" >> "$state"; echo "Adding versionlock on: $s" ;;
        exclude)
          if [ -n "$raw" ]; then printf '!%s\n' "$s" >> "$state"; else printf '%s\n' "$s" >> "$state"; fi
          echo "Adding versionlock on: !$s" ;;
        delete) grep -vxF -- "$s" "$state" > "$state.tmp" || true; mv "$state.tmp" "$state"; echo "Deleting versionlock for: $s" ;;
        esac
      done
      ;;
    clear)
      : > "$state"
      echo "Clearing versionlock"
      ;;
    esac
    ;;
  repoquery)
    installed=0
    if [ "$1" = "--installed" ]; then installed=1; shift; fi
    for s in "$@"; do
      case "$s" in
      bash) if [ "$installed" = 1 ]; then echo "bash-0:5.1.0-1.fc40.x86_64"; else echo "bash-0:5.2.26-1.fc41.x86_64"; fi ;;
      nginx) [ "$installed" = 0 ] && echo "nginx-1:1.26.0-1.fc41.x86_64" ;;
      weird) echo "not-a-nevra" ;;
      esac
    done
    ;;
  esac
  exit 0
  SH

# The fake CLI (on PATH), an existing versionlock conf, a locklist state
# file and the argv log every spec can inspect. `suffix` keeps each test's
# files apart under the suite's per-test temp scope.
private def dnf_versionlock_fixture(suffix : String)
  shim_dir = PluginSpecHelper.tmp_path("dnf-versionlock-#{suffix}-bin")
  Dir.mkdir_p(shim_dir)
  shim = File.join(shim_dir, "dnf")
  File.write(shim, DNF_VERSIONLOCK_SHIM)
  File.chmod(shim, 0o755)

  conf = PluginSpecHelper.tmp_path("dnf-versionlock-#{suffix}.conf")
  File.write(conf, "")
  state = PluginSpecHelper.tmp_path("dnf-versionlock-#{suffix}.locklist")
  File.write(state, "")
  log = PluginSpecHelper.tmp_path("dnf-versionlock-#{suffix}.log")
  File.write(log, "")

  env = {
    "PATH"                        => "#{shim_dir}:#{ENV["PATH"]}",
    "KRIKRI_DNF_VERSIONLOCK_CONF" => conf,
    "KRIKRI_DNF_STATE"            => state,
    "KRIKRI_DNF_LOG"              => log,
  }
  {shim: shim, conf: conf, state: state, log: log, env: env}
end

private def dnf_versionlock_argv(log : String) : Array(String)
  File.read(log).lines
end

describe "community.general.dnf_versionlock command delegation" do
  it "resolves dnf through the module PATH before the versionlock conf check" do
    fixture = dnf_versionlock_fixture("path-lookup")
    missing_conf = PluginSpecHelper.tmp_path("dnf-versionlock-path-lookup-missing.conf")
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"},
      env: fixture[:env].merge({"KRIKRI_DNF_VERSIONLOCK_CONF" => missing_conf}))

    # Real's get_bin_path("dnf", required=True) finds the fake CLI on the
    # module's PATH; the hardcoded /usr/bin/dnf this plugin used to probe
    # does not exist here, so pre-fix this reported the missing-executable
    # message instead.
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("plugin versionlock is required")
  end

  it "fails with the missing-binary message when dnf is nowhere on PATH" do
    empty = PluginSpecHelper.tmp_path("dnf-versionlock-empty-path")
    Dir.mkdir_p(empty)
    searched = [empty, "/usr/bin", "/bin"] +
               %w[/sbin /usr/sbin /usr/local/sbin].select { |dir| Dir.exists?(dir) }
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"},
      env: {"PATH" => "#{empty}:/usr/bin:/bin"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(%(Failed to find required executable "dnf" in paths: #{searched.join(":")}))
  end

  it "locks the installed NEVRA and appends locklist_post last" do
    fixture = dnf_versionlock_fixture("add")
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Adding versionlock on: bash-0:5.1.0-1.fc40.*\n")
    result["locklist_pre"].as_a.must_equal([] of JSON::Any)
    result["specs_toadd"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
    result["specs_todelete"].as_a.must_equal([] of JSON::Any)
    result["locklist_post"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
    result.as_h.keys.must_equal(%w[changed msg locklist_pre specs_toadd specs_todelete locklist_post])
    dnf_versionlock_argv(fixture[:log]).must_include("-q versionlock add bash-0:5.1.0-1.fc40.*")
  end

  it "reports unchanged with an empty msg when the entry is already locked" do
    fixture = dnf_versionlock_fixture("idempotent")
    PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"}, env: fixture[:env])
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("")
    result["locklist_post"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
  end

  it "omits locklist_post entirely in check mode (state clean is the exception)" do
    fixture = dnf_versionlock_fixture("check-present")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => "bash", "_ansible_check_mode" => "true"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(true)
    result["specs_toadd"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
    result["locklist_post"]?.must_be_nil
    result["msg"].as_s.must_equal("")
    # No mutation: the add command must never run in check mode.
    dnf_versionlock_argv(fixture[:log]).none?(&.includes?("versionlock add")).must_equal(true)
  end

  it "keeps locklist_post as an empty list for check-mode clean" do
    fixture = dnf_versionlock_fixture("check-clean")
    File.write(fixture[:state], "bash-0:5.1.0-1.fc40.*\n")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"state" => "clean", "_ansible_check_mode" => "true"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(true)
    result["specs_todelete"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
    result["locklist_post"].as_a.must_equal([] of JSON::Any)
    dnf_versionlock_argv(fixture[:log]).none?(&.includes?("versionlock clear")).must_equal(true)
  end

  it "deletes raw patterns in absent state" do
    fixture = dnf_versionlock_fixture("absent-raw")
    File.write(fixture[:state], "bash-0:5.1.0-1.fc40.*\n")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => "bash-0:5.1.0-1.fc40.*", "state" => "absent", "raw" => "true"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Deleting versionlock for: bash-0:5.1.0-1.fc40.*\n")
    result["specs_todelete"].as_a.map(&.as_s).must_equal(["bash-0:5.1.0-1.fc40.*"])
    dnf_versionlock_argv(fixture[:log]).must_include("-q versionlock delete --raw bash-0:5.1.0-1.fc40.*")
  end

  it "excludes a raw pattern by prefixing the locklist entry with !" do
    fixture = dnf_versionlock_fixture("excluded-raw")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => "bash-0:6.*", "state" => "excluded", "raw" => "true"}, env: fixture[:env])

    result["changed"].as_bool.must_equal(true)
    result["specs_toadd"].as_a.map(&.as_s).must_equal(["bash-0:6.*"])
    result["locklist_post"].as_a.map(&.as_s).must_equal(["!bash-0:6.*"])
  end

  it "treats an empty name string as one empty spec instead of a missing list" do
    fixture = dnf_versionlock_fixture("empty-name")
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => ""}, env: fixture[:env])

    # check_type_list("") is [""] - a truthy list - so real runs repoquery
    # with one empty argument and reports an unchanged, empty locklist.
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    dnf_versionlock_argv(fixture[:log]).must_include("-q repoquery ")
  end

  it "keeps a literal JSON-looking string as a single spec" do
    fixture = dnf_versionlock_fixture("json-string")
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => %(["nginx"])}, env: fixture[:env])

    # The flat params wire comma-joins a real list to `nginx`; only a
    # literal STRING can arrive as '["nginx"]', and real never parses it.
    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    log = dnf_versionlock_argv(fixture[:log])
    log.must_include(%(-q repoquery ["nginx"]))
    log.none?(&.ends_with?("repoquery nginx")).must_equal(true)
  end

  it "requires a name list for an explicitly empty list" do
    fixture = dnf_versionlock_fixture("empty-list")
    result = PluginSpecHelper.run_raw("dnf_versionlock",
      {"name" => JSON.parse("[]")}, env: fixture[:env])

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("name list is required for present state")
    # The incompatible-options check precedes the locklist read.
    dnf_versionlock_argv(fixture[:log]).must_equal([] of String)
  end

  it "converts list members like check_type_str (null becomes an empty spec)" do
    fixture = dnf_versionlock_fixture("native-list")
    result = PluginSpecHelper.run_raw("dnf_versionlock",
      {"name" => JSON.parse(%(["nginx", null]))}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["specs_toadd"].as_a.map(&.as_s).must_equal(["nginx-1:1.26.0-1.fc41.*"])
    dnf_versionlock_argv(fixture[:log]).must_include("-q repoquery nginx ")
  end

  it "spells a bool scalar the way Python str() does" do
    fixture = dnf_versionlock_fixture("bool-name")
    # A literal `name: true` rides the wire under the parser's non-string
    # scalar marker, which BasePlugin demotes to "true" but records
    # natively - so check_type_list's [str(True)] is what the plugin sees.
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => Krikri::NON_STRING_PARAM_PREFIX + "true"}, env: fixture[:env])

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    dnf_versionlock_argv(fixture[:log]).must_include("-q repoquery True")
  end

  it "reports a non-zero dnf exit with run_command's rc/cmd/streams" do
    fixture = dnf_versionlock_fixture("nonzero")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => "boom-0:1.*", "raw" => "true"}, env: fixture[:env])

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("fake dnf: cannot lock boom-0:1.*")
    result["rc"].as_i.must_equal(3)
    result["cmd"].as_s.must_equal("#{fixture[:shim]} -q versionlock add --raw 'boom-0:1.*'")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("fake dnf: cannot lock boom-0:1.*\n")
    result["stdout_lines"].as_a.must_equal([] of JSON::Any)
    result["stderr_lines"].as_a.map(&.as_s).must_equal(["fake dnf: cannot lock boom-0:1.*"])
  end

  it "reports an unparsable repoquery token with rc/out/err" do
    fixture = dnf_versionlock_fixture("nevra")
    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "weird"}, env: fixture[:env])

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("failed to parse nevra for not-a-nevra")
    result["rc"].as_i.must_equal(0)
    result["out"].as_s.must_equal("not-a-nevra\n")
    result["err"].as_s.must_equal("")
  end

  it "reports an unexecutable dnf as run_command's exec failure" do
    broken_dir = PluginSpecHelper.tmp_path("dnf-versionlock-broken-bin")
    Dir.mkdir_p(broken_dir)
    broken = File.join(broken_dir, "dnf")
    File.write(broken, "not an executable format\n")
    File.chmod(broken, 0o755)
    conf = PluginSpecHelper.tmp_path("dnf-versionlock-broken.conf")
    File.write(conf, "")

    result = PluginSpecHelper.run("dnf_versionlock", {"name" => "bash"},
      env: {"PATH" => "#{broken_dir}:/usr/bin:/bin", "KRIKRI_DNF_VERSIONLOCK_CONF" => conf})

    # Popen fails ENOEXEC before anything runs; Crystal's argv spawn would
    # otherwise fall back to /bin/sh and report rc 127 from the shell.
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Error executing command.")
    result["rc"].as_i.must_equal(8)
    result["cmd"].as_s.must_equal("#{broken} -q versionlock list")
    result["stdout"].as_s.must_equal("")
    result["stderr"].as_s.must_equal("")
    result["exception"].as_s.must_equal("[Errno 8] Exec format error: b'#{broken}'")
  end

  it "expands $VAR references in the dnf arguments like run_command" do
    fixture = dnf_versionlock_fixture("expand")
    result = PluginSpecHelper.run("dnf_versionlock",
      {"name" => "$KRIKRI_DNF_STATE/pkg", "raw" => "true"}, env: fixture[:env])

    result["failed"]?.must_be_nil
    # The specs lists keep the unexpanded text; only the command sees the
    # expanded argument (real's expand_user_and_vars runs in run_command).
    result["specs_toadd"].as_a.map(&.as_s).must_equal(["$KRIKRI_DNF_STATE/pkg"])
    dnf_versionlock_argv(fixture[:log]).must_include("-q versionlock add --raw #{fixture[:state]}/pkg")
  end
end
