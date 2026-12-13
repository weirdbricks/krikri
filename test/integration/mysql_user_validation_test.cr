require "../minitest_helper"
require "../../src/krikri/param_sentinels"
require "../../src/krikri/plugin_helpers/mysql_connection"

# mysql_user validation specs - these exercise the parameter-validation
# paths that fail BEFORE any DB connection is attempted (so they need no
# live MySQL server, unlike the accounts-management paths themselves,
# which are covered live via the compat playbooks/containers).
#
# The pre-connection checks mirror ansible.mysql 5.2.0's mysql_user.py
# main() in its own order (issue #2575): priv type, driver gate,
# password_expire_interval bound, salt checks - and nothing else. The
# "mutually exclusive"/"plugin is required" validations this engine used
# to run exist in no version of the collection, so a task combining them
# must reach the connection attempt exactly as real does.
describe "mysql_user plugin parameter validation" do
  NO_DRIVER = {"ansible_python_interpreter" => "/bin/false"}
  # A refused unix socket: every "validation passed" assertion lands on the
  # deterministic connection-failure wrapper without needing a server.
  NO_SERVER = {"login_unix_socket" => "/run/krikri-no-such-mysql.sock"}

  it "fails with a clear message when name is missing" do
    result = PluginSpecHelper.run("mysql_user", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("name")
  end

  it "fails with AnsibleModule's plural 'missing required arguments' when name is missing" do
    # podman-diff mysql_user_edge_cases W8: real community.mysql says
    # "missing required arguments: name" (plural even for one param);
    # this engine had the singular form.
    result = PluginSpecHelper.run("mysql_user", {} of String => String)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: name")
  end

  it "rejects an invalid state with Ansible's choices message before any connection" do
    # podman-diff mysql_user_edge_cases W7: state: present-nowhere
    # previously fell through as if it were present and CREATED the
    # account (changed=true) where Ansible fails the argument-spec
    # choices check before connecting (live-verified message).
    result = PluginSpecHelper.run("mysql_user", {
      "name"  => "alice",
      "state" => "present-nowhere",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("value of state must be one of: absent, present, got: present-nowhere")
  end

  it "wraps a connection refusal in community.mysql's own message shape" do
    # podman-diff mysql_user_edge_cases W9: real community.mysql wraps
    # connect failures in its own "unable to connect to database, ..."
    # wording, not the generic "Could not connect to the MySQL server:"
    # shape. The "(errno, "...")" tail is the driver's own exception repr
    # (see MysqlConnection.connect_error_detail): which driver resolved on
    # the target decides its wording, so only the shape is asserted here.
    result = PluginSpecHelper.run("mysql_user", {
      "name"              => "alice",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    # Real expands the config_file default with os.path.expanduser before
    # building the msg, so ~ renders as the connecting user's home, not a
    # literal /root/.my.cnf.
    result["msg"].as_s.must_match(/unable to connect to database, check login_user and login_password are correct or #{Regex.escape(ENV["HOME"])}\/.my\.cnf has the credentials\. Exception message: \(\d{4}, "Can't connect to (local )?MySQL server/)
  end

  # mysql_user.py's own pre-connection type check: `if priv and not
  # isinstance(priv, (str, dict))`. Live-verified messages (MySQL 8.4 +
  # MariaDB 11): Python's type repr, before the driver gate.
  it "rejects a non-string, non-dict priv with Python's type repr" do
    result = PluginSpecHelper.run("mysql_user", {
      "name" => "alice",
      "priv" => Krikri::NON_STRING_PARAM_PREFIX + "123",
    }.merge(NO_SERVER))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("priv parameter must be str or dict but <class 'int'> was passed")

    list = PluginSpecHelper.run("mysql_user", {
      "name" => "alice",
      "priv" => Krikri::NON_STRING_PARAM_PREFIX + %q(["a", "b"]),
    }.merge(NO_SERVER))
    list["msg"].as_s.must_equal("priv parameter must be str or dict but <class 'list'> was passed")

    bool = PluginSpecHelper.run("mysql_user", {
      "name" => "alice",
      "priv" => Krikri::NON_STRING_PARAM_PREFIX + "true",
    }.merge(NO_SERVER))
    bool["msg"].as_s.must_equal("priv parameter must be str or dict but <class 'bool'> was passed")
  end

  it "fails the priv type check before the driver gate" do
    result = PluginSpecHelper.run("mysql_user", {
      "name" => "alice",
      "priv" => Krikri::NON_STRING_PARAM_PREFIX + "123",
    }, vars: NO_DRIVER)
    result["msg"].as_s.must_equal("priv parameter must be str or dict but <class 'int'> was passed")
  end

  it "accepts every auth combination real accepts and tries to connect" do
    # No version of ansible.mysql/community.mysql 5.2.0 has a
    # password-vs-plugin, hash-vs-auth-string or plugin-required rule:
    # user_add/user_mod's own precedence decides, so each shape reaches
    # the connection attempt.
    {
      "password + plugin"                 => {"password" => "pw", "plugin" => "unix_socket"},
      "plugin_hash_string + auth string"  => {"plugin" => "p", "plugin_hash_string" => "h", "plugin_auth_string" => "a"},
      "plugin_hash_string without plugin" => {"plugin_hash_string" => "h"},
      "update_password on_new_username"   => {"password" => "pw", "update_password" => "on_new_username"},
    }.each do |_label, params|
      result = PluginSpecHelper.run("mysql_user", {"name" => "alice"}.merge(params).merge(NO_SERVER))
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("unable to connect to database")
    end
  end

  it "lets the plugin itself pass an invalid update_password through to the connection" do
    # Real's argument-spec choices (always/on_create/on_new_username) are
    # enforced controller-side before the module runs; the plugin no longer
    # invents its own on_create-only wording.
    result = PluginSpecHelper.run("mysql_user", {
      "name"            => "alice",
      "update_password" => "sometimes",
    }.merge(NO_SERVER))
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database")
  end

  it "validates salt after the driver gate, before connecting" do
    base = {"name" => "alice", "plugin" => "caching_sha2_password", "plugin_auth_string" => "pw"}
    result = PluginSpecHelper.run("mysql_user", base.merge({"salt" => "short"}).merge(NO_SERVER))
    result["msg"].as_s.must_equal("salt must be 20 characters long")

    no_auth = PluginSpecHelper.run("mysql_user", {
      "name" => "alice", "plugin" => "caching_sha2_password", "salt" => "1234567890abcdefghij",
    }.merge(NO_SERVER))
    no_auth["msg"].as_s.must_equal("salt requires plugin_auth_string")

    wrong_plugin = PluginSpecHelper.run("mysql_user", {
      "name" => "alice", "plugin" => "auth_socket", "plugin_auth_string" => "pw", "salt" => "1234567890abcdefghij",
    }.merge(NO_SERVER))
    wrong_plugin["msg"].as_s.must_equal("salt requires caching_sha2_password or sha256_password plugin")

    # An empty salt is falsy to Python and skips all three checks.
    empty = PluginSpecHelper.run("mysql_user", {"name" => "alice", "salt" => ""}.merge(NO_SERVER))
    empty["msg"].as_s.must_include("unable to connect to database")

    # The driver gate runs first in real, so a missing driver wins.
    no_driver = PluginSpecHelper.run("mysql_user", base.merge({"salt" => "short"}), vars: NO_DRIVER)
    no_driver["msg"].as_s.must_equal(Krikri::PluginHelpers::MysqlConnection::MYSQL_DRIVER_FAIL_MSG)
  end

  it "rejects a negative password_expire_interval with real's censored message" do
    # AnsibleModule.fail_json's remove_values strips every provided no_log
    # value from the message, so password_expire: interval masks its own
    # value inside the option name. The continuation-line indentation is
    # part of real's string.
    censored = PluginSpecHelper.run("mysql_user", {
      "name"                     => "alice",
      "password_expire"          => "interval",
      "password_expire_interval" => "-5",
    }.merge(NO_SERVER))
    censored["msg"].as_s.must_equal("password_expire_******** value                              should be positive number")

    plain = PluginSpecHelper.run("mysql_user", {
      "name"                     => "alice",
      "password_expire"          => "never",
      "password_expire_interval" => "-5",
    }.merge(NO_SERVER))
    plain["msg"].as_s.must_equal("password_expire_interval value                              should be positive number")

    # Python's `if password_expire_interval and ...`: a parsed 0 is falsy.
    zero = PluginSpecHelper.run("mysql_user", {
      "name"                     => "alice",
      "password_expire"          => "interval",
      "password_expire_interval" => "0",
    }.merge(NO_SERVER))
    zero["msg"].as_s.must_include("unable to connect to database")

    # Driver gate first, like real.
    no_driver = PluginSpecHelper.run("mysql_user", {
      "name"                     => "alice",
      "password_expire_interval" => "-5",
    }, vars: NO_DRIVER)
    no_driver["msg"].as_s.must_equal(Krikri::PluginHelpers::MysqlConnection::MYSQL_DRIVER_FAIL_MSG)
  end
end
