require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2173: `package:` (dnf backend) state=absent on a MIXED name list
# - one installed, one not - reported ok and removed nothing, because the
# absent branch gated on `is_installed` (every name installed, the present
# branch's question). Real dnf's absent path calls base.remove() for every
# spec and turns a MarkingError into a plain "No match for argument:
# <spec>" results entry, so the installed half of the list still reaches
# the transaction: `package: {name: chrony,ntp, state: absent}` on a Rocky
# host with only chrony installed is changed=True and removes chrony.
# Found by idiv_biodiversity.systemd_timesyncd's "remove unneeded ntp
# clients" task in round round29935929.
#
# dnf/rpm are not on the spec host, so everything runs against shimmed
# binaries on PATH (the package_dnf_check_mode_test.cr method), with the
# env passed through the plugin's _environment - no process-wide ENV
# mutation, so no serial! is needed.

SEP_INSTALLED = "chrony"
SEP_MISSING   = "ntp"

private def with_dnf_absent_shims(installed : Array(String), &)
  bin_dir = File.join(Dir.tempdir, "krikri-pkg2173-#{Random.rand(1_000_000)}")
  log = File.join(bin_dir, "calls.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-SH
    #!/bin/sh
    if [ "$2" = "--whatprovides" ]; then
      for n in ${KRIKRI_RPM_PROVIDES:-}; do
        [ "$3" = "$n" ] && exit 0
      done
      exit 1
    fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    for pair in ${KRIKRI_RPM_INSTALLED:-}; do
      pkg="${pair%%=*}"; nevra="${pair#*=}"
      [ "$qarg" = "$pkg" ] && { printf '%s' "$nevra"; exit 0; }
    done
    exit 1
    SH

  dnf_shim = <<-SH
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    [ "$1" = "-y" ] && shift
    case "$1" in
      makecache)
        echo "Metadata cache created"
        exit 0
        ;;
      remove)
        exit 0
        ;;
    esac
    case "$2/$3" in
      "list/--available")
        exit 1
        ;;
    esac
    echo "Nothing to do"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), dnf_shim)
  File.write(File.join(bin_dir, "yum"), dnf_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                 => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG"       => log,
    "KRIKRI_RPM_INSTALLED" => installed.join(" "),
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

describe "package:/dnf absent mixed-list removal (installed subset only)" do
  it "removes only the installed names and reports changed for a mixed list" do
    with_dnf_absent_shims(["#{SEP_INSTALLED}=#{SEP_INSTALLED}-4.8-2.el10.x86_64"]) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => "#{SEP_INSTALLED},#{SEP_MISSING}",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      # The dnf module's own response dict: msg is empty on a transaction
      # it performed, and results carries dnf's "No match for argument:"
      # lines (arg-parse misses) before the transaction's removals.
      result["msg"].as_s.must_equal("")
      result["rc"].as_i.must_equal(0)
      result["results"].as_a.map(&.as_s).must_equal([
        "No match for argument: #{SEP_MISSING}",
        "Removed: #{SEP_INSTALLED}-4.8-2.el10.x86_64",
      ])

      calls = File.read(log)
      # The removal carries dnf's `clean_requirements_on_remove` OFF, the
      # way ansible's dnf module sets it - see
      # package_dnf_absent_clean_requirements_test.cr (issue #2323).
      calls.includes?("remove -y --setopt=clean_requirements_on_remove=False #{SEP_INSTALLED}").must_equal(true)
      calls.includes?("remove -y --setopt=clean_requirements_on_remove=False #{SEP_INSTALLED} #{SEP_MISSING}").must_equal(false)
    end
  end

  it "reports changed=false without a remove when nothing is installed" do
    with_dnf_absent_shims([] of String) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => "#{SEP_INSTALLED},#{SEP_MISSING}",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["rc"].as_i.must_equal(0)
      result["results"].as_a.map(&.as_s).must_equal([
        "No match for argument: #{SEP_INSTALLED}",
        "No match for argument: #{SEP_MISSING}",
      ])
      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("remove").must_equal(false)
    end
  end
end
