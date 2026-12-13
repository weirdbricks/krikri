require "../minitest_helper"
require "file_utils"
require "json"

# apt.py's package_split() splits a spec on the FIRST `>`-optional `=`
# (`re.split(r'(>?=)', pkgspec, maxsplit=1)`), so `foo>=1.0` is name
# `foo` with version_cmp `>=`. Splitting only on `=` left the name as
# `foo>` and broke both the installed-version comparison (apt_pkg's
# version_compare) and the apt-get spec.
REQUIREMENT_NAME = "krikri-apt-requirement-612"

private def with_apt_requirement_shims(installed_version : String, candidate : String, &)
  dir = PluginSpecHelper.tmp_path("apt-requirement")
  record = File.join(dir, "apt-get-args")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{REQUIREMENT_NAME}" ]; then
        printf 'ii  #{installed_version} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    printf '#{REQUIREMENT_NAME}:\\n  Installed: #{installed_version}\\n  Candidate: #{candidate}\\n  Version table:\\n     #{candidate} 500\\n'
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{record}'\necho '0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.'\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  ["dpkg-query", "apt-cache", "apt-get", "apt-mark"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, record
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "apt `>=` version requirements (package_split)" do
  it "treats an already-satisfied `>=` floor as a no-op" do
    with_apt_requirement_shims("1.5", "2.5") do |env, record|
      result = PluginSpecHelper.run("apt", {
        "name"         => "#{REQUIREMENT_NAME}>=1.0",
        "state"        => "present",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      File.exists?(record).must_equal(false)
    end
  end

  it "resolves the cache candidate for an unsatisfied `>=` floor, never a name with a `>`" do
    with_apt_requirement_shims("1.5", "2.5") do |env, record|
      result = PluginSpecHelper.run("apt", {
        "name"         => "#{REQUIREMENT_NAME}>=2.0",
        "state"        => "present",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      command = File.read(record)
      command.includes?("#{REQUIREMENT_NAME}=2.5").must_equal(true)
      command.includes?("#{REQUIREMENT_NAME}>").must_equal(false)
    end
  end

  it "parses `>=` in the package: apt backend too" do
    with_apt_requirement_shims("1.5", "2.5") do |env, record|
      result = PluginSpecHelper.run("package", {
        "name"         => "#{REQUIREMENT_NAME}>=2.0",
        "state"        => "present",
        "use"          => "apt",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      command = File.read(record)
      command.includes?("#{REQUIREMENT_NAME}=2.5").must_equal(true)
      command.includes?("#{REQUIREMENT_NAME}>").must_equal(false)
    end
  end
end
