require "../minitest_helper"
require "file_utils"
require "json"

# Issue #1262 (onelove-roles.freebsd_node, round 29910501): `package:`
# with `state: latest` on an apt host reported `changed` in check mode
# for a package already at the newest version, where ansible-playbook
# said `ok`. Ansible's install() only builds an apt-get command line for
# a spec whose candidate differs from the installed version, so an
# up-to-date package never reaches apt-get at all - the apt module
# registers its bare changed=False retvals plus the cache keys, with no
# msg at all (issue #2614, live-verified vs 2.21.6; this backend used to
# invent "already at latest version (check mode)"/"Would upgrade ...
# (check mode)" and report the changed verdict from a substring search).
#
# The plugin binary runs against shims for every apt binary it probes, so
# the installed/candidate pair is the test's - never the host's.
LATEST_CHECK_NAME = "krikri-pkg-latest-check-1262"

private def with_latest_check_shims(installed : String, candidate : String, apt_get_out : String, &)
  dir = PluginSpecHelper.tmp_path("pkg-latest-check")
  log = File.join(dir, "apt-get-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{LATEST_CHECK_NAME}" ]; then
        printf 'ii  #{installed} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    printf '#{LATEST_CHECK_NAME}:\\n  Installed: #{installed}\\n  Candidate: #{candidate}\\n  Version table:\\n     #{candidate} 500\\n'
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{log}'\nprintf '%b' \"$KRIKRI_APT_GET_OUT\"\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  ["dpkg-query", "apt-cache", "apt-get", "apt-mark"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {
    "PATH"               => "#{dir}:/usr/bin:/bin",
    "KRIKRI_APT_GET_OUT" => apt_get_out,
  }.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "package:/apt check-mode state: latest changed flag (issue 1262)" do
  it "registers the bare no-op shape, without running apt-get, when the candidate is installed" do
    with_latest_check_shims("9.2.0-1", "9.2.0-1",
      "NOTE: This is only a simulation!\\n0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => LATEST_CHECK_NAME,
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "use"                 => "apt",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("msg").must_equal(false)
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
      # apt.py's install() had no spec to install, so apt-get never ran.
      File.exists?(log).must_equal(false)
    end
  end

  it "registers the simulate run's shape under changed when the candidate differs" do
    with_latest_check_shims("9.2.0-1", "9.2.0-2",
      "NOTE: This is only a simulation!\\nInst #{LATEST_CHECK_NAME} [9.2.0-1] (9.2.0-2 test [all])\\n" \
      "1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => LATEST_CHECK_NAME,
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "use"                 => "apt",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("msg").must_equal(false)
      result["stdout"].as_s.includes?("Inst #{LATEST_CHECK_NAME}").must_equal(true)
      result.as_h.has_key?("diff").must_equal(true)
      result.as_h.has_key?("cache_update_time").must_equal(true)
      result["stdout_lines"].as_a.size.must_equal(3)
      File.read(log).includes?("--simulate install #{LATEST_CHECK_NAME}=9.2.0-2").must_equal(true)
    end
  end
end
