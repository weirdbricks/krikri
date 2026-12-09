require "../minitest_helper"
require "file_utils"

# Issue #2473 (delphix.target-host): `apt: state=present` on an
# arch-qualified name (`libc6:i386`) that IS installed reported changed in
# CHECK mode where real ansible reports ok.
#
# Real apt.py resolves each requested name through python-apt, whose
# installed-ness lookup keys on exactly the arch-qualified spelling the task
# wrote - so `libc6:i386` is a satisfied name and never reaches apt-get,
# whose reached result is changed=True on every check-mode install. This
# engine's dpkg pre-check keyed its status hash on the bare name alone, so
# the requested `libc6:i386` never found its own entry, fell through to
# `apt-get install --simulate`, and reported changed.
#
# The plugin is driven through the real plugin binary with
# `dpkg-query`/`apt-cache`/`apt-get` shims on PATH (the
# apt_virtual_present_check_test.cr pattern - no process-wide ENV
# mutation): the shims decide what dpkg says is installed, so the case is
# the same on every host.

private def with_apt_arch_qualified_shims(i386_installed : Bool, &)
  dir = PluginSpecHelper.tmp_path("fake-apt-arch-qualified")
  log = PluginSpecHelper.tmp_path("apt-arch-qualified-get-calls")
  FileUtils.rm_r(dir) if File.exists?(dir)
  File.delete(log) if File.exists?(log)
  Dir.mkdir_p(dir)

  # `$*` carries both the plugin's format string and the requested names.
  # dpkg-query prints one line per requested package it knows, and
  # `${binary:Package}` (what the plugin asks dpkg for) spells a
  # co-installable multi-arch package arch-qualified - `libc6:i386` for the
  # foreign-arch instance, `libc6:amd64` for the native one.
  dpkg_query_shim = <<-'SH'
    #!/bin/sh
    if [ "$KRIKRI_APT_I386_STATE" = "installed" ]; then
      case "$*" in
        *libc6:i386*) printf 'ii  2.39-0ubuntu8.13 libc6:i386\n' ;;
      esac
    else
      case "$*" in
        *libc6*) printf 'ii  2.39-0ubuntu8.13 libc6:amd64\n' ;;
      esac
    fi
    exit 0
    SH
  # Only a name the dpkg probe MISSED is resolved for a candidate, so this
  # shim's absent log line is the "an installed arch-qualified name is never
  # looked up" assertion.
  apt_cache_shim = <<-'SH'
    #!/bin/sh
    if [ "$1 $2" = "policy libc6:i386" ]; then
      printf 'libc6:i386:\n  Installed: (none)\n  Candidate: 2.39-0ubuntu8.13\n  Version table:\n'
      exit 0
    fi
    echo "fake apt-cache shim: refusing $*" >&2
    exit 99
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
    "KRIKRI_APT_I386_STATE" => i386_installed ? "installed" : "absent",
  }.to_json
  begin
    yield env, log
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
    File.delete(log) if File.exists?(log)
  end
end

describe "apt state=present on an installed arch-qualified name (issue 2473)" do
  it "reports ok in check mode without ever running apt-get" do
    with_apt_arch_qualified_shims(i386_installed: true) do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"                => "libc6:i386",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      result["changed"].as_bool.must_equal(false)
      result.as_h.has_key?("failed").must_equal(false)
      File.exists?(log).must_equal(false)
    end
  end

  it "still hands a foreign-arch name to apt-get when only the native one is installed" do
    with_apt_arch_qualified_shims(i386_installed: false) do |env, log|
      result = PluginSpecHelper.run("apt", {
        "name"                => "libc6,libc6:i386",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "_environment"        => env,
      })

      # python-apt has no installed `libc6:i386` either, so real apt.py also
      # hands that name to apt-get - which it reports as changed. The native
      # `libc6` stays off the command line: its own entry satisfies it.
      result["changed"].as_bool.must_equal(true)
      calls = File.read(log)
      calls.must_include("libc6:i386=2.39-0ubuntu8.13")
      calls.includes?("'libc6=").must_equal(false)
    end
  end
end
