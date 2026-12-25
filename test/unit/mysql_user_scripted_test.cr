require "../minitest_helper"

# mysql_user's server-side checks (issue #3509) and its password branches
# (issue #3508), driven against a FakeMySqlServer that answers the statements
# each test scripts. The live mysql_user suites cover the same branches on
# real servers but skip when none is listening; these run in every suite.
#
# The comparisons are answered as LONGLONG columns, which is what `SELECT x =
# ?` and COUNT(*) read back as on a real server, so the driver's Int64 read
# succeeds unless a test asks for a VAR_STRING answer on purpose.

private SCRIPTED_USER_NEW_HASH = "*6BB4837EB74329105EE4568DDA7DC67ED2CA2AD9"

# What the plugin reports when the driver gives up reconnecting: the pool reruns
# a statement on a new connection after a lost one, then raises this.
private SCRIPTED_USER_RECONNECT_MSG = "MySQL error: lost connection to the MySQL server and could not reconnect"

# The statements the plugin's own checks issue, answered from the scenario.
# Anything not named keeps the server's default answer (VERSION(), an OK).
private def scripted_user_answers(hosts : Array(String) = ["localhost"],
                                  password_compare : FakeMySqlServer::FakeMySqlAnswer? = nil,
                                  plugin_compare : FakeMySqlServer::FakeMySqlAnswer? = nil) : Proc(String, FakeMySqlServer::FakeMySqlAnswer?)
  # Default: the password is not yet set (COUNT(*) = 0), so it is changed.
  password_compare ||= FakeMySqlServer::FakeMySqlAnswer.new(rows: ["0"], longlong: true)
  ->(statement : String) : FakeMySqlServer::FakeMySqlAnswer? do
    case
    when statement.starts_with?("SELECT User FROM mysql.user")
      FakeMySqlServer::FakeMySqlAnswer.new(rows: ["krikri_app"])
    when statement.starts_with?("SELECT Host FROM mysql.user")
      FakeMySqlServer::FakeMySqlAnswer.new(rows: hosts)
    when statement.starts_with?("SELECT CONCAT('*'")
      FakeMySqlServer::FakeMySqlAnswer.new(rows: [SCRIPTED_USER_NEW_HASH])
    when statement.starts_with?("SELECT COUNT(*) FROM mysql.user")
      password_compare
    when statement.starts_with?("SELECT plugin = ?")
      plugin_compare
    end
  end
end

private def scripted_user_run(server : FakeMySqlServer, params : Hash(String, String)) : JSON::Any
  config_file = File.join(PluginSpecHelper.tmp_path("mysql-user-scripted"), "my.cnf")
  Dir.mkdir_p(File.dirname(config_file))
  File.write(config_file, "")
  PluginSpecHelper.run("mysql_user", {
    "name"           => "krikri_app",
    "login_host"     => "127.0.0.1",
    "login_port"     => server.port.to_s,
    "login_user"     => "root",
    "login_password" => "krikri",
    "config_file"    => config_file,
  }.merge(params))
end

private def scripted_user_alters(server : FakeMySqlServer) : Array(String)
  server.queries.select(&.starts_with?("ALTER USER"))
end

describe "mysql_user scripted server-side checks" do
  it "fails with the server's lost-connection text when the plugin check loses its connection" do
    server = FakeMySqlServer.new(reconnects: true, answers: scripted_user_answers(
      plugin_compare: FakeMySqlServer::FakeMySqlAnswer.new(
        err: {2013, "Lost connection to MySQL server during query"})))
    begin
      result = scripted_user_run(server, {"plugin" => "mysql_native_password"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(SCRIPTED_USER_RECONNECT_MSG)
      # The point of #3509: a lost connection must not look like "does not
      # match" and re-issue the ALTER.
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "fails with the server's lost-connection text when the password check loses its connection" do
    server = FakeMySqlServer.new(reconnects: true, answers: scripted_user_answers(
      password_compare: FakeMySqlServer::FakeMySqlAnswer.new(
        err: {2013, "Lost connection to MySQL server during query"})))
    begin
      result = scripted_user_run(server, {"password" => "secret"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(SCRIPTED_USER_RECONNECT_MSG)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "fails cleanly, with a message, when the connection drops during the plugin check" do
    server = FakeMySqlServer.new(reconnects: true, answers: scripted_user_answers(
      plugin_compare: FakeMySqlServer::FakeMySqlAnswer.new(drop: true)))
    begin
      result = scripted_user_run(server, {"plugin" => "mysql_native_password"})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(SCRIPTED_USER_RECONNECT_MSG)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "takes a plugin compare the driver cannot read as Int64 as no match" do
    # A VAR_STRING answer is the ColumnTypeMismatchError fallback: the
    # comparison reports "does not match", so the plugin ALTER is issued.
    server = FakeMySqlServer.new(answers: scripted_user_answers(
      plugin_compare: FakeMySqlServer::FakeMySqlAnswer.new(rows: ["1"])))
    begin
      result = scripted_user_run(server, {"plugin" => "mysql_native_password"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("User unchanged")
      scripted_user_alters(server).must_equal(
        ["ALTER USER 'krikri_app'@'localhost' IDENTIFIED WITH 'mysql_native_password'"])
    ensure
      server.close
    end
  end

  it "takes a password compare the driver cannot read as Int64 as no match" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(
      password_compare: FakeMySqlServer::FakeMySqlAnswer.new(rows: ["1"])))
    begin
      result = scripted_user_run(server, {"password" => "secret"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Password updated (new style)")
      scripted_user_alters(server).size.must_equal(1)
    ensure
      server.close
    end
  end

  it "keeps a plugin that already matches as no change" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(
      plugin_compare: FakeMySqlServer::FakeMySqlAnswer.new(rows: ["1"], longlong: true)))
    begin
      result = scripted_user_run(server, {"plugin" => "mysql_native_password"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("User unchanged")
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end
end

describe "mysql_user scripted password branches" do
  it "updates a single host's password and reports the change" do
    server = FakeMySqlServer.new(answers: scripted_user_answers)
    begin
      result = scripted_user_run(server, {"password" => "secret"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Password updated (new style)")
      result["password_changed"].as_bool.must_equal(true)
      scripted_user_alters(server).must_equal([
        "ALTER USER 'krikri_app'@'localhost' IDENTIFIED WITH mysql_native_password AS '#{SCRIPTED_USER_NEW_HASH}'",
      ])
    ensure
      server.close
    end
  end

  it "reports a single host's password change in check mode without issuing it" do
    server = FakeMySqlServer.new(answers: scripted_user_answers)
    begin
      result = scripted_user_run(server, {"password" => "secret", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Password updated")
      result["password_changed"].as_bool.must_equal(true)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "updates every host's password under host_all and reports the change" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(hosts: ["localhost", "%"]))
    begin
      result = scripted_user_run(server, {"password" => "secret", "host_all" => "true"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Password updated (new style)")
      result["password_changed"].as_bool.must_equal(true)
      scripted_user_alters(server).must_equal([
        "ALTER USER 'krikri_app'@'localhost' IDENTIFIED WITH mysql_native_password AS '#{SCRIPTED_USER_NEW_HASH}'",
        "ALTER USER 'krikri_app'@'%' IDENTIFIED WITH mysql_native_password AS '#{SCRIPTED_USER_NEW_HASH}'",
      ])
    ensure
      server.close
    end
  end

  it "reports host_all's password change in check mode and stops at the first host" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(hosts: ["localhost", "%"]))
    begin
      result = scripted_user_run(server,
        {"password" => "secret", "host_all" => "true", "_ansible_check_mode" => "true"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Password updated")
      result["password_changed"].as_bool.must_equal(true)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "leaves a single host whose password already matches alone" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(
      password_compare: FakeMySqlServer::FakeMySqlAnswer.new(rows: ["1"], longlong: true)))
    begin
      result = scripted_user_run(server, {"password" => "secret"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("User unchanged")
      result["password_changed"].as_bool.must_equal(false)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end

  it "leaves host_all hosts whose passwords already match alone" do
    server = FakeMySqlServer.new(answers: scripted_user_answers(
      hosts: ["localhost", "%"],
      password_compare: FakeMySqlServer::FakeMySqlAnswer.new(rows: ["1"], longlong: true)))
    begin
      result = scripted_user_run(server, {"password" => "secret", "host_all" => "true"})

      result["failed"].as_bool.must_equal(false)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("User unchanged")
      result["password_changed"].as_bool.must_equal(false)
      scripted_user_alters(server).must_equal([] of String)
    ensure
      server.close
    end
  end
end
