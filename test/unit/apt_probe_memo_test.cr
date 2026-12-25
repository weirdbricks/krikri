require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "../../src/krikri/plugin_helpers/apt_deb_install"
require "file_utils"

# Issue #3472: one apt run used to re-ask the target the same
# questions repeatedly - state=latest probed dpkg-query up to three
# times for the same names (only_upgrade filter, wildcard-pin pass,
# resolve_latest_specs) and apt-cache policy again inside every
# apt_cache_lookup / pin resolution. The probes are now remembered
# for the run and dropped after anything that changes package
# state or the apt cache.
#
# The plugin is driven through the real plugin binary with fake
# apt-cache/dpkg-query/apt-get shims on PATH that count their own
# invocations (the apt_virtual_present_check_test.cr pattern).
# Nothing here runs a real apt command: the shims log to a file and
# exit 0, and every apt-get "install" prints the zero-effect
# summary.

private def with_apt_probe_count_shims(&)
  dir = PluginSpecHelper.tmp_path("fake-apt-probe-counts")
  dpkg_log = PluginSpecHelper.tmp_path("apt-probe-counts-dpkg-query")
  policy_log = PluginSpecHelper.tmp_path("apt-probe-counts-apt-cache-policy")
  apt_get_log = PluginSpecHelper.tmp_path("apt-probe-counts-apt-get")
  [dir, dpkg_log, policy_log, apt_get_log].each do |path|
    FileUtils.rm_r(path) if File.exists?(path) && File.directory?(path)
    File.delete(path) if File.exists?(path)
  end
  Dir.mkdir_p(dir)
  state_file = PluginSpecHelper.tmp_path("apt-probe-counts-state")

  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    case "$1" in
      policy)
        echo "$*" >> "#{policy_log}"
        case "$2" in
          pkga|pkgb|pkgc)
            printf '%s:\n  Installed: (none)\n  Candidate: 1.0-1\n  Version table:\n     1.0-1 500\n        500 http://archive.ubuntu.com/ubuntu jammy/main amd64 Packages\n' "$2"
            ;;
          *) printf '%s:\n  Installed: (none)\n  Candidate: (none)\n  Version table:\n' "$2";;
        esac
        ;;
      showpkg)
        printf 'Package: %s\nVersions: \n\nReverse Provides: \n' "$2"
        ;;
      pkgnames)
        printf 'pkga\npkgb\npkgc\n'
        ;;
    esac
    exit 0
    SH
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    echo "CALL $*" >> "#{dpkg_log}"
    if [ -e "#{state_file}" ]; then
      # The state edge: every name the fake install "installed" now
      # reports installed, so a stale memo would wrongly keep
      # answering not-installed.
      for n in pkga pkgb pkgc; do
        case "$*" in *$n*) printf 'ii  1.0-1 %s\n' "$n" ;; esac
      done
    fi
    exit 0
    SH
  File.write(File.join(dir, "apt-get"), <<-SH)
    #!/bin/sh
    echo "$@" >> "#{apt_get_log}"
    case "$*" in
      *update*) touch "#{state_file}.updated" ;;
      *install*|*build-dep*) touch "#{state_file}" ;;
    esac
    echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    exit 0
    SH
  ["apt-cache", "dpkg-query", "apt-get"].each do |name|
    File.chmod(File.join(dir, name), 0o755)
  end

  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, dpkg_log, policy_log, apt_get_log, state_file
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
    File.delete(state_file) if File.exists?(state_file)
    File.delete(state_file + ".updated") if File.exists?(state_file + ".updated")
  end
end

private def probe_count(log : String) : Int32
  File.exists?(log) ? File.read(log).lines.count { |line| line.starts_with?("CALL ") } : 0
end

private def policy_count(log : String) : Int32
  File.exists?(log) ? File.read(log).lines.count { |line| !line.strip.empty? } : 0
end

private class AptProbeMemoProbe < Krikri::BasePlugin
  include Krikri::AptDebInstall

  @omit_cache_updated = false
  @dpkg_status_memo : Hash(String, {Bool, String?, String})? = nil
  @apt_candidate_memo : Hash(String, {Bool, String?})? = nil
  @apt_policy_memo : Hash(String, {Int32, String})? = nil
  @responses : Array({Int32, String})
  @response_idx = 0
  getter exec_count : Int32 = 0

  def initialize(config : JSON::Any, @responses : Array({Int32, String}))
    super(config)
  end

  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false, extra_env : Hash(String, String)? = nil, chdir : String? = nil, argv : Array(String)? = nil) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
    @exec_count += 1
    answer = @responses[@response_idx]? || @responses.last
    @response_idx += 1 if @response_idx < @responses.size - 1
    {exit_code: answer[0], stdout: answer[1], stderr: ""}
  end

  private def split_name_version(pkg : String) : {String, String, String?}
    idx = pkg.index('=')
    return {pkg, "", nil} unless idx
    if idx > 0 && pkg[idx - 1] == '>'
      {pkg[0...(idx - 1)], ">=", pkg[(idx + 1)..]}
    else
      {pkg[0...idx], "=", pkg[(idx + 1)..]}
    end
  end

  def probe_status(names : Array(String)) : Hash(String, {Bool, String?, String})
    dpkg_installed_status(names)
  end

  def forget_probes : Nil
    forget_apt_probes
  end
end

private def apt_probe_memo_probe(responses : Array({Int32, String})) : AptProbeMemoProbe
  config = JSON.parse(%({"host": {"name": "localhost", "user": "root", "port": 22}, "params": {}, "vars": {}}))
  AptProbeMemoProbe.new(config, responses)
end

describe "apt probe memoization (issue 3472)" do
  it "asks dpkg-query and apt-cache once per name for state=present" do
    with_apt_probe_count_shims do |env, dpkg_log, policy_log, _apt_get_log, _state|
      result = PluginSpecHelper.run("apt", {
        "name"                => "pkga,pkgb,pkgc",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      log_dump = File.exists?(dpkg_log) ? File.read(dpkg_log) : "(no dpkg log)"
      probe_count(dpkg_log).must_equal(1, "dpkg log:\n#{log_dump}")
      policy_count(policy_log).must_equal(3)
    end
  end

  it "asks dpkg-query and apt-cache once per name for state=latest with only_upgrade and a wildcard pin" do
    with_apt_probe_count_shims do |env, dpkg_log, policy_log, _apt_get_log, _state|
      result = PluginSpecHelper.run("apt", {
        "name"                => "pkga=1.* ,pkgb,pkgc",
        "state"               => "latest",
        "only_upgrade"        => "true",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      # only_upgrade filters every (uninstalled) name out before any
      # candidate resolution, so apt-get never runs and the result
      # is install()'s bare changed=False retvals with both cache
      # keys.
      result["changed"].as_bool.must_equal(false)
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
      probe_count(dpkg_log).must_equal(1)
      policy_count(policy_log).must_equal(0)
    end
  end

  it "resolves a wildcard pin and the candidates from one policy probe per name in state=latest" do
    with_apt_probe_count_shims do |env, dpkg_log, policy_log, apt_get_log, _state|
      result = PluginSpecHelper.run("apt", {
        "name"                => "pkga=1.* ,pkgb,pkgc",
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      probe_count(dpkg_log).must_equal(1)
      policy_dump = File.exists?(policy_log) ? File.read(policy_log) : "(no policy log)"
      policy_dump += "\nAPTGET:\n#{File.read(apt_get_log)}" if File.exists?(apt_get_log)
      policy_count(policy_log).must_equal(3, "policy log:\n#{policy_dump}")
      File.read(apt_get_log).must_include("pkga=1.0-1")
    end
  end

  it "forgets a remembered not-installed answer after a state change" do
    probe = apt_probe_memo_probe([
      {0, ""},
      {0, "ii  1.0-1 pkga\n"},
    ])
    first = probe.probe_status(["pkga"])
    status = first["pkga"]?
    (status ? status[0] : false).must_equal(false)
    probe.probe_status(["pkga"])["pkga"][0].must_equal(false)
    probe.exec_count.must_equal(1)
    probe.forget_probes
    probe.probe_status(["pkga"])["pkga"][0].must_equal(true)
    probe.exec_count.must_equal(2)
  end

  it "carries neither cache key on the No package matching failure" do
    with_apt_probe_count_shims do |env, _dpkg_log, _policy_log, apt_get_log, _state|
      result = PluginSpecHelper.run("apt", {
        "name"         => "nosuchpkg3472",
        "state"        => "present",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package matching 'nosuchpkg3472' is available")
      result.as_h.has_key?("cache_updated").must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(false)
      File.exists?(apt_get_log).must_equal(false)
    end
  end

  it "carries neither cache key on the no-match glob failure" do
    with_apt_probe_count_shims do |env, _dpkg_log, _policy_log, _apt_get_log, _state|
      result = PluginSpecHelper.run("apt", {
        "name"         => "zzz3472*",
        "state"        => "present",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package(s) matching 'zzz3472*' available")
      result.as_h.has_key?("cache_updated").must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(false)
    end
  end
end
