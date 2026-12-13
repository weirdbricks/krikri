require "../minitest_helper"

# Pins plugins/mysql_query.cr's argument-validation and check-mode
# surface against real community.mysql.mysql_query (live-diffed vs
# ansible-playbook via the podman-diff mysql_query_edge_cases harness):
# query required, positional_args|named_args mutually exclusive,
# single_transaction a bool, unsupported params rejected with the full
# spec tail, and no supports_check_mode (task skips with the "remote
# module (...) does not support check mode" shape).
#
# Issue #2573 added the argument-spec conversions mysql_query.py gets from
# AnsibleModule (check_type_list for positional_args, check_type_dict for
# named_args/session_vars), Python truthiness for empty containers, and
# pymysql's post-connect placeholder binding (so a mismatch is no longer a
# pre-connection failure). Functional DDL/DML/SELECT behavior needs a live
# server - covered by test/integration/mysql_query_live_test.cr and the
# divergence corpus entry 2573-mysql-query-preflight.
describe "mysql_query plugin argument validation" do
  it "fails without query" do
    result = PluginSpecHelper.run("mysql_query", {
      "login_user"        => "root",
      "login_unix_socket" => "/run/mysqld/mysqld.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("missing required arguments: query")
  end

  it "fails positional_args and named_args together" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"           => "SELECT 1",
      "positional_args" => "[1]",
      "named_args"      => "{\"krikri\": 1}",
      "login_user"      => "root",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("parameters are mutually exclusive: positional_args|named_args")
  end

  it "reaches the connection with too few args, like real's post-connect interpolation" do
    # mysql_query.py interpolates inside cursor.execute, i.e. AFTER
    # mysql_connect; a placeholder/argument mismatch on an unreachable
    # server is therefore a connection failure on both engines.
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "DELETE FROM mysql.user WHERE User=%s AND Host=%s",
      "positional_args"   => "[\"\"]",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database, check login_user and login_password")
  end

  it "converts a scalar positional_args like check_type_list" do
    # check_type_list turns an int/float into its one-element str list, so
    # real connects where krikri used to invent "positional_args must be a
    # list" (issue #2573).
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT %s",
      "positional_args"   => Krikri::NON_STRING_PARAM_PREFIX + "5",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database")
  end

  it "comma-splits a string positional_args like check_type_list" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT %s, %s",
      "positional_args"   => "1,2",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database")
  end

  it "rejects a dict positional_args with check_type_list's wording" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT 1",
      "positional_args"   => "{\"a\": 1}",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'positional_args' is of type dict and we were unable to convert to list: " \
      "<class 'dict'> cannot be converted to a list")
  end

  it "converts a key=value named_args like check_type_dict" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT %(a)s",
      "named_args"        => "a=1",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database")
  end

  it "rejects an unparseable named_args with check_type_dict's wording" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT %(a)s",
      "named_args"        => "notadict",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'named_args' is of type str and we were unable to convert to dict: " \
      "dictionary requested, could not parse JSON or key=value")
  end

  it "accepts a session_vars dict, which real's spec declares as type dict" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT 1",
      "session_vars"      => "{\"sql_mode\": \"ANSI\"}",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("unable to connect to database")
  end

  it "rejects a bare-string session_vars with check_type_dict's wording" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT 1",
      "session_vars"      => "notadict",
      "login_user"        => "root",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "argument 'session_vars' is of type str and we were unable to convert to dict: " \
      "dictionary requested, could not parse JSON or key=value")
  end

  it "accepts empty positional_args/named_args as unbound arguments" do
    # Python truthiness: mysql_query.py's `if module.params.get(...)` skips
    # an empty list/dict entirely, so the placeholders go to the server
    # untouched and the failure is the connection's.
    {"positional_args" => "[]", "named_args" => "{}"}.each do |param, value|
      result = PluginSpecHelper.run("mysql_query", {
        "query"             => "SELECT %s",
        param               => value,
        "login_user"        => "root",
        "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("unable to connect to database")
    end
  end

  it "fails a non-boolean single_transaction" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"              => "SELECT 1",
      "single_transaction" => "notabool",
      "login_user"         => "root",
      "login_unix_socket"  => "/run/mysqld/mysqld.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include(
      "argument 'single_transaction' is of type str and we were unable to convert to bool: " \
      "The value 'notabool' is not a valid boolean. Valid booleans include: ")
  end

  it "rejects an unknown parameter with the full spec tail" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT 1",
      "krikri_bogus"      => "x",
      "login_user"        => "root",
      "login_unix_socket" => "/run/mysqld/mysqld.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Unsupported parameters for (community.mysql.mysql_query) module: krikri_bogus. " \
      "Supported parameters include: ca_cert, check_hostname, client_cert, client_key, config_file, " \
      "connect_timeout, login_db, login_host, login_password, login_port, login_unix_socket, " \
      "login_user, named_args, positional_args, query, session_vars, single_transaction " \
      "(ssl_ca, ssl_cert, ssl_key).")
  end

  it "fails a query that resolved to a non-string instead of sending it as SQL" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => Krikri::NON_STRING_PARAM_PREFIX + "4",
      "login_user"        => "root",
      "login_unix_socket" => "/run/mysqld/mysqld.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("the query option value must be a string or list, passed <class 'int'>")
  end

  it "fails a non-string member of a query list before running any statement" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => [Krikri::NON_STRING_MEMBER_PREFIX + "4"].to_json,
      "login_user"        => "root",
      "login_unix_socket" => "/run/mysqld/mysqld.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("the elements in query list must be strings, passed '4' <class 'int'>")
  end

  it "checks the query type ahead of the driver gate" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => Krikri::NON_STRING_PARAM_PREFIX + "true",
      "login_user"        => "root",
      "login_unix_socket" => "/run/mysqld/mysqld.sock",
    }, vars: {"ansible_python_interpreter" => "/bin/false"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("the query option value must be a string or list, passed <class 'bool'>")
  end

  it "skips in check mode like a module without supports_check_mode" do
    result = PluginSpecHelper.run("mysql_query", {
      "query"               => "SELECT 1",
      "login_user"          => "root",
      "login_unix_socket"   => "/run/mysqld/mysqld.sock",
      "_ansible_check_mode" => "true",
    })

    result["failed"]?.must_be_nil
    result["changed"].as_bool.must_equal(false)
    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("remote module (community.mysql.mysql_query) does not support check mode")
  end

  it "wraps a connection refusal in the shared mysql_* credentials message" do
    # mysql_query.py has no os.path.exists(config_file) branch (unlike
    # mysql_db/mysql_variables) and does not name the connector (unlike
    # mysql_info); it used to print "or login_unix_socket password is empty"
    # with an empty exception tail (issue #1962).
    result = PluginSpecHelper.run("mysql_query", {
      "query"             => "SELECT 1",
      "login_unix_socket" => "/run/krikri-no-such-mysql.sock",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_match(
      /\Aunable to connect to database, check login_user and login_password are correct or #{Regex.escape(File.join(ENV["HOME"]? || "", ".my.cnf"))} has the credentials\. Exception message: \(\d{4}, "Can't connect to (local )?MySQL server/)
  end
end
