require "../minitest_helper"

# A server that answers the handshake response with an ERR packet is
# mysql_connect() failing in real: the module's own connection-failure
# fail_json takes over, with pymysql's `(errno, "message")` exception form
# as its tail. The vendored driver raises the same PacketError type there
# and mid-session, so the plugins have to tell the two apart themselves
# (issues #2543, #2573, #2564, #2575, #2578).
private def rejected_login(errno : Int32 = 1045,
                           message : String = "Access denied for user 'kpguser'@'localhost' (using password: YES)",
                           version : String = "8.0.0") : FakeMySqlServer
  FakeMySqlServer.new(version: version, auth_rejection: {errno, message})
end

# An option file that exists, so mysql_db/mysql_variables take the
# "blame the credentials" branch instead of naming the missing file.
private def existing_option_file(name : String) : String
  path = File.join(PluginSpecHelper.tmp_path(name), "my.cnf")
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "")
  path
end

private def login_params(server : FakeMySqlServer, config_file : String) : Hash(String, String)
  {
    "login_host"     => "127.0.0.1",
    "login_port"     => server.port.to_s,
    "login_user"     => "kpguser",
    "login_password" => "kpgpass",
    "config_file"    => config_file,
  }
end

private def quoted(message : String) : String
  message.inspect
end

describe "mysql_* login rejected during the handshake" do
  it "mysql_db reports mysql_connect's wrapper, not a query error" do
    server = rejected_login
    begin
      config_file = existing_option_file("mysql-db-handshake")
      result = PluginSpecHelper.run("mysql_db", login_params(server, config_file).merge({"name" => "krikri_probe"}))
      message = "Access denied for user 'kpguser'@'localhost' (using password: YES)"

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "unable to connect to database, check login_user and login_password are correct or " \
        "#{config_file} has the credentials. Exception message: (1045, #{quoted(message)})")
    ensure
      server.close
    end
  end

  it "mysql_variables reports mysql_connect's wrapper" do
    server = rejected_login
    begin
      config_file = existing_option_file("mysql-variables-handshake")
      result = PluginSpecHelper.run("mysql_variables",
        login_params(server, config_file).merge({"variable" => "max_connections"}))
      message = "Access denied for user 'kpguser'@'localhost' (using password: YES)"

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "unable to connect to database, check login_user and login_password are correct or " \
        "#{config_file} has the credentials. Exception message: (1045, #{quoted(message)})")
    ensure
      server.close
    end
  end

  it "mysql_query reports mysql_connect's wrapper" do
    server = rejected_login
    begin
      config_file = existing_option_file("mysql-query-handshake")
      result = PluginSpecHelper.run("mysql_query",
        login_params(server, config_file).merge({"query" => "SELECT 1"}))
      message = "Access denied for user 'kpguser'@'localhost' (using password: YES)"

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "unable to connect to database, check login_user and login_password are correct or " \
        "#{config_file} has the credentials. Exception message: (1045, #{quoted(message)})")
    ensure
      server.close
    end
  end

  it "mysql_user reports mysql_connect's wrapper" do
    server = rejected_login
    begin
      config_file = existing_option_file("mysql-user-handshake")
      result = PluginSpecHelper.run("mysql_user",
        login_params(server, config_file).merge({"name" => "kpguser", "host" => "localhost"}))
      message = "Access denied for user 'kpguser'@'localhost' (using password: YES)"

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "unable to connect to database, check login_user and login_password are correct or " \
        "#{config_file} has the credentials. Exception message: (1045, #{quoted(message)})")
    ensure
      server.close
    end
  end

  it "mysql_info reports mysql_connect's connector-naming wrapper" do
    server = rejected_login
    begin
      config_file = existing_option_file("mysql-info-handshake")
      result = PluginSpecHelper.run("mysql_info",
        login_params(server, config_file).merge({"filter" => "version"}))
      message = "Access denied for user 'kpguser'@'localhost' (using password: YES)"

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(
        /\Aunable to connect to database using pymysql [\d.]+, check login_user and login_password are correct or #{Regex.escape(config_file)} has the credentials\. Exception message: \(1045, #{Regex.escape(quoted(message))}\)\z/)
    ensure
      server.close
    end
  end

  it "mysql_info asks the handshake to select login_db, as real's mysql_connect does" do
    server = rejected_login(1049, "Unknown database 'krikridb'")
    begin
      config_file = existing_option_file("mysql-info-login-db")
      result = PluginSpecHelper.run("mysql_info",
        login_params(server, config_file).merge({"login_db" => "krikridb", "filter" => "version"}))

      server.initial_catalog.must_equal("krikridb")
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/Exception message: \(1049, "Unknown database 'krikridb'"\)\z/)
    ensure
      server.close
    end
  end
end
