require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2323: `package:` (dnf backend) state=absent ran a bare
# `dnf remove -y <name>`, and Rocky 9's dnf config defaults
# `clean_requirements_on_remove` to True - so removing nfs-utils ALSO
# erased its dependency gssproxy (22 packages in all on a fresh Rocky 9).
# The role's next task, `package: name=gssproxy state=absent`, then
# reported ok where ansible-playbook reported changed. Ansible's dnf
# module sets `conf.clean_requirements_on_remove = autoremove`, which is
# False for every plain `state: absent`, so the removal must pass the same
# verdict to the CLI. Found by ansible-lockdown.rhel9_stig's
# RHEL-09-215045 (round logs___1796395140).
#
# dnf/rpm are not on the spec host, so everything runs against shimmed
# binaries on PATH (the package_dnf_absent_mixed_test.cr method), with the
# env passed through the plugin's _environment - no process-wide ENV
# mutation, so no serial! is needed.

SEP_CLEAN_PKG = "gssproxy"

private def with_clean_requirements_shims(&)
  bin_dir = File.join(Dir.tempdir, "krikri-pkg2323-#{Random.rand(1_000_000)}")
  log = File.join(bin_dir, "calls.log")
  FileUtils.mkdir_p(bin_dir)

  rpm_shim = <<-SH
    #!/bin/sh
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
    "KRIKRI_RPM_INSTALLED" => "#{SEP_CLEAN_PKG}=#{SEP_CLEAN_PKG}-0.8.4-7.el9.x86_64",
  }.to_json
  yield env, log
ensure
  FileUtils.rm_rf(bin_dir) if bin_dir
end

describe "package:/dnf absent removal keeps dependency clean-up off" do
  it "passes ansible's clean_requirements_on_remove=False to a plain absent removal" do
    with_clean_requirements_shims do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => SEP_CLEAN_PKG,
        "state"        => "absent",
        "use"          => "dnf",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      calls = File.read(log)
      calls.includes?("remove -y --setopt=clean_requirements_on_remove=False #{SEP_CLEAN_PKG}").must_equal(true)
    end
  end

  it "leaves dnf's clean-up setting alone when autoremove is requested" do
    with_clean_requirements_shims do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => SEP_CLEAN_PKG,
        "state"        => "absent",
        "use"          => "dnf",
        "autoremove"   => "yes",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      calls = File.read(log)
      calls.includes?("clean_requirements_on_remove").must_equal(false)
      calls.includes?("remove -y #{SEP_CLEAN_PKG}").must_equal(true)
    end
  end
end
