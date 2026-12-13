require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2682: `apt:` with `state: latest` on a package already at its
# candidate built `apt-get install 'name=candidate'` and ran it, where
# real install() builds no command line at all - package_status() leaves
# version_installable None when the best version IS the installed one, so
# the module registers its bare changed=False retvals and runs nothing.
# The visible cost is a package transaction real never starts: the pinned
# install fails wherever it cannot resolve (held/broken dependency sets, a
# candidate python-apt's policy picked that apt-get's resolver rejects) and
# its output leaks into the registered stdout beside a spec that really
# needs installing. The state-present path and the sibling `package`
# action (issue #2614) already skipped it; only this one did not.
#
# The plugin binary runs against shims for every apt binary it probes, so
# the installed/candidate pair is the test's - never the host's.
LATEST_UP_TO_DATE_NAME = "krikri-pkg-latest-current-2682"

private def with_latest_shims(installed : String, candidate : String, apt_get_out : String, &)
  dir = PluginSpecHelper.tmp_path("apt-latest-current")
  log = File.join(dir, "apt-get-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{LATEST_UP_TO_DATE_NAME}" ]; then
        printf 'ii  #{installed} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    printf '#{LATEST_UP_TO_DATE_NAME}:\\n  Installed: #{installed}\\n  Candidate: #{candidate}\\n  Version table:\\n     #{candidate} 500\\n'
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

describe "apt state: latest on a package already at its candidate (issue 2682)" do
  it "runs no apt-get and registers the bare no-op in normal mode" do
    with_latest_shims("9.2.0-1", "9.2.0-1",
      "krikri-pkg-latest-current-2682 is already the newest version (9.2.0-1).\\n" \
      "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"         => LATEST_UP_TO_DATE_NAME,
        "state"        => "latest",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("msg").must_equal(false)
      result.as_h.has_key?("stdout").must_equal(false)
      result["cache_updated"].as_bool.must_equal(false)
      result.as_h.has_key?("cache_update_time").must_equal(true)
      # apt.py's install() had no spec to install, so apt-get never ran.
      File.exists?(log).must_equal(false)
    end
  end

  it "runs no apt-get under only_upgrade either" do
    with_latest_shims("9.2.0-1", "9.2.0-1",
      "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"         => LATEST_UP_TO_DATE_NAME,
        "state"        => "latest",
        "only_upgrade" => "true",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      File.exists?(log).must_equal(false)
    end
  end

  it "still installs a package whose candidate differs from the installed version" do
    with_latest_shims("9.2.0-1", "9.2.0-2",
      "Reading package lists...\\n" \
      "The following packages will be upgraded:\\n  #{LATEST_UP_TO_DATE_NAME}\\n" \
      "1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"         => LATEST_UP_TO_DATE_NAME,
        "state"        => "latest",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("msg").must_equal(false)
      File.read(log).includes?("install #{LATEST_UP_TO_DATE_NAME}=9.2.0-2").must_equal(true)
    end
  end
end
