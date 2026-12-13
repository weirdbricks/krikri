require "../minitest_helper"
require "socket"

# Live-server specs for the mysql_query behaviors issue #2573 fixed and
# live-verified against ansible.mysql 5.2.0 + ansible-core 2.21.6 (MySQL 8.4
# and MariaDB 11):
#
#   * pymysql's client-side interpolation: int/float/NULL/bool literals,
#     backslash+quote escaping, %% and the argument-count/KeyError texts;
#   * the per-statement failure wrapper ("Cannot execute SQL ... args [...]:
#     (errno, "message")") and the errnos the wrapper reconstructs;
#   * session_vars running SET SESSION on the task's connection, and the
#     "Failed to execute ..." message a rejected SET produces;
#   * single_transaction's commit/rollback;
#   * query_result value typing (Decimal scale, DATE/DATETIME/TIME,
#     binary-charset bytes, unsigned TINYINT/SMALLINT, FLOAT);
#   * the read/write split (a leading SQL comment, USE).
#
# Servers follow scripts/db_tests.sh's conventions (33306 mysql:8.4, 33307
# mariadb:11); each spec skips a server that is not listening.
private SERVERS = [
  {host: "127.0.0.1", port: 33306, password: ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"},
  {host: "127.0.0.1", port: 33307, password: ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"},
]

private def query_login(server : NamedTuple(host: String, port: Int32, password: String)) : Hash(String, String)
  {
    "login_host"     => server[:host],
    "login_port"     => server[:port].to_s,
    "login_user"     => "root",
    "login_password" => server[:password],
  }
end

private def live_servers : Array(NamedTuple(host: String, port: Int32, password: String))
  SERVERS.select { |server| PluginSpecHelper.mysql_server_at?(server[:host], server[:port]) }
end

private def run_query(server : NamedTuple(host: String, port: Int32, password: String),
                      params : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run("mysql_query", params.merge(query_login(server)))
end

private def setup_database(server : NamedTuple(host: String, port: Int32, password: String), name : String)
  params = {"query" => "CREATE DATABASE IF NOT EXISTS `#{name}`"}
  run_query(server, params)
  {"login_db" => name}
end

describe "mysql_query live shapes" do
  # Every example shares throwaway database/table names on the live server.
  serial!

  it "interpolates bound arguments like pymysql" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      result = run_query(server, {
        "query"           => "SELECT %s AS a, %s AS b, %s AS c, %s AS d, '100%%' AS pct",
        "positional_args" => %q([1, "o'ne", 1.5, null]),
      })
      result["failed"].as_bool.must_equal(false)
      result["executed_queries"][0].as_s.must_equal(
        %(SELECT 1 AS a, 'o\\'ne' AS b, 1.5e0 AS c, NULL AS d, '100%' AS pct))
      row = result["query_result"][0][0]
      row["a"].as_i.must_equal(1)
      row["b"].as_s.must_equal("o'ne")
      row["c"].as_f.must_equal(1.5)
      row["d"].raw.must_be_nil
    end
  end

  it "fails a placeholder mismatch with real's wrapper" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      too_few = run_query(server, {
        "query"           => "SELECT %s, %s",
        "positional_args" => "[1]",
      })
      too_few["failed"].as_bool.must_equal(true)
      too_few["msg"].as_s.must_equal(
        %(Cannot execute SQL 'SELECT %s, %s' args [[1]]: not enough arguments for format string))

      missing = run_query(server, {
        "query"      => "SELECT %(a)s",
        "named_args" => "{\"b\": 1}",
      })
      missing["failed"].as_bool.must_equal(true)
      missing["msg"].as_s.must_equal(
        %(Cannot execute SQL 'SELECT %(a)s' args [{'b': 1}]: 'a'))
    end
  end

  it "wraps a server error with the statement, the arguments and pymysql's tuple" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      no_db = run_query(server, {"query" => "SELECT * FROM mq2573_no_such_table"})
      no_db["failed"].as_bool.must_equal(true)
      no_db["msg"].as_s.must_equal(
        %(Cannot execute SQL 'SELECT * FROM mq2573_no_such_table' args [None]: ) +
        %((1046, 'No database selected')))

      db = setup_database(server, "mq2573_err")
      result = run_query(server, db.merge({"query" => "SELECT * FROM mq2573_no_such_table"}))
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        %(Cannot execute SQL 'SELECT * FROM mq2573_no_such_table' args [None]: ) +
        %((1146, "Table 'mq2573_err.mq2573_no_such_table' doesn't exist")))
      run_query(server, {"query" => "DROP DATABASE IF EXISTS mq2573_err"})
    end
  end

  it "sets session_vars on the task's own connection" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      ok = run_query(server, {
        "query"        => "SELECT @@session.sql_mode AS m",
        "session_vars" => "{\"sql_mode\": \"ANSI\"}",
      })
      ok["failed"].as_bool.must_equal(false)
      ok["query_result"][0][0]["m"].as_s.must_match(/ANSI/)

      bad = run_query(server, {
        "query"        => "SELECT 1",
        "session_vars" => "{\"no_such_mq2573_var\": 1}",
      })
      bad["failed"].as_bool.must_equal(true)
      bad["msg"].as_s.must_equal(
        "Failed to execute SET SESSION `no_such_mq2573_var` = 1: " +
        %((1193, "Unknown system variable 'no_such_mq2573_var'")))
    end
  end

  it "commits or rolls the whole task back with single_transaction" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      db = setup_database(server, "mq2573_tx")
      base = db.merge({"query" => "CREATE TABLE IF NOT EXISTS tx (id INT PRIMARY KEY)"})
      run_query(server, base)
      run_query(server, db.merge({"query" => "DELETE FROM tx"}))

      failed = run_query(server, db.merge({
        "single_transaction" => "true",
        "query"              => %q(["INSERT INTO tx VALUES (1)", "INSERT INTO tx VALUES (1)"]),
      }))
      failed["failed"].as_bool.must_equal(true)
      count = run_query(server, db.merge({"query" => "SELECT COUNT(*) AS n FROM tx"}))
      count["query_result"][0][0]["n"].as_i.must_equal(0)

      committed = run_query(server, db.merge({
        "single_transaction" => "true",
        "query"              => "INSERT INTO tx VALUES (2)",
      }))
      committed["failed"].as_bool.must_equal(false)
      count = run_query(server, db.merge({"query" => "SELECT COUNT(*) AS n FROM tx"}))
      count["query_result"][0][0]["n"].as_i.must_equal(1)
      run_query(server, {"query" => "DROP DATABASE IF EXISTS mq2573_tx"})
    end
  end

  it "types query_result values like json.dumps(default=str)" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      db = setup_database(server, "mq2573_types")
      run_query(server, db.merge({"query" => "DROP TABLE IF EXISTS t"}))
      run_query(server, db.merge({
        "query" => "CREATE TABLE t (ti TINYINT, uti TINYINT UNSIGNED, si SMALLINT, " \
                   "f FLOAT, dec2 DECIMAL(6,2), d DATE, dt DATETIME(6), tm TIME, " \
                   "vb VARBINARY(8), bl BLOB, tx TEXT)",
      }))
      run_query(server, db.merge({
        "query" => "INSERT INTO t VALUES (-5, 200, -300, 0.1, 1.50, '2020-01-02', " \
                   "'2020-01-02 03:04:05.123456', '03:04:05', X'00FF41', X'6869', 'txt')",
      }))
      row = run_query(server, db.merge({"query" => "SELECT * FROM t"}))["query_result"][0][0]
      row["ti"].as_i.must_equal(-5)
      row["uti"].as_i.must_equal(200)
      row["si"].as_i.must_equal(-300)
      row["f"].as_f.must_equal(0.1)
      row["dec2"].as_s.must_equal("1.50")
      row["d"].as_s.must_equal("2020-01-02")
      row["dt"].as_s.must_equal("2020-01-02 03:04:05.123456")
      row["tm"].as_s.must_equal("3:04:05")
      row["vb"].as_s.must_equal(%(b'\\x00\\xffA'))
      row["bl"].as_s.must_equal(%(b'hi'))
      row["tx"].as_s.must_equal("txt")
      run_query(server, {"query" => "DROP DATABASE IF EXISTS mq2573_types"})
    end
  end

  it "reads a commented or USE statement like real's text protocol" do
    live = live_servers
    skip "no MySQL/MariaDB server on 33306/33307" if live.empty?

    live.each do |server|
      commented = run_query(server, {"query" => "/* pick one */ SELECT 1 AS one"})
      commented["failed"].as_bool.must_equal(false)
      commented["query_result"][0][0]["one"].as_i.must_equal(1)

      db = setup_database(server, "mq2573_use")
      used = run_query(server, db.merge({"query" => "USE mq2573_use"}))
      used["failed"].as_bool.must_equal(false)
      used["executed_queries"][0].as_s.must_equal("USE mq2573_use")
      run_query(server, {"query" => "DROP DATABASE IF EXISTS mq2573_use"})
    end
  end
end
