require "../minitest_helper"
require "file_utils"

# Issue #2338 (ecgalaxy.oracle_instantclient, ubuntu, round29940352):
# `package: {name: [libaio1*], state: present}` under --check reported
# `changed` where ansible-playbook reported `ok`. Ansible's package
# action plugin delegates to apt.py, whose install() runs every spec
# through expand_pkgspec_from_fnmatches FIRST - `libaio1*` becomes the
# cache's own match (libaio1t64 on that host), which is already
# installed, so install() has an empty apt-get list and exits
# changed=false. The `package:` module's apt backend had no expansion at
# all (only the separate apt.cr plugin did), so it looked the raw
# pattern up as a literal package name, found no dpkg record, and fell
# through to apt-get's simulate run - whose success this backend reports
# as `changed`. Exercised against shimmed apt-cache/dpkg-query/apt-get on
# the `_environment` PATH, like package_apt_present_mixed_test.cr.

GLOB_INSTALLED_NAME = "krikri-glob-installed-2338"
GLOB_MISSING_NAME   = "krikri-glob-missing-2338"

# The cache knows both names (with versions, so real's fnmatch yields
# them); dpkg reports only GLOB_INSTALLED_NAME as installed; apt-get
# records its argv so the spec can assert what actually reached it.
private def with_package_apt_glob_shims(&)
  dir = PluginSpecHelper.tmp_path("package-apt-glob-shims")
  record = File.join(dir, "apt-get-args")
  FileUtils.rm_r(dir) if File.exists?(dir)
  Dir.mkdir_p(dir)
  File.write(File.join(dir, "apt-cache"), <<-SH)
    #!/bin/sh
    if [ "$1" = pkgnames ]; then
      echo "#{GLOB_INSTALLED_NAME}"
      echo "#{GLOB_MISSING_NAME}"
      exit 0
    fi
    if [ "$1" = policy ]; then
      shift
      for name in "$@"; do
        case "$name" in
          #{GLOB_INSTALLED_NAME}|#{GLOB_MISSING_NAME})
            echo "$name:"
            echo "  Installed: (none)"
            echo "  Candidate: 1.0"
            echo "  Version table:"
            echo "     1.0 500"
            ;;
        esac
      done
    fi
    exit 0
    SH
  File.write(File.join(dir, "dpkg-query"), <<-SH)
    #!/bin/sh
    for name in "$@"; do
      if [ "$name" = "#{GLOB_INSTALLED_NAME}" ]; then
        echo "ii 1.0 $name"
      fi
    done
    exit 0
    SH
  File.write(File.join(dir, "apt-get"), <<-SH)
    #!/bin/sh
    echo "$*" >> '#{record}'
    echo 'Reading package lists...'
    echo 'Inst #{GLOB_MISSING_NAME} [1.0]'
    echo '0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.'
    exit 0
    SH
  File.write(File.join(dir, "apt-mark"), "#!/bin/sh\nexit 0\n")
  ["apt-cache", "dpkg-query", "apt-get", "apt-mark"].each do |name|
    File.chmod(File.join(dir, name), 0o755)
  end
  begin
    yield record, {"PATH" => "#{dir}:/usr/bin:/bin"}.to_json
  ensure
    FileUtils.rm_r(dir) if File.exists?(dir)
  end
end

describe "package:/apt wildcard name handling (issue 2338)" do
  it "reports ok in check mode when a wildcard's cache match is already installed" do
    with_package_apt_glob_shims do |record, env|
      result = PluginSpecHelper.run("package", {
        "name"                => "krikri-glob-inst*",
        "state"               => "present",
        "_ansible_check_mode" => "true",
        "use"                 => "apt",
        "_environment"        => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      File.exists?(record).must_equal(false)
    end
  end

  it "installs the cache match a wildcard expands to, not the pattern" do
    with_package_apt_glob_shims do |record, env|
      result = PluginSpecHelper.run("package", {
        "name"         => "krikri-glob-*",
        "state"        => "present",
        "use"          => "apt",
        "_environment" => env,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      calls = File.read(record)
      calls.must_include("install")
      calls.must_include(GLOB_MISSING_NAME)
      calls.includes?(GLOB_INSTALLED_NAME).must_equal(false)
      calls.includes?("krikri-glob-*").must_equal(false)
    end
  end

  it "fails a wildcard the cache cannot resolve with apt.py's plural wording" do
    with_package_apt_glob_shims do |record, env|
      result = PluginSpecHelper.run("package", {
        "name"         => "krikri-nomatch-*",
        "state"        => "present",
        "use"          => "apt",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package(s) matching 'krikri-nomatch-*' available")
      File.exists?(record).must_equal(false)
    end
  end

  # Issue #2979 (opsta.host_preparation): a role that writes
  # `name: "{{ list_a }} + {{ list_b }}"` hands ansible one plain string
  # holding two Python reprs. check_type_list comma-splits it, so the
  # first spec is `['krikri-fake-pkg'` (a glob bracket) and fails with
  # the plural wording. A bracket-shaped string that is not valid JSON
  # must still comma-split, matching apt.cr through the shared parser.
  it "comma-splits a bracket-shaped non-JSON expression into raw package names" do
    with_package_apt_glob_shims do |record, env|
      result = PluginSpecHelper.run("package", {
        "name"         => "['krikri-fake-pkg', 'krikri-fake-pkg2'] + ['krikri-fake-pkg3']",
        "state"        => "present",
        "use"          => "apt",
        "_environment" => env,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("No package(s) matching '['krikri-fake-pkg'' available")
      File.exists?(record).must_equal(false)
    end
  end

  # Real apt.py's main() strips a bare `*` from the name list for every
  # state but latest's upgrade-all path, leaving install()/remove() an
  # empty list - changed=false, never a glob over the whole archive.
  it "treats a bare star name as the no-package no-op real apt.py makes it" do
    with_package_apt_glob_shims do |record, env|
      present = PluginSpecHelper.run("package", {
        "name" => "*", "state" => "present", "use" => "apt", "_environment" => env,
      })
      falsey?(present["failed"]?.try(&.as_bool)).must_equal(true)
      present["changed"].as_bool.must_equal(false)

      absent = PluginSpecHelper.run("package", {
        "name" => "*", "state" => "absent", "use" => "apt", "_environment" => env,
      })
      falsey?(absent["failed"]?.try(&.as_bool)).must_equal(true)
      absent["changed"].as_bool.must_equal(false)

      File.exists?(record).must_equal(false)
    end
  end
end
