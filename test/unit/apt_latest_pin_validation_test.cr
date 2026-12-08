require "../minitest_helper"
require "file_utils"
require "json"

# apt.py's install() (state: latest is install(upgrade=True)) resolves
# every pinned spec through package_best_match() BEFORE apt-get runs, so
# `name=1.0` (an exact pin) with 1.0 not in the apt cache fails the task
# with "no available installation candidate for name=1.0". This engine
# passed the raw pin to apt-get, which failed with its own
# "E: Version '1.0' ... was not found" wording instead.
LATEST_PIN_NAME = "krikri-apt-latest-pin-612"

private def with_apt_latest_pin_shims(installed : String, &)
  dir = PluginSpecHelper.tmp_path("apt-latest-pin")
  log = File.join(dir, "apt-get-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{LATEST_PIN_NAME}" ]; then
        printf 'ii  #{installed} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    printf '#{LATEST_PIN_NAME}:\\n  Installed: #{installed}\\n  Candidate: 2.5\\n  Version table:\\n     2.5 500\\n'
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{log}'\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  File.write(File.join(dir, "stat"), "#!/bin/sh\necho 100\n")
  ["dpkg-query", "apt-cache", "apt-get", "apt-mark", "stat"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "apt state=latest validates an exact version pin against the cache" do
  it "fails with install()'s no-available-candidate wording before apt-get runs" do
    with_apt_latest_pin_shims("1.5") do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"         => "#{LATEST_PIN_NAME}=9.9",
        "state"        => "latest",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("no available installation candidate for #{LATEST_PIN_NAME}=9.9")
      result.as_h.has_key?("cache_update_time").must_equal(true)
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("install").must_equal(false)
    end
  end
end
