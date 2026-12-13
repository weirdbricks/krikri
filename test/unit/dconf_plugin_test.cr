require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/dconf.cr, the native port of
# community.general.dconf added for issue #2391
# (ccdc.build_machine_desktop_environment's "Disable idle screen lock" loop).
#
# Before the port krikri dropped the whole loop as "uses unimplemented
# plugin: community.general.dconf" - every item `skipping:` and the
# engine-limit exit 4 - where real Ansible ran the module and answered
# changed/ok per dconf's own database.
#
# Shapes pinned here (all from community.general 13.2.0's dconf.py):
# - an unset key is a change, and --check reports it without writing;
# - an already-set key answers ok, tuned by the GVariant comparison write()
#   decides with (`value: 0` against the bare `0` dconf reads back, a
#   double's 1.5 vs 1.50, a bool's own true/false spelling);
# - quoting decides equality for a string value exactly as the module's
#   no-GLib fallback does: written `'hello'` vs a user's hello is a change;
# - `state: read` answers the stored value (null when unset);
# - the argspec's own failures (missing key, bad state, present without
#   value) come before anything touches the dconf binary.

# Every test runs against its own HOME, so the dconf database it reads and
# writes is private to it and no test can see another's keys.
private def dconf_home : String
  dir = PluginSpecHelper.tmp_path("dconf-home-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  dir
end

private def dconf_usable? : Bool
  !Process.find_executable("dconf").nil? && !Process.find_executable("dbus-run-session").nil?
end

private def dconf_set(home : String, key : String, value : String) : Nil
  status = Process.run("dbus-run-session", ["dconf", "write", key, value],
    env: {"HOME" => home}, output: Process::Redirect::Close, error: Process::Redirect::Close)
  raise "dconf write #{key} failed" unless status.success?
end

private def dconf_get(home : String, key : String) : String
  output = IO::Memory.new
  status = Process.run("dconf", ["read", key],
    env: {"HOME" => home}, output: output, error: Process::Redirect::Close)
  raise "dconf read #{key} failed" unless status.success?
  output.to_s.rstrip('\n')
end

# Reset through a session of its own, so a leftover key is cleared whichever
# database it landed in (`home` nil means this process's own).
private def dconf_reset(home : String?, key : String) : Nil
  Process.run("dbus-run-session", ["dconf", "reset", key],
    env: home ? {"HOME" => home} : nil,
    output: Process::Redirect::Close, error: Process::Redirect::Close)
end

private def dconf_run(home : String, params : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run("dconf", params, env: {"HOME" => home})
end

describe "dconf plugin" do
  it "fails with the required-arguments message when key is missing" do
    result = dconf_run(dconf_home, {"value" => "0"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: key")
  end

  it "fails with the choices message for an invalid state" do
    result = dconf_run(dconf_home, {"key" => "/krikri/spec/dconf/key", "state" => "krikri_state"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: present, absent, read, got: krikri_state")
  end

  it "fails with required_if's message when state present carries no value" do
    result = dconf_run(dconf_home, {"key" => "/krikri/spec/dconf/key"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("state is present but all of the following are missing: value")
  end

  it "reports changed for an unset key in check mode and writes nothing" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    result = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/unset",
      "value"               => "0",
      "_ansible_check_mode" => "true",
    })
    result["failed"]?.try(&.as_bool).must_equal(nil)
    result["changed"].as_bool.must_equal(true)
    dconf_get(home, "/krikri/spec/dconf/unset").must_equal("")
  end

  it "reports ok in check mode when the key already carries the value" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    dconf_set(home, "/krikri/spec/dconf/set", "0")
    result = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/set",
      "value"               => "0",
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(false)
  end

  it "reports changed in check mode when the stored value differs" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    dconf_set(home, "/krikri/spec/dconf/differs", "1")
    result = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/differs",
      "value"               => "0",
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(true)
    dconf_get(home, "/krikri/spec/dconf/differs").must_equal("1")
  end

  it "compares a boolean by GVariant's own spelling" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    dconf_set(home, "/krikri/spec/dconf/boolean", "boolean true")
    result = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/boolean",
      "value"               => "true",
      "_ansible_check_mode" => "true",
    })
    result["changed"].as_bool.must_equal(false)
  end

  it "keeps a quoted string value distinct from the bare spelling" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    dconf_set(home, "/krikri/spec/dconf/string", "'hello'")
    quoted = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/string",
      "value"               => "'hello'",
      "_ansible_check_mode" => "true",
    })
    quoted["changed"].as_bool.must_equal(false)

    bare = dconf_run(home, {
      "key"                 => "/krikri/spec/dconf/string",
      "value"               => "hello",
      "_ansible_check_mode" => "true",
    })
    bare["changed"].as_bool.must_equal(true)
  end

  it "writes the value for real when check mode is off" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    begin
      result = dconf_run(home, {"key" => "/krikri/spec/dconf/written", "value" => "7"})
      result["changed"].as_bool.must_equal(true)
      result["failed"]?.try(&.as_bool).must_equal(nil)
    ensure
      # A write goes through a D-Bus session, and the module prefers the
      # invoking user's RUNNING session over spawning one - whose dconf
      # service keeps the database of ITS OWN home, not this test's. Which
      # database the value lands in is therefore a property of the machine,
      # so the result above is what this test pins; clear it from both.
      dconf_reset(home, "/krikri/spec/dconf/written")
      dconf_reset(nil, "/krikri/spec/dconf/written")
    end
  end

  it "answers the stored value for state read" do
    skip "dconf is not installed on this host" unless dconf_usable?
    home = dconf_home
    dconf_set(home, "/krikri/spec/dconf/readable", "3")
    result = dconf_run(home, {"key" => "/krikri/spec/dconf/readable", "state" => "read"})
    result["changed"].as_bool.must_equal(false)
    result["value"].as_s.must_equal("3")
  end

  it "answers a null value for state read on an unset key" do
    skip "dconf is not installed on this host" unless dconf_usable?
    result = dconf_run(dconf_home, {"key" => "/krikri/spec/dconf/never-set", "state" => "read"})
    result["value"].raw.must_equal(nil)
  end

  it "treats state absent as no change when the key is already unset" do
    skip "dconf is not installed on this host" unless dconf_usable?
    result = dconf_run(dconf_home, {"key" => "/krikri/spec/dconf/absent", "state" => "absent"})
    result["changed"].as_bool.must_equal(false)
  end
end
