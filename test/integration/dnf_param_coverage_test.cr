require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/dnf_install_failures"

# Proactive parameter-coverage pass for the dnf/yum plugin family
# (src/krikri/plugin_helpers/rpm_package.cr's build_dnf_options).
#
# dnf/rpm are NOT installed on the spec host (Debian-based), so these
# specs pin the CLI-invocation SHAPE only: a fake `dnf`/`rpm` on PATH
# records the argv the plugin builds, and each example asserts the exact
# flag string for the params under test - "given these params, is the
# constructed command line correct" rather than "does dnf behave this
# way". Every expected flag was cross-checked against the locally
# installed ansible-core's own dnf.py module source
# not against
# a live dnf run - see the per-example comments for which claims come
# from that source vs. dnf's documented CLI surface (general dnf
# knowledge, not live-verified on this machine).

RECORDING_DNF = <<-'SH'
#!/bin/sh
# The repo-availability probe `package_installed?` runs before the
# whatprovides fallback (issue #280's fix) is not one of the install/
# transaction argvs these specs assert, so it answers silently instead
# of joining the recorded log - an empty KRIKRI_FAKE_DNF_AVAILABLE
# keeps its default answer (no such repo row), which leaves every
# existing example on the exact same fallback path it had before.
case "$*" in
  "-q list --available "*)
    [ -n "${KRIKRI_FAKE_DNF_AVAILABLE:-}" ] && exit 0
    exit 1
    ;;
esac
printf '%s\n' "$*" >> "${KRIKRI_FAKE_DNF_LOG:-/dev/null}"
echo "Installed:"
echo "  fake-pkg"
exit 0
SH

FAILING_RPM = "#!/bin/sh\nexit 1\n"

# The same recorder, but the repo-availability probe joins the log as
# well - the batched-probe example (issue #904) counts those invocations
# instead of the transaction ones, so it needs to see them.
RECORDING_DNF_ALL = <<-'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${KRIKRI_FAKE_DNF_LOG:-/dev/null}"
case "$*" in
  "-q list --available "*)
    exit 1
    ;;
esac
echo "Installed:"
echo "  fake-pkg"
exit 0
SH

# The same recorder with its transaction lines tagged `dnf5 `: the dnf5
# backend (plugins/dnf5.cr, and dnf/yum under a resolved dnf5 dispatch -
# issue #3119) drives its transactions through the dnf5 binary, so a
# spec can pin WHICH backend's CLI an invocation reached.
RECORDING_DNF5 = <<-'SH'
#!/bin/sh
case "$*" in
  "-q list --available "*)
    [ -n "${KRIKRI_FAKE_DNF_AVAILABLE:-}" ] && exit 0
    exit 1
    ;;
esac
printf 'dnf5 %s\n' "$*" >> "${KRIKRI_FAKE_DNF_LOG:-/dev/null}"
echo "Installed:"
echo "  fake-pkg"
exit 0
SH

# Installs fake `dnf` (records its full argv, one invocation per line)
# and `rpm` (always "not installed", so every spec lands on the install
# path) at the front of PATH.
# The plugin child inherits this process's ENV, and the fake dnf's log
# path travels through it - ENV is process-global, so the whole block
# holds ENV_MUTEX under minitest's parallel workers.
private def with_recording_pkg_managers(dnf_script : String = RECORDING_DNF, &)
  PluginSpecHelper::ENV_MUTEX.synchronize do
    bin_dir = File.tempname("krikri-fake-dnf")
    Dir.mkdir_p(bin_dir)
    dnf = File.join(bin_dir, "dnf")
    File.write(dnf, dnf_script)
    File.chmod(dnf, 0o755)
    dnf5 = File.join(bin_dir, "dnf5")
    File.write(dnf5, RECORDING_DNF5)
    File.chmod(dnf5, 0o755)
    rpm = File.join(bin_dir, "rpm")
    File.write(rpm, FAILING_RPM)
    File.chmod(rpm, 0o755)

    log = File.tempname("krikri-fake-dnv-log")
    previous_path = ENV["PATH"]?
    previous_log = ENV["KRIKRI_FAKE_DNF_LOG"]?
    ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
    ENV["KRIKRI_FAKE_DNF_LOG"] = log
    begin
      yield log
    ensure
      previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
      previous_log ? (ENV["KRIKRI_FAKE_DNF_LOG"] = previous_log) : ENV.delete("KRIKRI_FAKE_DNF_LOG")
      FileUtils.rm_r(bin_dir)
      File.delete(log) if File.exists?(log)
    end
  end
end

# The plugin's baseline option string with none of the new params set:
# -y (non-interactive), the localpkg_gpgcheck forcing from the earlier
# GPG-audit pass, and the historical unconditional `--best` (dnf's own
# built-in default; Ansible's best/nobest default is
# OS-distribution-dependent, so nothing better can be pinned without
# an OS-specific check).
BASELINE_OPTIONS = "-y --setopt=localpkg_gpgcheck=1 --best"

def recorded_install_command(log : String, invocations : Int32 = 1) : String
  lines = File.read_lines(log)
  lines.size.must_equal(invocations)
  lines[invocations - 1]
end

describe "dnf plugin - parameter coverage (CLI-invocation shape)" do
  exclusive!

  it "builds the documented baseline when none of the new params are set" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "fake-pkg", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  # dnf.py: `allowerasing` -> base.resolve(allow_erasing=self.allowerasing)
  # - dnf's own --allowerasing transaction flag.
  it "passes allowerasing: true through as --allowerasing" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"         => "fake-pkg",
        "state"        => "present",
        "allowerasing" => "true",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} --allowerasing fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.best = not self.nobest` when nobest is
  # given, `conf.best = self.best` otherwise. There is no `best:` module
  # parameter in Ansible's yumdnf argument spec (only `nobest`) -
  # a `best:` mapping existed here briefly and was removed (Ansible
  # rejects it as an unsupported parameter); the nobest cases below cover
  # the mapping, and the argument-spec rejection spec covers the rest.

  it "maps nobest: true to --nobest (the inverted form of best:)" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"   => "fake-pkg",
        "state"  => "present",
        "nobest" => "true",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install -y --setopt=localpkg_gpgcheck=1 --nobest fake-pkg")
    end
  end

  it "maps nobest: false to --best" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"   => "fake-pkg",
        "state"  => "present",
        "nobest" => "false",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.cacheonly = True` - dnf's -C/--cacheonly.
  it "passes cacheonly: true through as --cacheonly" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"      => "fake-pkg",
        "state"     => "present",
        "cacheonly" => "true",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} --cacheonly fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.config_file_path = conf_file` (after an
  # os.access readability check) - dnf's -c/--config.
  it "passes conf_file through as --config (single-quoted)" do
    conf = PluginSpecHelper.tmp_path("other.conf")
    Dir.mkdir_p(File.dirname(conf))
    File.write(conf, "[main]\n")
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"      => "fake-pkg",
        "state"     => "present",
        "conf_file" => conf,
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} --config=#{conf} fake-pkg")
    end
  end

  # dnf.py _configure_base: appends to conf.disable_excludes - dnf's
  # --disableexcludes=[all|main|repoid].
  it "passes disable_excludes through as --disableexcludes" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"             => "fake-pkg",
        "state"            => "present",
        "disable_excludes" => "main",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} --disableexcludes=main fake-pkg")
    end
  end

  # dnf.py _base: `base.init_plugins(set(self.disable_plugin),
  # set(self.enable_plugin))` - dnf's --enableplugin/--disableplugin,
  # per-transaction only. List params can arrive as a JSON array string
  # (how the PluginManager serializes lists) or a comma-separated string
  # (Ansible's own listify_comma_sep_strings_in_list).
  it "expands enable_plugin/disable_plugin (JSON array form) to one flag per name" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"           => "fake-pkg",
        "state"          => "present",
        "enable_plugin"  => %(["versionlock", "supspeed"]),
        "disable_plugin" => %(["fastestmirror"]),
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --enableplugin=versionlock --enableplugin=supspeed --disableplugin=fastestmirror fake-pkg")
    end
  end

  it "expands enable_plugin/disable_plugin (comma-separated form) to one flag per name" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"           => "fake-pkg",
        "state"          => "present",
        "enable_plugin"  => "versionlock,supspeed",
        "disable_plugin" => "fastestmirror",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --enableplugin=versionlock --enableplugin=supspeed --disableplugin=fastestmirror fake-pkg")
    end
  end

  # dnf.py _specify_repositories: `for rid in self.enablerepo:
  # base.repo.enableRepo(rid)` - dnf's --enablerepo/--disablerepo, one
  # flag per repo. Both are list-typed, so a task writing
  # `enablerepo: "{{ list_var }}"` (adfinis.icinga2_agent) reaches the
  # plugin as the JSON array the wire serializes the rendered list to -
  # comma-splatting that text fused the members with their brackets and
  # quotes (`--enablerepo=[epel`), and dnf then read each fused string
  # as an unknown repo, so the transaction ran without the very repos
  # real enables (issue #2426).
  it "expands enablerepo/disablerepo (JSON array form) to one flag per repo" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"        => "fake-pkg",
        "state"       => "present",
        "enablerepo"  => %(["epel", "rhel-7-server-optional-rpms"]),
        "disablerepo" => %(["epel-debuginfo"]),
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install -y --enablerepo=epel --enablerepo=rhel-7-server-optional-rpms --disablerepo=epel-debuginfo --setopt=localpkg_gpgcheck=1 --best fake-pkg")
    end
  end

  it "expands enablerepo/disablerepo (comma-separated form) to one flag per repo" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"        => "fake-pkg",
        "state"       => "present",
        "enablerepo"  => "epel, rhel-7-server-optional-rpms",
        "disablerepo" => "epel-debuginfo",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install -y --enablerepo=epel --enablerepo=rhel-7-server-optional-rpms --disablerepo=epel-debuginfo --setopt=localpkg_gpgcheck=1 --best fake-pkg")
    end
  end

  # dnf.py _configure_base: extends conf.exclude - dnf's --exclude.
  # Globs must reach dnf unexpanded, so they're shell-quoted.
  it "expands exclude (JSON array form) to one quoted --exclude per name" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"    => "fake-pkg",
        "state"   => "present",
        "exclude" => %(["kernel*", "vim*"]),
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --exclude=kernel* --exclude=vim* fake-pkg")
    end
  end

  it "expands exclude (comma-separated string form) to one quoted --exclude per name" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"    => "fake-pkg",
        "state"   => "present",
        "exclude" => "kernel*, vim*",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --exclude=kernel* --exclude=vim* fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.installroot = installroot` - dnf's
  # --installroot. "/" is dnf's own default, so it isn't emitted.
  it "passes installroot through as --installroot and omits the default /" do
    root = PluginSpecHelper.tmp_path("sysimage")
    Dir.mkdir_p(root)
    os_release = File.read("/etc/os-release")
    version_match = os_release.match(/(?m)^VERSION_ID="([^"]+)"/)
    raise "no VERSION_ID in /etc/os-release" unless version_match
    releasever = version_match[1].split('.').first
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"        => "fake-pkg",
        "state"       => "present",
        "installroot" => root,
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --installroot=#{root} --setopt=varsdir=#{root}/etc/dnf/vars --releasever=#{releasever} fake-pkg")

      result2 = PluginSpecHelper.run("dnf", {
        "name"        => "fake-pkg",
        "state"       => "present",
        "installroot" => "/",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result2["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log, 2).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.substitutions['releasever'] =
  # self.releasever` - dnf's --releasever.
  it "passes releasever through as --releasever" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"       => "fake-pkg",
        "state"      => "present",
        "releasever" => "9",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --releasever=9 fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.sslverify = sslverify` (default true).
  # dnf's CLI surface for the conf option is --setopt=sslverify=...
  it "maps sslverify: false to --setopt=sslverify=False and leaves the default silent" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"      => "fake-pkg",
        "state"     => "present",
        "sslverify" => "false",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install -y --setopt=localpkg_gpgcheck=1 --best --setopt=sslverify=False fake-pkg")
    end
  end

  # dnf.py _configure_base: `conf.downloadonly = True` and, only when
  # download_only is set, `conf.destdir = download_dir` - dnf's
  # --downloadonly / --downloaddir.
  it "maps download_only: true to --downloadonly and adds --downloaddir only alongside it" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"          => "fake-pkg",
        "state"         => "present",
        "download_only" => "true",
        "download_dir"  => "/tmp/rpms",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal(
        "install #{BASELINE_OPTIONS} --downloadonly --downloaddir=/tmp/rpms fake-pkg")

      # download_dir without download_only has no effect - exactly as in
      # Ansible (conf.destdir is only set when download_only is set).
      result2 = PluginSpecHelper.run("dnf", {
        "name"         => "fake-pkg",
        "state"        => "present",
        "download_dir" => "/tmp/rpms",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result2["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log, 2).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  # validate_certs / lock_timeout are accepted no-ops for the dnf
  # backend, matching ansible-core's own dnf.py:
  # - validate_certs only applies controller-side when Ansible
  #   fetches an https RPM URL itself (fetch_file in dnf.py's
  #   _parse_spec_group_file); krikri installs URL rpms on-target via
  #   dnf itself, so there is no controller fetch to validate;
  # - lock_timeout is read in the shared yumdnf base but never
  #   referenced anywhere in dnf.py's implementation (the dnf python
  #   API waits on its own lock internally; only the retired yum
  #   backend consumed it).
  # install_repoquery was REMOVED from the shared yumdnf spec in 2.21
  # (live-verified vs 2.21.6 - 2.19 still accepted it as a documented
  # no-op), so it now fails as an unsupported parameter.
  it "accepts validate_certs/lock_timeout as documented no-ops" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"           => "fake-pkg",
        "state"          => "present",
        "validate_certs" => "false",
        "lock_timeout"   => "90",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  it "rejects install_repoquery as unsupported (2.21 removed it from the yumdnf spec)" do
    with_recording_pkg_managers do |_log|
      result = PluginSpecHelper.run("dnf", {
        "name"              => "fake-pkg",
        "state"             => "present",
        "install_repoquery" => "false",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("module: install_repoquery")
      result["msg"].as_s.must_include("Unsupported parameters for (ansible.legacy.dnf) module")
    end
  end

  # use_backend's choice list is never enforced by a module: real's dnf
  # ACTION plugin strips the key before dispatching - so a bogus value
  # never reaches a module choices check: it falls through to the pkg_mgr
  # fact fetch, and on a dnf-fact host (this spec's vars) the fact
  # resolves and the task proceeds (live-verified vs 2.21.6, issue
  # #2538: `use_backend: banana` failed with the detection tuple only
  # because the host fact was apt). Valid choices DISPATCH: dnf5 runs the
  # dnf5 module's own transaction machinery through the dnf5 binary
  # (issue #3119's capture round - the action plugin rewrites the
  # dispatch target, so `use_backend: dnf5` behaves exactly like a
  # `dnf5:` task).
  it "routes use_backend to the backend module instead of validating choices" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"           => "fake-pkg",
        "state"          => "present",
        "use_backend"    => "dnf5",
        "_libdnf5_probe" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("dnf5 install #{BASELINE_OPTIONS} fake-pkg")

      bad = PluginSpecHelper.run("dnf", {
        "name"        => "fake-pkg",
        "state"       => "present",
        "use_backend" => "portage",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(bad["failed"]?.try(&.as_bool)).must_equal(true)
      File.read_lines(log).size.must_equal(2)
    end
  end
end

# Issue #280 (Rocky 9, zorlin.rust, round round29879595): `dnf: name:
# [curl, gcc], state: present` on a host with curl-minimal installed -
# curl-minimal Provides: the "curl" capability - must still reach the
# install batch. Real ansible resolves `curl` to the repo package of
# that exact name and fails the task with dnf's own Depsolve Error
# (curl conflicts with curl-minimal; rc 1, results [] and no failures
# key at all, issue #989), while the whatprovides fallback in
# package_installed? classified curl as already installed and the task
# reported ok/changed, installing only gcc. Verified live:
# `dnf -q list --available curl` exits 0 there,
# `dnf -q list --available php-json` (a purely virtual name with no
# repo row of its own) exits 1. dnf/rpm are not on the spec host, so a
# dispatching fake rpm/dnf builds the Rocky resolution table by hand:
# plain `rpm -q` never matches, the whatprovides lookup matches what
# KRIKRI_FAKE_RPM_PROVIDES lists, the availability probe matches what
# KRIKRI_FAKE_DNF_AVAILABLE lists, and KRIKRI_FAKE_DNF_DEPSOLVE turns
# the install invocation into the depsolve failure real dnf printed.
private ISSUE280_PROBLEM_BLOCK = [
  " Problem: problem with installed package curl-minimal-7.76.1-26.el9_3.2.0.1.x86_64",
  "  - package curl-minimal-7.76.1-40.el9.x86_64 from baseos conflicts with curl provided by curl-7.76.1-40.el9_8.8.x86_64 from baseos",
  "  - cannot install the best candidate for the job",
].join("\n")

# What the real dnf CLI printed to stderr on that host's `dnf install
# curl` attempt - the Problem block inside the Error: framing, plus
# its trailing "(try to add ...)" hint line, which the module's own
# parse (and krikri's depsolve_failure_msg) deliberately leaves out.
private ISSUE280_DEPSOLVE_STDERR = [
  "Error: ",
  ISSUE280_PROBLEM_BLOCK,
  "(try to add '--skip-broken' to skip uninstallable packages or '--nobest' to use not only best candidate packages)",
].join("\n")

# The module's own catch ("Depsolve Error occurred: " + the exception),
# not the CLI's trailing "(try to add ..." hint line.
private ISSUE280_DEPSOLVE_MSG = "Depsolve Error occurred: \n" + ISSUE280_PROBLEM_BLOCK

private ISSUE280_RPM = <<-'SH'
#!/bin/sh
[ "$2" = "--whatprovides" ] || exit 1
for n in ${KRIKRI_FAKE_RPM_PROVIDES:-}; do
  [ "$3" = "$n" ] && exit 0
done
exit 1
SH

private ISSUE280_DNF = <<-'SH'
#!/bin/sh
# Logs EVERY voyage including the availability probe (unlike the
# shared RECORDING_DNF above) so these specs can assert the exact
# question dnf got asked before anything was installed.
printf '%s\n' "$*" >> "${KRIKRI_FAKE_DNF_LOG:?}"
case "$2/$3" in
  "list/--available")
    # Every requested spec rides in ONE invocation (issue #904), so each
    # carried name answers with a row like real dnf prints and the
    # invocation exits 0 as soon as any of them matched.
    found=1
    for n in "$@"; do
      for a in ${KRIKRI_FAKE_DNF_AVAILABLE:-}; do
        if [ "$n" = "$a" ]; then
          printf '%s.x86_64  1.0-1.el9  fake\n' "$n"
          found=0
          break
        fi
      done
    done
    exit $found
    ;;
esac
if [ -n "${KRIKRI_FAKE_DNF_DEPSOLVE:-}" ]; then
  printf '%s\n' "${KRIKRI_FAKE_DNF_DEPSOLVE}" >&2
  exit 1
fi
echo "Installed:"
echo "  fake-pkg"
exit 0
SH

# Installs the dispatching fake rpm/dnf and a fresh argv log at the
# front of PATH. Unlike #with_recording_pkg_managers this dummy dnf
# logs EVERY invocation including the availability probe, so a spec
# can assert the exact probe/install sequence. Like the helper above,
# everything travels through ENV; the fake dnf is answered by ANY dnf
# run in the process, including one a concurrent test starts without
# opting into ENV_MUTEX (a dnf/yum unit spec's own in-process plugin
# run then logged its autoremove into this spec's argv log), so the
# describes using it are `exclusive!` rather than merely serial:
# ENV_MUTEX alone only keeps serial-vs-serial apart.
private def with_issue280_pkg_managers(provides : Array(String) = [] of String, available : Array(String) = [] of String, depsolve : Bool = false, &)
  PluginSpecHelper::ENV_MUTEX.synchronize do
    bin_dir = File.tempname("krikri-issue280-fakes")
    Dir.mkdir_p(bin_dir)
    rpm = File.join(bin_dir, "rpm")
    File.write(rpm, ISSUE280_RPM)
    File.chmod(rpm, 0o755)
    dnf = File.join(bin_dir, "dnf")
    File.write(dnf, ISSUE280_DNF)
    File.chmod(dnf, 0o755)

    log = File.tempname("krikri-issue280-dnf-log")
    previous_path = ENV["PATH"]?
    previous_log = ENV["KRIKRI_FAKE_DNF_LOG"]?
    previous_provides = ENV["KRIKRI_FAKE_RPM_PROVIDES"]?
    previous_available = ENV["KRIKRI_FAKE_DNF_AVAILABLE"]?
    previous_depsolve = ENV["KRIKRI_FAKE_DNF_DEPSOLVE"]?
    ENV["PATH"] = "#{bin_dir}:#{ENV["PATH"]?}"
    ENV["KRIKRI_FAKE_DNF_LOG"] = log
    ENV["KRIKRI_FAKE_RPM_PROVIDES"] = provides.join(" ")
    ENV["KRIKRI_FAKE_DNF_AVAILABLE"] = available.join(" ")
    ENV["KRIKRI_FAKE_DNF_DEPSOLVE"] = depsolve ? ISSUE280_DEPSOLVE_STDERR : ""
    begin
      yield log
    ensure
      previous_path ? (ENV["PATH"] = previous_path) : ENV.delete("PATH")
      previous_log ? (ENV["KRIKRI_FAKE_DNF_LOG"] = previous_log) : ENV.delete("KRIKRI_FAKE_DNF_LOG")
      previous_provides ? (ENV["KRIKRI_FAKE_RPM_PROVIDES"] = previous_provides) : ENV.delete("KRIKRI_FAKE_RPM_PROVIDES")
      previous_available ? (ENV["KRIKRI_FAKE_DNF_AVAILABLE"] = previous_available) : ENV.delete("KRIKRI_FAKE_DNF_AVAILABLE")
      previous_depsolve ? (ENV["KRIKRI_FAKE_DNF_DEPSOLVE"] = previous_depsolve) : ENV.delete("KRIKRI_FAKE_DNF_DEPSOLVE")
      FileUtils.rm_r(bin_dir)
      File.delete(log) if File.exists?(log)
    end
  end
end

describe "dnf plugin - same-name repo package vs a Provides: match (issue 280)" do
  exclusive!

  it "sends an available-name package to the install batch despite a Provides: match" do
    with_issue280_pkg_managers(provides: ["curl"], available: ["curl"]) do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "curl", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read_lines(log).must_equal([
        "-q list --available curl",
        "install #{BASELINE_OPTIONS} curl",
      ])
    end
  end

  it "keeps a purely virtual name on the Provides: fallback (no repo row)" do
    with_issue280_pkg_managers(provides: ["php-json"], available: [] of String) do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "php-json", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Nothing to do")
      # The probe finds no repo row, so the name stays 'installed' via
      # its Provides: and no install transaction may run. Issue #1019:
      # the no-op still runs dnf's own metadata load before it can know
      # the transaction is empty (ansible's fill_sack() happens before
      # any resolution) - a never-transacting probe (--nobest,
      # --setopt=tsflags=test), not an install.
      File.read_lines(log).must_equal([
        "-q list --available php-json",
        "install -y --setopt=localpkg_gpgcheck=1 --nobest --setopt=tsflags=test php-json",
      ])
    end
  end

  it "fails the [curl, gcc] batch with dnf's own depsolve error, like real dnf" do
    with_issue280_pkg_managers(provides: ["curl"], available: ["curl", "gcc"], depsolve: true) do |log|
      result = PluginSpecHelper.run("dnf", {"name" => %(["curl", "gcc"]), "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(ISSUE280_DEPSOLVE_MSG)
      # No spec went unresolvable, so ansible-core 2.21's dnf module
      # wrapper has no `failures` list to forward and drops the key
      # (issue #989).
      result.as_h.has_key?("failures").must_equal(false)
      result["results"].as_a.must_equal([] of JSON::Any)
      result["rc"].as_i.must_equal(1)
      result.as_h.keys.first(5).must_equal Krikri::PluginHelpers::DnfInstallFailures::DNF_DEPSOLVE_EMPTY_FAILURE_ORDER
      # Both names travel in ONE install batch - the divergence seen on
      # the real host was gcc silently installing on its own while the
      # batch only ever saw gcc. Only curl needs the repo-row probe (its
      # Provides: hit); gcc has no Provides: fallback to disambiguate, so
      # it skips its own dnf startup (issue #2985).
      File.read_lines(log).last.must_equal(
        "install #{BASELINE_OPTIONS} curl gcc")
      File.read_lines(log).first(1).must_equal([
        "-q list --available curl",
      ])
    end
  end
end

# Issue #1115 (kpg 000013-multi-dnf-chaos, Rocky 10 podman): `dnf: name:
# bash, state: present, security: true, exclude: [...]` on a host where
# bash is already installed. Real marks nothing for the installed spec
# and resolves an EMPTY goal, so the advisory/exclude filters configured
# on the Base never bite and the task reads ok ("Nothing to do"). This
# engine's no-op resolution probe names the installed spec on the CLI
# itself, where dnf DOES apply those filters to the named goal
# (`dnf install --security bash` and `dnf install --exclude=bash bash`
# on installed bash both exit 1 "Unable to find a match: bash",
# live-verified Rocky 10) and the task fatal'd with
# "No package bash available." - so the probe runs without them.
describe "dnf plugin - no-op resolution probe vs goal filters (issue 1115)" do
  exclusive!

  it "keeps the security/bugfix/exclude goal filters out of the installed-package no-op probe" do
    with_issue280_pkg_managers(provides: ["bash"], available: [] of String) do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"     => "bash",
        "state"    => "present",
        "security" => "true",
        "bugfix"   => "true",
        "exclude"  => "bash",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["msg"].as_s.must_equal("Nothing to do")
      File.read_lines(log).last.must_equal(
        "install -y --setopt=localpkg_gpgcheck=1 --nobest --exclude=bash --setopt=tsflags=test bash")
    end
  end
end

# Issue #299 (Rocky 9, sthdev.update_packages, round round29880181):
# `name: '*'+state: latest` is ansible's base.upgrade_all() branch
# (dnf.py), which resolves with the dnf Python API's conf.best=False
# no matter what the nobest param says - the API's Base() never reads
# /etc/dnf/dnf.conf. This shim is instead a dnf CLI process that does
# read dnf.conf, and Rocky's best=True in there is what made the same
# task hard-fail with dnf's "Depsolve Error occurred: ... conflicting
# requests" rc=2 - first with the unconditional `--best`, then again
# with the flag merely unforced. The upgrade verb's argv therefore
# pins --nobest unconditionally here, the same way the per-package
# specs above pin theirs; the dnf.py citations behind each
# expectation live in handle_upgrade_all's comment.
describe "dnf plugin - '*' upgrade-all best handling (issue 299)" do
  exclusive!

  # dnf.py has nothing that turns best on for the bare upgrade_all
  # goal, and this CLI would otherwise pick dnf.conf's best=True up -
  # so the bare form carries --nobest outright, right where the
  # per-package baseline keeps --best.
  it "pins --nobest on the upgrade verb for name: '*'" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "*", "state" => "latest"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("upgrade -y --setopt=localpkg_gpgcheck=1 --nobest")
    end
  end

  # nobest: true is the only direction dnf.py itself forces for every
  # operation (`if self.nobest: conf.best = 0`), which is already the
  # direction this path pins - so the expected argv stays the same
  # single --nobest, never two.
  it "still passes --nobest for nobest: true on the upgrade-all path" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"   => "*",
        "state"  => "latest",
        "nobest" => "true",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("upgrade -y --setopt=localpkg_gpgcheck=1 --nobest")
    end
  end

  # nobest: false maps to --best only on the per-package-spec branch,
  # where dnf.py forces `conf.best = not self.nobest`; on the bare
  # upgrade_all goal it has nothing to set, so the goal still resolves
  # with the API's best=False and this shim must pin that with
  # --nobest too - a literal --best here would resurrect the
  # dnf.conf-driven Depsolve Error ansible's own run avoids.
  it "passes --nobest, not --best, for explicit nobest: false on the upgrade-all path" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"   => "*",
        "state"  => "latest",
        "nobest" => "false",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("upgrade -y --setopt=localpkg_gpgcheck=1 --nobest")
    end
  end

  # The per-package-spec branch is the one place dnf.py forces best
  # upward for a task that never said nobest (`conf.best =
  # not self.nobest`, in-file comment: "Thus, we still need to
  # explicitly set it here"), so a named package at state: latest
  # keeps the --best baseline rather than this path's --nobest pin.
  it "keeps --best on the per-package path for a specific package at state: latest" do
    with_recording_pkg_managers do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "fake-pkg", "state" => "latest"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      recorded_install_command(log).must_equal("install #{BASELINE_OPTIONS} fake-pkg")
    end
  end

  # Issue #904: Ansible's dnf module hands the whole `name:` list to ONE
  # depsolve, so the repo-row question costs one dnf startup per task -
  # not one per name. The engine used to probe each name separately,
  # which is why a `perl(Module)` capability list ran ~2.7s per entry and
  # a long list took minutes. Every requested spec has to reach dnf in a
  # single `list --available` invocation.
  it "probes repo availability once for a whole capability-name list" do
    names = ["perl(strict)", "perl(warnings)", "perl(File::Spec)"]
    with_issue280_pkg_managers(provides: names, available: [] of String) do |log|
      result = PluginSpecHelper.run("dnf", {
        "name"  => %(["perl(strict)", "perl(warnings)", "perl(File::Spec)"]),
        "state" => "present",
      }, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)

      availability = File.read_lines(log).select(&.starts_with?("-q list --available"))
      availability.size.must_equal(1)
      availability[0].includes?("perl(strict)").must_equal(true)
      availability[0].includes?("perl(warnings)").must_equal(true)
      availability[0].includes?("perl(File::Spec)").must_equal(true)
    end
  end
end

# Issue #2985: a plain package nothing installed Provides: already has its
# answer from the batched rpm probe, so asking the repos about it is a full
# dnf CLI startup real ansible's single in-process resolve never pays. On
# the role's async dnf install that extra startup pushed the job past its
# first poll tick and printed an ASYNC POLL line real never emitted.
describe "dnf plugin - installed-state probe skips repo rows for plain missing names (issue 2985)" do
  exclusive!

  it "installs a missing package without a list --available probe first" do
    with_issue280_pkg_managers(available: ["httpd"]) do |log|
      result = PluginSpecHelper.run("dnf", {"name" => "httpd", "state" => "present"}, vars: {"ansible_pkg_mgr" => "dnf"})
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read_lines(log).must_equal([
        "install #{BASELINE_OPTIONS} httpd",
      ])
    end
  end
end
