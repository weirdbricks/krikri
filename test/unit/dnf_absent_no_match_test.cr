require "../minitest_helper"
require "file_utils"
require "json"

# dnf4/yum's absent path (module_utils/_embed/dnf.py) calls base.remove()
# for every spec and turns a MarkingError into a plain "No match for
# argument: <spec>" results entry BEFORE base.resolve(). So an uninstalled
# name still lands in `results` - the no-op shape carries those entries
# alongside "Nothing to do", and a mixed list carries them ahead of the
# transaction's "Removed:" entries. dnf5 (a different module) does not.
#
# dnf/rpm are not on the spec host, so everything runs against shimmed
# binaries on PATH through the plugin's _environment (the same method the
# other dnf specs use) - no process-wide ENV mutation, so no serial!.
PRESENT_PKG   = "krikri-present-pkg"
MISSING_A     = "krikri-missing-a"
MISSING_B     = "krikri-missing-b"
PRESENT_NEVRA = "#{PRESENT_PKG}-1.0-1.el9.x86_64"

private def with_dnf_no_match_shims(&)
  bin_dir = File.join(Dir.tempdir, "krikri-dnf-nomatch-#{Random.rand(1_000_000)}")
  log = File.join(bin_dir, "calls.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-SH
    #!/bin/sh
    printf 'rpm %s\\n' "$*" >> "${KRIKRI_CALL_LOG:?}"
    if [ "$1" = "-e" ]; then
      exit 0
    fi
    if [ "$2" = "--whatprovides" ]; then
      exit 1
    fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    if [ "$qarg" = "#{PRESENT_PKG}" ]; then
      printf '%s' "#{PRESENT_NEVRA}"
      exit 0
    fi
    exit 1
    SH

  dnf_shim = <<-SH
    #!/bin/sh
    printf 'dnf %s\\n' "$*" >> "${KRIKRI_CALL_LOG:?}"
    [ "$1" = "-y" ] && shift
    case "$1" in
      repoquery) exit 0 ;;
      makecache) echo "Metadata cache created"; exit 0 ;;
      remove) echo "Removed:"; echo "  #{PRESENT_NEVRA}"; exit 0 ;;
    esac
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), dnf_shim)
  File.write(File.join(bin_dir, "yum"), dnf_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"            => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_CALL_LOG" => log,
  }.to_json
  yield env
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

describe "dnf absent: 'No match for argument' results entries" do
  it "reports a No match entry per uninstalled name in a fully-absent no-op" do
    with_dnf_no_match_shims do |env|
      result = PluginSpecHelper.run("dnf", {
        "name"         => "#{MISSING_A},#{MISSING_B}",
        "state"        => "absent",
        "use_backend"  => "dnf",
        "_environment" => env,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["results"].as_a.map(&.as_s).must_equal([
        "No match for argument: #{MISSING_A}",
        "No match for argument: #{MISSING_B}",
      ])
    end
  end

  it "places the No match entries ahead of the Removed entries for a mixed list" do
    with_dnf_no_match_shims do |env|
      result = PluginSpecHelper.run("dnf", {
        "name"         => "#{PRESENT_PKG},#{MISSING_A}",
        "state"        => "absent",
        "use_backend"  => "dnf",
        "_environment" => env,
      })

      (result["failed"]?.try(&.as_bool) || false).must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["results"].as_a.map(&.as_s).must_equal([
        "No match for argument: #{MISSING_A}",
        "Removed: #{PRESENT_NEVRA}",
      ])
    end
  end
end
