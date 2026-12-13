require "../minitest_helper"
require "file_utils"
require "json"

# Real apt.py's state:latest flows through install(), whose retvals are
# `dict(changed, stdout, stderr, diff)` plus the cache keys. An upgraded
# rerun therefore registers its apt-get stdout (and diff) under no `msg`
# at all; an unchanged rerun is the bare `dict(changed=False)` (main()
# appends only the cache keys). This engine used to emit an invented
# "upgraded to latest"/"already at latest version" msg and no
# stdout/stderr/diff, so a role reading result.stdout diverged.
LATEST_SHAPE_NAME = "krikri-apt-latest-shape-612"

private def with_apt_latest_shape_shims(installed : String, candidate : String, apt_get_out : String, &)
  dir = PluginSpecHelper.tmp_path("apt-latest-shape")
  log = File.join(dir, "apt-get-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{LATEST_SHAPE_NAME}" ]; then
        printf 'ii  #{installed} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    printf '#{LATEST_SHAPE_NAME}:\\n  Installed: #{installed}\\n  Candidate: #{candidate}\\n  Version table:\\n     #{candidate} 500\\n'
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{log}'\nprintf '%b' \"$KRIKRI_APT_GET_OUT\"\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  File.write(File.join(dir, "stat"), "#!/bin/sh\necho 100\n")
  ["dpkg-query", "apt-cache", "apt-get", "apt-mark", "stat"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {
    "PATH"               => "#{dir}:/usr/bin:/bin",
    "KRIKRI_APT_GET_OUT" => apt_get_out,
  }.to_json
  begin
    yield env
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "apt state=latest result shape (apt.py install() retvals)" do
  it "registers stdout/diff and no msg when a real run upgrades" do
    with_apt_latest_shape_shims("1.0", "2.0",
      "Reading package lists...\\n1 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env|
      result = PluginSpecHelper.run("apt", {
        "name"         => LATEST_SHAPE_NAME,
        "state"        => "latest",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("msg").must_equal(false)
      result["stdout"].as_s.includes?("1 upgraded").must_equal(true)
      result.as_h.has_key?("diff").must_equal(true)
      result.as_h.has_key?("cache_update_time").must_equal(true)
    end
  end

  it "returns the bare changed=false shape when the transaction does nothing" do
    with_apt_latest_shape_shims("2.0", "2.0",
      "Reading package lists...\\n0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\\n") do |env|
      result = PluginSpecHelper.run("apt", {
        "name"         => LATEST_SHAPE_NAME,
        "state"        => "latest",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("msg").must_equal(false)
      result.as_h.has_key?("stdout").must_equal(false)
    end
  end

  it "registers the simulate output under changed in check mode with no msg" do
    with_apt_latest_shape_shims("1.0", "2.0",
      "Inst #{LATEST_SHAPE_NAME} [1.0] (2.0 Debian:13.7/stable [all])\\n0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.\\n") do |env|
      result = PluginSpecHelper.run("apt", {
        "name"                => LATEST_SHAPE_NAME,
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("msg").must_equal(false)
      result["stdout"].as_s.includes?("Inst").must_equal(true)
    end
  end
end
