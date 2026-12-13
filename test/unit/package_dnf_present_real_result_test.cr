require "../minitest_helper"
require "file_utils"
require "json"

# Real dnf's module always exits with its own response dict
# (`{msg, changed, results, rc}`): msg is empty on a transaction it
# performed, `results` names every RPM the transaction installed, rc is
# 0. `package:` on a dnf host used to report an invented "Package X
# installed" msg with no results/rc, so a playbook reading result.results
# diverged.
DNF_REAL_NAME = "krikri-pkg-dnf-real-612"

private def with_dnf_present_real_shims(&)
  dir = PluginSpecHelper.tmp_path("pkg-dnf-present-real")
  log = File.join(dir, "dnf-calls")
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "rpm"), "#!/bin/sh\nexit 1\n")
  File.write(File.join(dir, "dnf"), <<-SH)
    #!/bin/sh
    printf '%s\\n' "$*" >> '#{log}'
    [ "$1" = "-y" ] && shift
    case "$1" in
      install)
        echo "Dependencies resolved."
        echo "Installed:"
        echo "  #{DNF_REAL_NAME}-4.8-1.el9.x86_64"
        exit 0
        ;;
      makecache|repoquery)
        echo "Metadata cache created"
        exit 0
        ;;
    esac
    case "$2/$3" in
      "list/--available")
        printf 'Available Packages\\n#{DNF_REAL_NAME}.x86_64 4.8-1.el9 appstream\\n'
        exit 0
        ;;
    esac
    echo "Nothing to do"
    exit 0
    SH
  File.write(File.join(dir, "yum"), File.read(File.join(dir, "dnf")))
  ["rpm", "dnf", "yum"].each { |bin| File.chmod(File.join(dir, bin), 0o755) }
  env = {
    "PATH"           => "#{dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG" => log,
  }.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe "package:/dnf real-run result shape" do
  it "registers msg/results/rc for an installed transaction" do
    with_dnf_present_real_shims do |env, _log|
      result = PluginSpecHelper.run("package", {
        "name"         => DNF_REAL_NAME,
        "state"        => "present",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      result["msg"].as_s.must_equal("")
      result["rc"].as_i.must_equal(0)
      result["results"].as_a.map(&.as_s).must_equal(["Installed: #{DNF_REAL_NAME}-4.8-1.el9.x86_64"])
    end
  end
end
