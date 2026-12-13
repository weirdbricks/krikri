require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2245 (robertdebock.gnome, Rocky 9): the role's `package:` task
# forwards `allowerasing: true` (the GNOME group pulls the non-minimal
# coreutils/curl, which the installed coreutils-single/curl-minimal
# conflict with). Ansible's package action plugin hands every task arg to
# the backend module untouched, and dnf.py turns `allowerasing` into
# `base.resolve(allow_erasing=self.allowerasing)`, so real ansible's
# transaction erases the conflicting package and the task is changed.
# This engine's dnf backend never spelled it on the CLI it shells out to,
# so dnf aborted with its Depsolve Error block and the task was fatal
# (exit 2 against real's changed, 0).
#
# dnf/rpm are not on the spec host, so the shims below stand in for them:
# the install answers the way dnf does - the depsolve block and rc 1
# unless --allowerasing is on the command line, the transaction otherwise.
# The expected transcript itself cannot be captured in-process (a real
# dnf host is needed), so the mechanism krikri owns is pinned here and the
# divergence is recorded in test/fixtures/divergence/live/cases.txt.
private def with_dnf_allowerasing_shims(&)
  bin_dir = File.join(PluginSpecHelper.tmp_path("allowerasing-shims"), "bin")
  FileUtils.mkdir_p(bin_dir)
  log = File.join(bin_dir, "calls.log")

  rpm_shim = "#!/bin/sh\nexit 1\n"

  dnf_shim = <<-'SH'
    #!/bin/sh
    printf '%s\n' "$*" >> "${KRIKRI_DNF_LOG:?}"
    case "$2/$3" in
      "list/--available")
        echo "coreutils.x86_64  9.5-14.el10_3  baseos"
        exit 0
        ;;
    esac
    case "$*" in
      *--allowerasing*)
        echo "Installed:"
        echo "  coreutils-9.5-14.el10_3.x86_64"
        echo "Removed:"
        echo "  coreutils-single-9.5-7.el10.x86_64"
        exit 0
        ;;
    esac
    echo "Error: " >&2
    echo " Problem: problem with installed package coreutils-single-9.5-7.el10.x86_64" >&2
    echo "  - package coreutils-9.5-14.el10_3.x86_64 from baseos conflicts with coreutils-single provided by coreutils-single-9.5-7.el10.x86_64 from @System" >&2
    echo "  - conflicting requests" >&2
    exit 1
    SH

  File.write(File.join(bin_dir, "rpm"), rpm_shim)
  File.chmod(File.join(bin_dir, "rpm"), 0o755)
  # `package:` shells `dnf install ... || yum install ...`, so yum needs
  # the same answers or the compound would mask dnf's failure.
  {"dnf", "yum"}.each do |bin|
    File.write(File.join(bin_dir, bin), dnf_shim)
    File.chmod(File.join(bin_dir, bin), 0o755)
  end

  env = {
    "PATH"           => "#{bin_dir}:/usr/bin:/bin",
    "KRIKRI_DNF_LOG" => log,
  }.to_json
  yield env, log
ensure
  FileUtils.rm_r(bin_dir) if bin_dir
end

describe "package plugin - dnf allowerasing forwarding (issue 2245)" do
  it "passes allowerasing: true through as --allowerasing on the install" do
    with_dnf_allowerasing_shims do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"         => "coreutils",
        "state"        => "present",
        "use"          => "dnf",
        "allowerasing" => "true",
        "_environment" => env,
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read_lines(log).last.must_equal(
        "install -y --setopt=localpkg_gpgcheck=1 --allowerasing coreutils")
    end
  end

  # The flag is the task's, not this engine's default: a role that does
  # not ask for it keeps the exact command line it always had.
  it "leaves the install command alone when the task does not ask for it" do
    with_dnf_allowerasing_shims do |env, log|
      PluginSpecHelper.run("package", {
        "name"         => "coreutils",
        "state"        => "present",
        "use"          => "dnf",
        "_environment" => env,
      })
      File.read_lines(log).last.must_equal(
        "install -y --setopt=localpkg_gpgcheck=1 coreutils")
    end
  end

  # dnf.py resolves the transaction before its check-mode stop, and that
  # resolution carries allow_erasing too - so --check on the same task is
  # a would-install plan, never a depsolve failure.
  it "carries --allowerasing on the check-mode resolution probe" do
    with_dnf_allowerasing_shims do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => "coreutils",
        "state"               => "present",
        "use"                 => "dnf",
        "allowerasing"        => "true",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      log_content = File.exists?(log) ? File.read(log) : ""
      log_content.includes?(
        "install -y --setopt=localpkg_gpgcheck=1 --allowerasing --assumeno coreutils").must_equal(true)
    end
  end
end
