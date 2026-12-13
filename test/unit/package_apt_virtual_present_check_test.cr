require "../minitest_helper"
require "file_utils"

# Issue #2039 (bertvv.samba, round round29932500): `package: state=present`
# on a PURELY VIRTUAL package name whose lone provider is installed
# reported changed in CHECK mode where real ansible reports ok. The role's
# `samba_packages` list carries samba-client, which apt only knows as
# virtual (provided solely by smbclient on the round's ubuntu host as well
# as here), and apt.py's package_status() resolves such a name through its
# one provider: since the provider is installed the name never reaches
# apt-get's command line at all. This engine's installed pre-check only
# ever asked dpkg for the literal names, so a satisfied virtual name fell
# through to the check-mode `apt-get install --simulate` run, whose
# reached-apt-get result is changed=true (live-verified vs ansible-playbook
# 2.21.6: `package: {name: [samba-common, samba-client]}` is ok there and
# changed here). apt.cr already resolves this (issue #1102,
# apt_virtual_present_check_test.cr); package: is a separate dispatch and
# never did.
#
# The plugin binary is driven for real with fake
# `apt-cache`/`dpkg-query`/`apt-get` shims on the task's `_environment`
# PATH (the apt_virtual_present_check_test.cr pattern - no process-wide
# ENV mutation), so apt-get can never reach the real system.

private def with_apt_virtual_present_shims(provider_installed : Bool, multiple_providers : Bool = false, &)
  dir = PluginSpecHelper.tmp_path("fake-package-apt-virtual")
  log = PluginSpecHelper.tmp_path("package-apt-virtual-get-invocations")
  FileUtils.rm_r(dir) if File.exists?(dir)
  File.delete(log) if File.exists?(log)
  Dir.mkdir_p(dir)

  dpkg_query_shim = <<-'SH'
    #!/bin/sh
    for arg in "$@"; do
      case "$arg" in
        samba-common) printf 'ii  2:4.22.11 samba-common\n' ;;
        smbclient)
          if [ "$KRIKRI_2039_PROVIDER" = "installed" ]; then
            printf 'ii  2:4.22.11 smbclient\n'
          fi
          ;;
      esac
    done
    exit 0
    SH
  apt_cache_shim = <<-'SH'
    #!/bin/sh
    case "$1 $2" in
      "policy samba-client")
        printf 'samba-client:\n  Installed: (none)\n  Candidate: (none)\n  Version table:\n'
        ;;
      "showpkg samba-client")
        printf 'Package: samba-client\nVersions: \n\nReverse Provides: \n'
        printf 'smbclient 2:4.22.11 (= 2:4.22.11)\n'
        if [ "$KRIKRI_2039_PROVIDERS" = "multiple" ]; then
          printf 'samba-libs 2:4.22.11 (= 2:4.22.11)\n'
        fi
        ;;
      *)
        echo "fake apt-cache shim: refusing $*" >&2
        exit 99
        ;;
    esac
    SH
  apt_get_shim = <<-SH
    #!/bin/sh
    echo "$@" >> "#{log}"
    echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
    exit 0
    SH
  File.write(File.join(dir, "dpkg-query"), dpkg_query_shim)
  File.write(File.join(dir, "apt-cache"), apt_cache_shim)
  File.write(File.join(dir, "apt-get"), apt_get_shim)
  ["dpkg-query", "apt-cache", "apt-get"].each do |name|
    File.chmod(File.join(dir, name), 0o755)
  end

  env = {
    "PATH"                  => "#{dir}:/usr/bin:/bin",
    "KRIKRI_2039_PROVIDER"  => provider_installed ? "installed" : "absent",
    "KRIKRI_2039_PROVIDERS" => multiple_providers ? "multiple" : "one",
  }.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
  end
end

describe "package:/apt state=present on a virtual name whose lone provider is installed (issue 2039)" do
  it "reports ok in check mode without ever running apt-get" do
    with_apt_virtual_present_shims(provider_installed: true) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => "samba-common,samba-client",
        "state"               => "present",
        "use"                 => "apt",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      # apt.py's unchanged-present exit_json(changed, cache_updated,
      # cache_update_time): no msg, and none of the simulate run's keys.
      result.as_h.has_key?("msg").must_equal(false)
      result.as_h.has_key?("stdout").must_equal(false)
      File.exists?(log).must_equal(false)
    end
  end

  it "still runs apt-get in check mode when the lone provider is absent" do
    with_apt_virtual_present_shims(provider_installed: false) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => "samba-common,samba-client",
        "state"               => "present",
        "use"                 => "apt",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      # Real's "let apt-get sort it out" path passes the name bare - a
      # purely virtual name has no candidate version of its own to pin -
      # and only the names that still need installing, which here is just
      # the virtual one: apt.py's install() leaves the already-installed
      # samba-common off its apt-get list (issue #2216).
      File.read(log).must_include("install samba-client")
      File.read(log).wont_include("samba-common")
      File.read(log).wont_include("samba-client=")
    end
  end

  it "still runs apt-get in check mode for a virtual name with several providers" do
    with_apt_virtual_present_shims(provider_installed: true, multiple_providers: true) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => "samba-common,samba-client",
        "state"               => "present",
        "use"                 => "apt",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(true)
      # Several providers means apt.py cannot tell whether the name is
      # satisfied, so the virtual name itself is appended; the installed
      # samba-common still stays off the list (issue #2216).
      File.read(log).must_include("install samba-client")
      File.read(log).wont_include("samba-common")
    end
  end

  it "does not treat the virtual name as a removal target for state: absent" do
    with_apt_virtual_present_shims(provider_installed: true) do |env, log|
      result = PluginSpecHelper.run("package", {
        "name"                => "samba-client",
        "state"               => "absent",
        "use"                 => "apt",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      # apt.py's remove() asks package_status with state='absent', which
      # answers a name with no cache entry as not installed and never
      # consults providers - so nothing is removed.
      result["changed"].as_bool.must_equal(false)
      File.exists?(log).must_equal(false)
    end
  end
end
