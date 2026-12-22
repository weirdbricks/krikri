require "../minitest_helper"
require "file_utils"

# Issue #3215: virtual-package provider selection when SEVERAL providers
# exist and one of them is already installed (the audit had only ever tried
# awk / debconf-2.0 in check mode). ansible-core 2.21.6's package_status()
# resolves a cache-miss name through get_providing_packages() and folds the
# provider's own installed status in ONLY for a LONE provider; with more
# than one provider it answers (False, False, True, False) no matter that
# one of them is installed, so install() hands the BARE virtual name to
# apt-get and reports changed=True unconditionally for a reached
# apt-get install - an already-installed provider never makes the task
# idempotent, and apt-get (not the module) is what sorts the provider out.
# Verified against ansible-core 2.21.6's apt.py (package_status/install)
# and Debian 13's python3-apt get_providing_packages (candidate_only=True:
# an installed provider's candidate still provides, so installed-ness
# never changes the provider list either).
#
# The plugin is driven through the real plugin binary with fake
# apt-cache/dpkg-query/apt-get/apt-mark shims on PATH (the
# apt_virtual_present_check_test.cr pattern - no process-wide ENV
# mutation). apt-get and apt-mark log their argv and can never reach the
# real system; dpkg-query answers installed lines for the installed
# provider so any probe of it would see it. apt-get's exit/stderr are
# configurable: real apt-get on Debian 13 refuses a multi-provider
# virtual name outright ("E: Package 'awk' has no installation
# candidate", live-verified via ansible 2.21.6 check mode on a host with
# mawk installed - the module relays that failure verbatim), while the
# exit-0 shape pins install()'s unconditional changed=True for a
# reached apt-get.
private def with_apt_virtual_multi_provider_shims(provider_installed : Bool,
                                                  apt_get_exit : Int32 = 0,
                                                  apt_get_stderr : String = "", &)
  dir = PluginSpecHelper.tmp_path("fake-apt-virtual-multi")
  log = PluginSpecHelper.tmp_path("apt-get-virtual-multi-invocations")
  mark_log = PluginSpecHelper.tmp_path("apt-mark-virtual-multi-invocations")
  FileUtils.rm_r(dir) if File.exists?(dir)
  File.delete(log) if File.exists?(log)
  File.delete(mark_log) if File.exists?(mark_log)
  Dir.mkdir_p(dir)

  apt_cache_shim = <<-'SH'
    #!/bin/sh
    case "$1 $2" in
      "policy awk")
        printf 'awk:\n  Installed: (none)\n  Candidate: (none)\n  Version table:\n'
        ;;
      "showpkg awk")
        printf 'Package: awk\nVersions: \n\nReverse Provides: \nmawk 1.2.3 (= 1.2.3)\ngawk 1.2.3 (= 1.2.3)\n'
        ;;
      "policy debconf-2.0")
        printf 'debconf-2.0:\n  Installed: (none)\n  Candidate: (none)\n  Version table:\n'
        ;;
      "showpkg debconf-2.0")
        printf 'Package: debconf-2.0\nVersions: \n\nReverse Provides: \ndebconf 1.5 (= 1.5)\ncdebconf 0.5 (= 0.5)\n'
        ;;
      *)
        echo "fake apt-cache shim: refusing $*" >&2
        exit 99
        ;;
    esac
    SH
  dpkg_query_shim = <<-'SH'
    #!/bin/sh
    if [ "$KRIKRI_APT_PROVIDER_STATUS" = "installed" ]; then
      case "$*" in
        *mawk*)
          printf 'ii  1.2.3 mawk\n'
          ;;
        *debconf*)
          printf 'ii  1.5 debconf\n'
          ;;
      esac
    fi
    exit 0
    SH
  apt_get_shim = <<-SH
    #!/bin/sh
    echo "$@" >> "#{log}"
    if [ -n "$KRIKRI_APT_GET_STDOUT" ]; then
      printf '%s\n' "$KRIKRI_APT_GET_STDOUT"
    else
      echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    fi
    if [ -n "$KRIKRI_APT_GET_STDERR" ]; then
      printf '%s\n' "$KRIKRI_APT_GET_STDERR" >&2
    fi
    exit "${KRIKRI_APT_GET_EXIT:-0}"
    SH
  apt_mark_shim = <<-SH
    #!/bin/sh
    echo "$@" >> "#{mark_log}"
    exit 0
    SH
  File.write(File.join(dir, "apt-cache"), apt_cache_shim)
  File.write(File.join(dir, "dpkg-query"), dpkg_query_shim)
  File.write(File.join(dir, "apt-get"), apt_get_shim)
  File.write(File.join(dir, "apt-mark"), apt_mark_shim)
  ["apt-cache", "dpkg-query", "apt-get", "apt-mark"].each do |name|
    File.chmod(File.join(dir, name), 0o755)
  end

  env = {
    "PATH"                       => "#{dir}:/usr/bin:/bin",
    "KRIKRI_APT_PROVIDER_STATUS" => provider_installed ? "installed" : "absent",
    "KRIKRI_APT_GET_EXIT"        => apt_get_exit.to_s,
    "KRIKRI_APT_GET_STDERR"      => apt_get_stderr,
  }.to_json
  begin
    yield env, log, mark_log
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
    File.delete(log) if File.exists?(log)
    File.delete(mark_log) if File.exists?(mark_log)
  end
end

describe "apt virtual name with several providers, one installed (issue 3215)" do
  it "check mode relays apt-get's refusal of the multi-provider virtual name" do
    with_apt_virtual_multi_provider_shims(provider_installed: true,
      apt_get_exit: 100,
      apt_get_stderr: "E: Package 'awk' has no installation candidate") do |env, log, _|
      result = PluginSpecHelper.run("apt", {
        "name"                => "awk",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_include("install 'awk''")
      result["msg"].as_s.must_include("failed: E: Package 'awk' has no installation candidate")
      # package_status()'s multi-provider branch keeps the name bare - the
      # installed provider is never substituted, never pinned.
      File.exists?(log).must_equal(true)
      invocation = File.read(log)
      invocation.must_include("install awk")
      invocation.wont_include("awk=")
      invocation.wont_include("mawk")
      invocation.wont_include("gawk")
    end
  end

  it "check mode passes the bare name through with no provider installed" do
    with_apt_virtual_multi_provider_shims(provider_installed: false) do |env, log, _|
      result = PluginSpecHelper.run("apt", {
        "name"                => "awk",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      # package_status()'s multi-provider branch keeps the name bare - the
      # installed provider is never substituted, never pinned.
      File.exists?(log).must_equal(true)
      invocation = File.read(log)
      invocation.must_include("install awk")
      invocation.wont_include("awk=")
      invocation.wont_include("mawk")
      invocation.wont_include("gawk")
    end
  end

  it "normal mode reports changed for a reached apt-get and marks the virtual name manual" do
    with_apt_virtual_multi_provider_shims(provider_installed: true) do |env, log, mark_log|
      result = PluginSpecHelper.run("apt", {
        "name"         => "debconf-2.0",
        "state"        => "present",
        "_environment" => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      File.exists?(log).must_equal(true)
      invocation = File.read(log)
      invocation.must_include("install debconf-2.0")
      invocation.wont_include("debconf-2.0=")
      invocation.wont_include(" debconf ")
      invocation.wont_include("cdebconf")
      File.exists?(mark_log).must_equal(true)
      File.read(mark_log).must_include("manual debconf-2.0")
    end
  end

  it "state=latest check mode hands apt-get the bare name with a provider installed" do
    with_apt_virtual_multi_provider_shims(provider_installed: true) do |env, log, _|
      result = PluginSpecHelper.run("apt", {
        "name"                => "awk",
        "state"               => "latest",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      result.as_h.has_key?("failed").must_equal(false)
      File.exists?(log).must_equal(true)
      invocation = File.read(log)
      invocation.must_include("install awk")
      invocation.wont_include("awk=")
      invocation.wont_include("mawk")
    end
  end
end
