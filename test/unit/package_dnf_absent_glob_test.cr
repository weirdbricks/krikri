require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2464: `package:` (dnf backend) state=absent with a WILDCARD name
# removed nothing. The pre-removal classification probed the glob with
# `rpm -q '<glob>'`, and rpm pattern-matches the installed database only
# for `rpm -qa` - `rpm -q 'nmap*'` prints "package nmap* is not installed"
# and exits 1 even on a host with nmap installed. The spec therefore never
# read as installed, nothing entered the removal set, and the task
# reported ok/"Nothing to do" with a "No match for argument: <glob>"
# results entry. Real ansible's dnf module expands the glob through
# base.remove() and removes every match, reporting one "Removed: <nevra>"
# per RPM (live-verified vs ansible-core 2.21.6 on Rocky 9, issue #2464).
#
# dnf/rpm are not on the spec host, so everything runs against shimmed
# binaries on PATH (the package_dnf_absent_mixed_test.cr method), with the
# env passed through the plugin's _environment - no process-wide ENV
# mutation, so no serial! is needed.

GLOB_RPM_INSTALLED = "nmap=nmap-3:7.92-5.el9.x86_64 nmap-ncat=nmap-ncat-3:7.92-5.el9.x86_64"

private def with_dnf_absent_glob_shims(installed : String, &)
  bin_dir = File.join(Dir.tempdir, "krikri-pkg2464-#{Random.rand(1_000_000)}")
  log = File.join(bin_dir, "calls.log")
  FileUtils.mkdir_p(bin_dir)

  # rpm's split personality is the whole bug: `-q <spec>` answers only an
  # exact name, `-qa <pattern>` is the glob query.
  rpm_shim = <<-SH
    #!/bin/sh
    if [ "$1" = "-qa" ]; then
      qarg="$4"
      for pair in ${KRIKRI_RPM_INSTALLED:-}; do
        pkg="${pair%%=*}"; nevra="${pair#*=}"
        case "$pkg" in $qarg) printf '%s\n' "$nevra" ;; esac
      done
      exit 0
    fi
    if [ "$2" = "--whatprovides" ]; then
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
    echo "$*" >> "${KRIKRI_DNF_LOG:?}"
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
    "KRIKRI_RPM_INSTALLED" => installed,
  }.to_json
  decoy_dir = PluginSpecHelper.tmp_path("package-dnf-glob-decoy")
  FileUtils.mkdir_p(decoy_dir)
  File.write(File.join(decoy_dir, "nmap-3.0-1.el9.rpm-dist"), "")
  yield env, log, decoy_dir
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

describe "package:/dnf absent wildcard removal (issue 2464)" do
  it "removes every installed package a wildcard matches, one Removed entry each" do
    with_dnf_absent_glob_shims(GLOB_RPM_INSTALLED) do |env, log, decoy_dir|
      result = PluginSpecHelper.run("package", {
        "name"         => "nmap*",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      }, chdir: decoy_dir)

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      result["msg"].as_s.must_equal("")
      result["rc"].as_i.must_equal(0)
      result["results"].as_a.map(&.as_s).must_equal([
        "Removed: nmap-3:7.92-5.el9.x86_64",
        "Removed: nmap-ncat-3:7.92-5.el9.x86_64",
      ])

      # The glob has to reach dnf as one spec: unquoted, the target's own
      # shell would expand it against the cwd instead (the decoy file
      # matches the pattern), where dnf itself must resolve it against
      # its installed set.
      calls = File.read(log)
      remove_line = calls.lines.find { |line| line.starts_with?("remove") } || ""
      remove_line.includes?("nmap*").must_equal(true)
      remove_line.includes?("nmap-3.0-1.el9.rpm-dist").must_equal(false)
    end
  end

  it "reports a wildcard's Removed entries in check mode without a removal" do
    with_dnf_absent_glob_shims(GLOB_RPM_INSTALLED) do |env, log, _decoy_dir|
      result = PluginSpecHelper.run("package", {
        "name"                => "nmap*",
        "state"               => "absent",
        "use"                 => "dnf",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      result["results"].as_a.map(&.as_s).must_equal([
        "Removed: nmap-3:7.92-5.el9.x86_64",
        "Removed: nmap-ncat-3:7.92-5.el9.x86_64",
      ])

      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("remove").must_equal(false)
    end
  end

  it "reports ok with the No match line for a wildcard nothing installed matches" do
    with_dnf_absent_glob_shims(GLOB_RPM_INSTALLED) do |env, log, _decoy_dir|
      result = PluginSpecHelper.run("package", {
        "name"         => "nope*",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      result["results"].as_a.map(&.as_s).must_equal(["No match for argument: nope*"])

      calls = File.exists?(log) ? File.read(log) : ""
      calls.includes?("remove").must_equal(false)
    end
  end

  it "removes the installed half of a mixed list carrying a wildcard" do
    with_dnf_absent_glob_shims("tree=tree-1.8.0-10.el9.x86_64") do |env, log, _decoy_dir|
      result = PluginSpecHelper.run("package", {
        "name"         => "tree,nope*",
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result["results"].as_a.map(&.as_s).must_equal([
        "No match for argument: nope*",
        "Removed: tree-1.8.0-10.el9.x86_64",
      ])
      calls = File.read(log)
      remove_line = calls.lines.find { |line| line.starts_with?("remove") } || ""
      remove_line.includes?("tree").must_equal(true)
      remove_line.includes?("nope*").must_equal(false)
    end
  end
end
