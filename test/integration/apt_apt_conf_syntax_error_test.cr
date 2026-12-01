require "../minitest_helper"
require "file_utils"
require "json"

# Issue #2163 (claranet.apt, round29935706): the role's own 99ansible
# template renders `Unattended-Upgrade::Origins-Pattern` with the YAML list's
# double quotes still inside the quoted apt value, so apt's configuration
# parser rejects the part ("Extra junk after value"). python-apt parses
# apt.conf.d while IMPORTING, and apt_pkg.Error is a SystemError subclass, so
# real's module-level `import apt` dies before AnsibleModule exists: the task
# reports that exception's text and nothing else - no cmd/rc/stdout/stderr
# keys, no warnings. This engine used to read the same failed import as
# "python3-apt is missing", take its auto-install path and report apt-get
# update's CLI failure plus the auto-install warning instead.
#
# The malformed file is handed to the module through the environment rather
# than written into /etc/apt/apt.conf.d: python-apt honours APT_CONFIG, so
# the import still parses it, and the spec never touches the machine.
describe "apt: a malformed apt configuration kills the module at import (issue #2163)" do
  it "fails with the module's own exception text and none of the command retvals" do
    unless Process.run("/usr/bin/python3", ["-c", "import apt"],
             output: Process::Redirect::Close,
             error: Process::Redirect::Close).success?
      skip "no python3-apt for /usr/bin/python3: the import cannot reach apt's configuration parser"
    end

    conf = PluginSpecHelper.tmp_path("apt-conf-syntax-error")
    Dir.mkdir_p(conf)
    malformed = %(APT::Periodic::Enable "0";\n) +
                %(Unattended-Upgrade::Origins-Pattern "[ "origin=Debian, codename=bookworm, label=Debian-Security" ]";\n)
    File.write(File.join(conf, "99ansible"), malformed)

    result = PluginSpecHelper.run("apt",
      {"name"             => "unattended-upgrades",
       "state"            => "present",
       "cache_valid_time" => "0"},
      env: {"APT_CONFIG" => File.join(conf, "99ansible")})

    detail = "E:Syntax error #{File.join(conf, "99ansible")}:2: Extra junk after value"
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: #{detail}")
    # Real's module never got as far as building its own retvals: no command
    # shape, and no warning about bindings it never missed.
    result["cmd"]?.must_be_nil
    result["rc"]?.must_be_nil
    result["stdout"]?.must_be_nil
    result["stderr"]?.must_be_nil
    result["stdout_lines"]?.must_be_nil
    result["stderr_lines"]?.must_be_nil
    result["warnings"]?.must_be_nil
    result["cache_updated"]?.must_be_nil
  end
end
