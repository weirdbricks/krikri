require "../minitest_helper"
require "file_utils"
require "json"
require "../../src/krikri/playbook_parser"

# Issue #3202: byte-for-byte parity audit of apt's non-deb paths. Each case
# pins a divergence found against ansible-core 2.21.6's apt.py.
private def with_3202_apt_shims(apt_get_exit : Int32 = 0,
                                apt_get_stdout : String = "",
                                apt_get_stderr : String = "",
                                dpkg_lines : String = "",
                                cache_pkgs : Array(String) = [] of String,
                                candidate : String? = "1.0",
                                stat_out : String = "100",
                                extra_env : Hash(String, String) = {} of String => String,
                                &)
  dir = PluginSpecHelper.tmp_path("apt-3202-shims")
  FileUtils.mkdir_p(dir)
  log = File.join(dir, "calls.log")

  File.write(File.join(dir, "apt-get"), <<-SHIM)
    #!/bin/sh
    echo "$@" >> "#{log}"
    if [ -n "$K3202_POLICY" ]; then
      if [ -e "$K3202_POLICY" ]; then echo "POLICY-PRESENT" >> "#{log}"; else echo "POLICY-ABSENT" >> "#{log}"; fi
    fi
    if [ -n "$K3202_AG_STDOUT" ]; then printf '%b' "$K3202_AG_STDOUT"; fi
    if [ -n "$K3202_AG_STDERR" ]; then printf '%b' "$K3202_AG_STDERR" >&2; fi
    exit "$K3202_AG_EXIT"
    SHIM
  pkg_lines = cache_pkgs.map { |pkg| "      echo \"#{pkg}\"" }.join("\n")
  cand_line = candidate.nil? ? "      echo \"  Candidate: (none)\"" : "      echo \"  Candidate: #{candidate}\""
  File.write(File.join(dir, "apt-cache"), <<-SHIM)
    #!/bin/sh
    if [ "$1" = "pkgnames" ]; then
    #{pkg_lines}
      exit 0
    fi
    if [ "$1" = "policy" ]; then
      shift
      for name in "$@"; do
        echo "$name:"
        echo "  Installed: (none)"
    #{cand_line}
        echo "  Version table:"
        echo "     1.0 500"
      done
      exit 0
    fi
    exit 0
    SHIM
  File.write(File.join(dir, "dpkg-query"), "#!/bin/sh\nif [ -n \"$K3202_DPKG_LINES\" ]; then printf '%s\\n' \"$K3202_DPKG_LINES\"; fi\nexit 0\n")
  File.write(File.join(dir, "stat"), "#!/bin/sh\necho \"$K3202_STAT\"\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  ["apt-get", "apt-cache", "dpkg-query", "stat", "apt-mark"].each do |bin|
    File.chmod(File.join(dir, bin), 0o755)
  end

  env_hash = {
    "PATH"             => "#{dir}:/usr/bin:/bin",
    "K3202_AG_EXIT"    => apt_get_exit.to_s,
    "K3202_AG_STDOUT"  => apt_get_stdout,
    "K3202_AG_STDERR"  => apt_get_stderr,
    "K3202_DPKG_LINES" => dpkg_lines,
    "K3202_STAT"       => stat_out,
  }
  extra_env.each { |k, v| env_hash[k] = v }
  env = env_hash.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "apt byte-parity fixes (issue 3202)" do
  it "marks apt name literal strings and native lists distinctly on the parser wire" do
    playbook = Krikri::PlaybookParser.parse_string(<<-YAML)
      - hosts: localhost
        gather_facts: false
        tasks:
          - apt:
              name: '["bash"]'
              state: present
          - apt:
              name: []
              state: present
          - apt:
              name: [bash, coreutils]
              state: present
      YAML
    tasks = playbook.plays[0].tasks
    literal = tasks[0].params["name"]
    empty_list = tasks[1].params["name"]
    native_list = tasks[2].params["name"]
    if native = Krikri.non_string_scalar(literal)
      native.as_s.must_equal("[\"bash\"]")
    else
      flunk("literal name missing its string marker")
    end
    if native = Krikri.non_string_scalar(empty_list)
      native.as_a.size.must_equal(0)
    else
      flunk("empty-list name missing its container marker")
    end
    if native = Krikri.non_string_scalar(native_list)
      native.as_a.size.must_equal(2)
    else
      flunk("list name missing its container marker")
    end
  end

  it "rejects an invalid package spec before package resolution and omits cache keys" do
    with_3202_apt_shims do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"         => "foo=1=2",
        "state"        => "present",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("invalid package spec: foo=1=2")
      result.as_h.has_key?("cache_updated").must_equal(false)
      File.exists?(log).must_equal(false)
    end
  end

  it "does not JSON-decode a literal bracket-shaped package name string" do
    with_3202_apt_shims do |env, _|
      marked = Krikri::NON_STRING_PARAM_PREFIX + JSON::Any.new("[\"bash\"]").to_json
      result = PluginSpecHelper.run_raw("apt", {
        "name"         => JSON::Any.new(marked),
        "state"        => JSON::Any.new("present"),
        "_environment" => JSON::Any.new(env),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package(s) matching '[\"bash\"]' available")
    end
  end

  it "accepts a native empty-list name as no packages" do
    with_3202_apt_shims do |env, _|
      marked = Krikri::NON_STRING_PARAM_PREFIX + "[]"
      result = PluginSpecHelper.run_raw("apt", {
        "name"         => JSON::Any.new(marked),
        "state"        => JSON::Any.new("present"),
        "_environment" => JSON::Any.new(env),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end
  end

  it "still decodes a whole-span templated native list name" do
    with_3202_apt_shims(dpkg_lines: "ii 1.0 bash") do |env, _|
      result = PluginSpecHelper.run_raw("apt", {
        "_environment" => JSON::Any.new(env),
        "name"         => JSON::Any.new([JSON::Any.new("bash")]),
        "state"        => JSON::Any.new("present"),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
    end
  end

  it "treats a negative cache_valid_time as truthy and refreshes in check mode" do
    with_3202_apt_shims(stat_out: "1700000000") do |env, _|
      result = PluginSpecHelper.run("apt", {
        "cache_valid_time"    => "-1",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["cache_updated"].as_bool.must_equal(true)
      result["cache_update_time"].as_i.must_equal(1700000000)
    end
  end

  it "fails latest with a star plus extra packages without a cache_updated key" do
    with_3202_apt_shims do |env, _|
      result = PluginSpecHelper.run("apt", {
        "name"         => "*,hello",
        "state"        => "latest",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("unable to install additional packages when upgrading all installed packages")
      result.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "reports upgrade results with diff {} and no cache keys when not in diff mode" do
    upgrade_out = "Reading package lists...\n1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n"
    with_3202_apt_shims(apt_get_stdout: upgrade_out) do |env, _|
      result = PluginSpecHelper.run("apt", {
        "upgrade"       => "dist",
        "force_apt_get" => "true",
        "_environment"  => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["diff"].as_h.empty?.must_equal(true)
      result.as_h.has_key?("cache_updated").must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(false)
    end
  end

  it "reports wildcard-latest upgrade results with diff {} and no cache keys" do
    upgrade_out = "Reading package lists...\n1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n"
    with_3202_apt_shims(apt_get_stdout: upgrade_out) do |env, _|
      result = PluginSpecHelper.run("apt", {
        "name"          => "*",
        "state"         => "latest",
        "force_apt_get" => "true",
        "_environment"  => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result["diff"].as_h.empty?.must_equal(true)
      result.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "omits cache_updated on remove success and failure" do
    with_3202_apt_shims(dpkg_lines: "ii 1.0 hello", apt_get_stdout: "Removing hello ...\n") do |env, _|
      ok = PluginSpecHelper.run("apt", {
        "name"         => "hello",
        "state"        => "absent",
        "_environment" => env,
      })
      falsey?(ok["failed"]?.try(&.as_bool)).must_equal(true)
      ok["changed"].as_bool.must_equal(true)
      ok.as_h.has_key?("cache_updated").must_equal(false)
    end

    with_3202_apt_shims(dpkg_lines: "ii 1.0 hello", apt_get_exit: 100,
      apt_get_stderr: "E: remove boom\n") do |env, _|
      failed = PluginSpecHelper.run("apt", {
        "name"         => "hello",
        "state"        => "absent",
        "_environment" => env,
      })
      failed["failed"].as_bool.must_equal(true)
      failed["msg"].as_s.must_equal("'apt-get remove 'hello'' failed: E: remove boom\n")
      failed.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "reports update_cache lists-lock failure with LockFailedException's text and no cache keys" do
    lock_stderr = "E: Could not get lock /var/lib/apt/lists/lock. It is held by process 4182 (apt-get)\n" \
                  "E: Unable to lock directory /var/lib/apt/lists/\n"
    with_3202_apt_shims(apt_get_exit: 100, apt_get_stderr: lock_stderr) do |env, _|
      result = PluginSpecHelper.run("apt", {
        "update_cache" => "true",
        "lock_timeout" => "0",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to lock apt for exclusive operation: Failed to lock directory /var/lib/apt/lists/: E:Could not get lock /var/lib/apt/lists/lock. It is held by process 4182 (apt-get)")
      result.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "emits cleanup()'s failure shape without cache keys" do
    with_3202_apt_shims(apt_get_exit: 100, apt_get_stdout: "shim stdout\n",
      apt_get_stderr: "E: shim failure\n") do |env, _|
      result = PluginSpecHelper.run("apt", {
        "autoclean"    => "true",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'apt-get autoclean' failed: E: shim failure\n")
      result["stdout"].as_s.must_equal("shim stdout\n")
      result["stderr"].as_s.must_equal("E: shim failure\n")
      result["rc"].as_i.must_equal(100)
      result.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "emits aptclean()'s failure shape without cache keys" do
    with_3202_apt_shims(apt_get_exit: 100, apt_get_stdout: "shim stdout\n") do |env, _|
      result = PluginSpecHelper.run("apt", {
        "clean"        => "true",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("apt-get clean failed")
      result["stdout"].as_s.must_equal("shim stdout\n")
      result["rc"].as_i.must_equal(100)
      result.as_h.has_key?("cache_updated").must_equal(false)
    end
  end

  it "preserves dpkg_options' empty expansion segments in install()'s command" do
    with_3202_apt_shims(apt_get_exit: 100, dpkg_lines: "") do |env, _|
      result = PluginSpecHelper.run("apt", {
        "name"         => "hello",
        "state"        => "present",
        "dpkg_options" => "force-confdef,",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("-o \"Dpkg::Options::=--force-confdef\" -o \"Dpkg::Options::=--\" -o DPkg::Lock::Timeout=60")
    end
  end

  it "does not wrap aptclean() in the policy_rc_d lifecycle" do
    policy_path = File.join(Dir.tempdir, "krikri-3202-policy-#{Random.rand(1_000_000)}")
    with_3202_apt_shims(apt_get_stdout: "clean out\n",
      extra_env: {"K3202_POLICY" => policy_path}) do |env, log|
      begin
        result = PluginSpecHelper.run("apt", {
          "clean"             => "true",
          "policy_rc_d"       => "42",
          "_policy_rc_d_path" => policy_path,
          "_environment"      => env,
        })

        falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
        File.read(log).must_include("POLICY-ABSENT")
        File.exists?(policy_path).must_equal(false)
      ensure
        File.delete(policy_path) if File.exists?(policy_path)
      end
    end
  end

  it "reports policy_rc_d restore failure as PolicyRcD's own fail_json" do
    with_3202_apt_shims(apt_get_stdout: "ok\n") do |env, _|
      policy_path = File.join(Dir.tempdir, "krikri-3202-pdir-#{Random.rand(1_000_000)}")
      Dir.mkdir_p(policy_path)
      File.write(File.join(policy_path, "x"), "x")
      backup_dir : String? = nil
      begin
        result = PluginSpecHelper.run("apt", {
          "name"              => "hello",
          "state"             => "present",
          "policy_rc_d"       => "42",
          "_policy_rc_d_path" => policy_path,
          "_environment"      => env,
        })

        result["failed"].as_bool.must_equal(true)
        msg = result["msg"].as_s
        if match = msg.match(/\AFail to move back (#{Regex.escape(Dir.tempdir)}\/ansible[a-z0-9_]{8})\/#{Regex.escape(File.basename(policy_path))} to #{Regex.escape(policy_path)}\z/)
          backup_dir = match[1]
        else
          flunk("unexpected policy restore failure msg: #{msg}")
        end
        result.as_h.has_key?("stdout").must_equal(false)
        result.as_h.has_key?("rc").must_equal(false)
        result.as_h.has_key?("cache_updated").must_equal(false)
      ensure
        FileUtils.rm_rf(backup_dir) if backup_dir
        FileUtils.rm_rf(policy_path)
      end
    end
  end
end
