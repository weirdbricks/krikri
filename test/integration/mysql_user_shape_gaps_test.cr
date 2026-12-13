require "../minitest_helper"
require "socket"
require "../../src/krikri/param_sentinels"

# Live-server specs for the mysql_user behaviors issue #2575 fixed and
# live-verified against ansible.mysql 5.2.0 (MySQL 8.4 with
# mysql_native_password loaded, and MariaDB 11):
#
#   * `encrypted: true` stores the given hash verbatim (and stays
#     idempotent) instead of hashing the hash;
#   * an invalid `encrypted` hash fails with real's own message on the
#     update path (the create path lets the server reject it: 1827 on MySQL,
#     1372 on MariaDB);
#   * a check-mode password change reports password_changed=true (real sets
#     it before its check-mode gate);
#   * a dict `priv:` is converted to "db.table:PRIV" before connecting;
#   * `host_all: true` on a missing account fails with real's message
#     instead of creating one row.
#
# Servers follow scripts/db_tests.sh's conventions (33306 plain mysql:8.4,
# 33307 mariadb:11, 33308 mysql:8.4 with mysql_native_password enabled);
# each spec skips a server that is not listening or whose native plugin is
# not loaded, and cleans up its account.
private SERVERS = [
  {host: "127.0.0.1", port: 33306, password: ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"},
  {host: "127.0.0.1", port: 33307, password: ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"},
  {host: "127.0.0.1", port: 33308, password: ENV["KRIKRI_MYSQL_ROOT_PASS"]? || "krikri"},
]

private ENCRYPTED_HASH = "*94BDCEBE19083CE2A1F959FD02F964C7AF4CFC29"
private PROBE_USER     = "krikri_2575_probe"

private def daemon_reachable?(host : String, port : Int32) : Bool
  PluginSpecHelper.mysql_server_at?(host, port)
end

private def login_args(server : NamedTuple(host: String, port: Int32, password: String)) : Hash(String, String)
  {
    "login_host"     => server[:host],
    "login_port"     => server[:port].to_s,
    "login_user"     => "root",
    "login_password" => server[:password],
  }
end

private def failed?(result : JSON::Any) : Bool
  result["failed"]?.try(&.as_bool?) || false
end

private def mysql_query(server : NamedTuple(host: String, port: Int32, password: String), sql : String) : JSON::Any
  PluginSpecHelper.run("mysql_query", {"query" => sql}.merge(login_args(server)))
end

# Let the server judge a throwaway CREATE USER, the same attempt-and-reject
# way the plugin itself meets the plugin - never version sniffing.
private def native_plugin_available?(server : NamedTuple(host: String, port: Int32, password: String)) : Bool
  probe = mysql_query(server, "CREATE USER `#{PROBE_USER}`@`%` IDENTIFIED WITH mysql_native_password AS '#{ENCRYPTED_HASH}'")
  available = !failed?(probe)
  mysql_query(server, "DROP USER IF EXISTS `#{PROBE_USER}`@`%`")
  available
end

private def drop_user(server : NamedTuple(host: String, port: Int32, password: String), name : String) : Nil
  mysql_query(server, "DROP USER IF EXISTS `#{name}`@`%`")
end

describe "mysql_user encrypted and precedence shapes" do
  # Every example shares the same throwaway account names on a live server,
  # so run them one at a time under -p N.
  serial!

  it "stores an encrypted password hash verbatim and stays idempotent" do
    live = SERVERS.select { |server| daemon_reachable?(server[:host], server[:port]) }
    skip "no MySQL/MariaDB server on 33306/33307/33308" if live.empty?

    live.each do |server|
      next unless native_plugin_available?(server)
      user = "krikri_2575_enc"
      drop_user(server, user)

      created = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => ENCRYPTED_HASH, "encrypted" => "true",
      }.merge(login_args(server)))
      failed?(created).must_equal(false)
      created["msg"].as_s.must_equal("User added")
      created["password_changed"].as_bool.must_equal(true)

      # Real hands the hash to IDENTIFIED ... AS unchanged: the account's
      # authentication_string IS the given hash (not SHA1(SHA1(hash))).
      row = mysql_query(server, "SELECT authentication_string = '#{ENCRYPTED_HASH}' AS ok FROM mysql.user WHERE User = '#{user}' AND Host = '%'")
      row["query_result"][0][0]["ok"].as_i64.must_equal(1)

      again = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => ENCRYPTED_HASH, "encrypted" => "true",
      }.merge(login_args(server)))
      again["changed"].as_bool.must_equal(false)
      again["password_changed"].as_bool.must_equal(false)

      drop_user(server, user)
    end
  end

  it "fails an invalid encrypted hash with real's update-path wording" do
    live = SERVERS.select { |server| daemon_reachable?(server[:host], server[:port]) }
    skip "no MySQL/MariaDB server on 33306/33307/33308" if live.empty?

    live.each do |server|
      next unless native_plugin_available?(server)
      user = "krikri_2575_encbad"
      drop_user(server, user)

      seeded = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => "krikri-2575-seed",
      }.merge(login_args(server)))
      next if failed?(seeded)

      bad = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => "notahash", "encrypted" => "true",
      }.merge(login_args(server)))
      failed?(bad).must_equal(true)
      bad["msg"].as_s.must_equal("encrypted was specified however it does not appear to be a valid hash expecting: *SHA1(SHA1(your_password))")

      drop_user(server, user)
    end
  end

  it "reports password_changed in check mode, like real's pre-gate assignment" do
    live = SERVERS.select { |server| daemon_reachable?(server[:host], server[:port]) }
    skip "no MySQL/MariaDB server on 33306/33307/33308" if live.empty?

    live.each do |server|
      next unless native_plugin_available?(server)
      user = "krikri_2575_check"
      drop_user(server, user)

      seeded = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => "krikri-2575-one",
      }.merge(login_args(server)))
      next if failed?(seeded)

      check = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%", "password" => "krikri-2575-two", "_ansible_check_mode" => "true",
      }.merge(login_args(server)))
      failed?(check).must_equal(false)
      check["changed"].as_bool.must_equal(true)
      check["msg"].as_s.must_equal("Password updated")
      check["password_changed"].as_bool.must_equal(true)

      # Check mode must not have touched the account.
      row = mysql_query(server, "SELECT CONCAT('*', UCASE(SHA1(UNHEX(SHA1('krikri-2575-one'))))) = authentication_string AS ok FROM mysql.user WHERE User = '#{user}' AND Host = '%'")
      row["query_result"][0][0]["ok"].as_i64.must_equal(1)

      drop_user(server, user)
    end
  end

  it "converts a dict priv before connecting and applies the grant" do
    live = SERVERS.select { |server| daemon_reachable?(server[:host], server[:port]) }
    skip "no MySQL/MariaDB server on 33306/33307/33308" if live.empty?

    live.each do |server|
      user = "krikri_2575_priv"
      drop_user(server, user)

      created = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%",
        "priv" => Krikri::NON_STRING_PARAM_PREFIX + %q({"krikri_2575_db.*": "SELECT"}),
      }.merge(login_args(server)))
      failed?(created).must_equal(false)
      created["msg"].as_s.must_equal("User added")

      # The GRANT the dict's "db.table:PRIV" converted to, read back from the
      # server's own privilege tables (SHOW GRANTS' key is column-named).
      row = mysql_query(server, "SELECT COUNT(*) AS c FROM information_schema.schema_privileges " \
                                "WHERE grantee LIKE '%#{user}%' AND table_schema = 'krikri_2575_db' " \
                                "AND privilege_type = 'SELECT'")
      row["query_result"][0][0]["c"].as_i64.must_equal(1)

      again = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host" => "%",
        "priv" => Krikri::NON_STRING_PARAM_PREFIX + %q({"krikri_2575_db.*": "SELECT"}),
      }.merge(login_args(server)))
      again["changed"].as_bool.must_equal(false)

      drop_user(server, user)
    end
  end

  it "fails host_all on a missing account without creating one" do
    live = SERVERS.select { |server| daemon_reachable?(server[:host], server[:port]) }
    skip "no MySQL/MariaDB server on 33306/33307/33308" if live.empty?

    live.each do |server|
      user = "krikri_2575_hostall"
      drop_user(server, user)

      result = PluginSpecHelper.run("mysql_user", {
        "name" => user, "host_all" => "true", "password" => "krikri-2575-pass",
      }.merge(login_args(server)))
      failed?(result).must_equal(true)
      result["msg"].as_s.must_equal("host_all parameter cannot be used when adding a user")

      row = mysql_query(server, "SELECT COUNT(*) AS c FROM mysql.user WHERE User = '#{user}'")
      row["query_result"][0][0]["c"].as_i64.must_equal(0)

      drop_user(server, user)
    end
  end
end
