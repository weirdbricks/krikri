require "../minitest_helper"
require "file_utils"
require "json"

# apt.py's remove() decides each spec through package_status(state='remove'):
# a `=version` pin only counts as installed when the INSTALLED version
# fnmatches the pin, and a `>=` pin when it compares at or above the
# floor. `apt: {name: foo=1.0, state: absent}` on a host with foo 2.0
# installed is therefore a no-op (ok), where matching on the bare name
# alone removed it (changed).
ABSENT_PIN_NAME = "krikri-apt-absent-pin-612"

private def with_apt_absent_pin_shims(installed_version : String, &)
  dir = PluginSpecHelper.tmp_path("apt-absent-pin")
  record = File.join(dir, "apt-get-args")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for a in "$@"; do
      if [ "$a" = "#{ABSENT_PIN_NAME}" ]; then
        printf 'ii  #{installed_version} %s\\n' "$a"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-get"), "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '#{record}'\nexit 0\n")
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  ["dpkg-query", "apt-get", "apt-mark"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  begin
    yield env, record
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "apt state=absent honours a version pin" do
  it "keeps a package whose installed version does not match the pin" do
    with_apt_absent_pin_shims("2.0-1") do |env, record|
      result = PluginSpecHelper.run("apt", {
        "name"         => "#{ABSENT_PIN_NAME}=1.0",
        "state"        => "absent",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("msg").must_equal(false)
      File.exists?(record).must_equal(false)
    end
  end

  it "removes a package whose installed version matches the pin" do
    with_apt_absent_pin_shims("1.0") do |env, record|
      result = PluginSpecHelper.run("apt", {
        "name"         => "#{ABSENT_PIN_NAME}=1.0",
        "state"        => "absent",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      File.read(record).includes?(ABSENT_PIN_NAME).must_equal(true)
    end
  end
end
