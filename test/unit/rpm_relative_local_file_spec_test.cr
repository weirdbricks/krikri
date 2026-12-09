require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2485 (ngine_io.vernemq, round round29947124): the role installs its
# rpm with `name: "./{{ vernemq__package }}"` - a RELATIVE local path - and
# this engine reported `ok` where real ansible reported `changed` and
# installed the package; the role's next task then failed on the missing
# /etc/vernemq/vernemq.conf.
#
# Real's dnf module (module_utils/_embed/dnf.py _parse_spec_group_file)
# classifies a name by its SUFFIX, never by a leading '/': any name ending in
# `.rpm` with no '://' scheme is a LOCAL rpm FILE. This engine's file test
# required the leading '/', so a relative path was probed as a package NAME -
# and `rpm -q ./foo.rpm` answers straight from the file's own header with rc
# 0 whether or not that package is installed, which read as "already
# installed" and silenced the transaction entirely.
#
# Live-verified against ansible-core 2.21.6 on a Rocky 9.9 container (a
# downloaded tree rpm in the cwd, ansible_connection=local), real result:
#   {"changed": true, "failed": false, "msg": "", "rc": 0,
#    "results": ["Installed ./tree-1.8.0-10.el9.x86_64.rpm",
#                "Installed: tree-1.8.0-10.el9.x86_64"]}
# where this engine said changed: false / msg "Nothing to do" and left the
# host without tree.
#
# dnf/rpm are not on the spec host; everything runs against shimmed binaries
# on PATH via the plugin's _environment, like the issue-753/781 tests - no
# process-wide ENV mutation, so no serial!.
DNF2485_RPM_NAME  = "./tree-1.8.0-10.el9.x86_64.rpm"
DNF2485_RPM_NEVRA = "tree-1.8.0-10.el9.x86_64"

private def with_dnf2485_shims(&)
  bin_dir = PluginSpecHelper.tmp_path("dnf2485-shims")
  work_dir = PluginSpecHelper.tmp_path("dnf2485-work")
  FileUtils.mkdir_p(bin_dir)
  FileUtils.mkdir_p(work_dir)
  File.write(File.join(work_dir, "tree-1.8.0-10.el9.x86_64.rpm"), "not a real rpm - the shims never parse it")

  rpm_shim = <<-'SH'
    #!/bin/sh
    if [ "$1" = "-qp" ]; then
      [ -f "$4" ] || exit 1
      printf '%s\n' "${KRIKRI_RPM_FILE_NEVRA:-}"
      exit 0
    fi
    if [ "$2" = "--whatprovides" ]; then
      exit 1
    fi
    qarg="$4"
    [ -n "$qarg" ] || qarg="$2"
    # Real rpm queries an existing package FILE by path whatever the flag
    # (rc 0 with the header's own NEVRA) - the behaviour this issue turns on.
    if [ -f "$qarg" ]; then
      printf '%s\n' "${KRIKRI_RPM_FILE_NEVRA:-}"
      exit 0
    fi
    exit 1
    SH

  dnf_shim = <<-SH
    #!/bin/sh
    case "$2/$3" in
      "list/--available")
        exit 1
        ;;
    esac
    case "$*" in
      *--assumeno*)
        echo "Operation aborted."
        exit 1
        ;;
    esac
    echo "Dependencies resolved."
    echo "Installed:"
    echo "  #{DNF2485_RPM_NEVRA}"
    exit 0
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.write(File.join(bin_dir, "dnf"), dnf_shim)
  File.write(File.join(bin_dir, "yum"), dnf_shim)
  {"rpm", "dnf", "yum"}.each { |bin| File.chmod(File.join(bin_dir, bin), 0o755) }

  env = {
    "PATH"                  => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_RPM_FILE_NEVRA" => DNF2485_RPM_NEVRA,
  }.to_json
  begin
    yield env, work_dir
  ensure
    FileUtils.rm_rf(bin_dir)
    FileUtils.rm_rf(work_dir)
  end
end

describe "dnf plugin - a relative local rpm path is a file spec (issue 2485)" do
  it "installs it instead of reading its own header as already installed" do
    with_dnf2485_shims do |env, work_dir|
      result = PluginSpecHelper.run("dnf", {
        "name"              => DNF2485_RPM_NAME,
        "state"             => "present",
        "disable_gpg_check" => "true",
        "_environment"      => env,
      }, chdir: work_dir)

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("")
      result["rc"].as_i.must_equal(0)
      result["results"].as_a.map(&.as_s).must_equal([
        "Installed #{DNF2485_RPM_NAME}",
        "Installed: #{DNF2485_RPM_NEVRA}",
      ])
    end
  end

  it "yum installs it too (same shared classification)" do
    with_dnf2485_shims do |env, work_dir|
      result = PluginSpecHelper.run("yum", {
        "name"              => DNF2485_RPM_NAME,
        "state"             => "present",
        "disable_gpg_check" => "true",
        "_environment"      => env,
      }, chdir: work_dir)

      result["changed"].as_bool.must_equal(true)
      result["results"].as_a.map(&.as_s).must_include("Installed: #{DNF2485_RPM_NEVRA}")
    end
  end
end

describe "package plugin - a relative local rpm path is a file spec (issue 2485)" do
  it "runs the dnf transaction instead of the already-installed no-op" do
    with_dnf2485_shims do |env, work_dir|
      result = PluginSpecHelper.run("package", {
        "name"              => DNF2485_RPM_NAME,
        "state"             => "present",
        "use"               => "dnf",
        "disable_gpg_check" => "true",
        "_environment"      => env,
      }, chdir: work_dir)

      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("")
      result["results"].as_a.map(&.as_s).must_include("Installed: #{DNF2485_RPM_NEVRA}")
    end
  end
end
