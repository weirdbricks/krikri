require "../minitest_helper"
require "file_utils"
require "json"

# The malformed apt.conf.d part the claranet.apt role's own 99ansible template
# renders (its `Unattended-Upgrade::Origins-Pattern` keeps the YAML list's
# double quotes inside the quoted apt value), so apt's configuration parser
# rejects it with "Extra junk after value".
APT_CONF_MALFORMED = %(APT::Periodic::Enable "0";\n) +
                     %(Unattended-Upgrade::Origins-Pattern "[ "origin=Debian, codename=bookworm, label=Debian-Security" ]";\n)

APT_CONF_NO_PYTHON_APT = "no python3-apt for /usr/bin/python3: the import cannot reach apt's configuration parser"

# False when this box has no python3-apt, where the import never reaches apt's
# configuration parser and there is no crash to observe; the cases skip there
# rather than assert anything.
private def python_apt_importable? : Bool
  Process.run("/usr/bin/python3", ["-c", "import apt"],
    output: Process::Redirect::Close,
    error: Process::Redirect::Close).success?
end

# Writes that malformed part under the running test's scratch space and
# returns the path to it. Callers hand it to the module through APT_CONFIG
# rather than writing /etc/apt/apt.conf.d, so the spec never touches the
# machine - python-apt honours APT_CONFIG while importing and so still parses
# the file.
private def apt_conf_syntax_error_path : String
  conf = PluginSpecHelper.tmp_path("apt-conf-syntax-error")
  Dir.mkdir_p(conf)
  path = File.join(conf, "99ansible")
  File.write(path, APT_CONF_MALFORMED)
  path
end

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
describe "apt: a malformed apt configuration kills the module at import (issue #2163)" do
  it "fails with the module's own exception text and none of the command retvals" do
    skip APT_CONF_NO_PYTHON_APT unless python_apt_importable?
    conf = apt_conf_syntax_error_path

    result = PluginSpecHelper.run("apt",
      {"name"             => "unattended-upgrades",
       "state"            => "present",
       "cache_valid_time" => "0"},
      env: {"APT_CONFIG" => conf})

    detail = "E:Syntax error #{conf}:2: Extra junk after value"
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

# Issue #2166 (claranet.apt, round29935706, check phase): the same host with
# the same broken part - the round's cold run left it in
# /etc/apt/apt.conf.d/99ansible and the check run then re-ran the role's
# package task against it. Real's `import apt` dies as above, and that happens
# BEFORE apt.py's `!HAVE_PYTHON_APT` ladder, which is where its check-mode
# refusal ("python3-apt must be installed to use check mode...") lives, so
# check mode reports the import crash too. This engine answered the failed
# probe as "bindings absent" and printed the refusal for every loop item.
describe "apt: a malformed apt configuration in check mode (issue #2166)" do
  it "reports the import crash instead of the python3-apt check-mode refusal" do
    skip APT_CONF_NO_PYTHON_APT unless python_apt_importable?
    conf = apt_conf_syntax_error_path

    result = PluginSpecHelper.run("apt",
      {"name"                => "python3-apt",
       "state"               => "present",
       "cache_valid_time"    => "0",
       "_ansible_check_mode" => "true"},
      env: {"APT_CONFIG" => conf})

    detail = "E:Syntax error #{conf}:2: Extra junk after value"
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Task failed: Module failed: #{detail}")
    # The refusal is the different, wrong answer: it names bindings the host
    # clearly has (the probe reached apt's parser with them) and no config file.
    result["msg"].as_s.wont_include("must be installed to use check mode")
  end
end
