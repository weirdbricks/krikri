require "../minitest_helper"
require "../../src/krikri/plugin_helpers/mysql_connection"

# Pins plugins/mysql_info.cr's TLS-material preflight (issue #2564).
# PyMySQL's Connection.__init__ builds its SSL context - opening the
# ca_cert and, when a cert is given, the client_cert/key - BEFORE its own
# connect_timeout range check and before the socket dial. MysqlConnection
# already modelled that for mysql_variables (#2578); mysql_info dialled
# first, so it reported a connection refusal where real fails with the
# bare OSError text (or with the range message) - live-verified against
# ansible-core 2.21.6 + ansible.mysql 5.2.0 (PyMySQL 1.2.3).
#
# The wrapper every case ends in names the target's Python connector, so
# these assertions use a shape regex instead of a pinned version (the same
# reason mysql_info has no in-process corpus case: see the issue's
# NOTES.md).
private CLOSED_HOST = "127.0.0.1"
private CLOSED_PORT = "33399"

private def tls_params(extra : Hash(String, String)) : Hash(String, String)
  {
    "login_host"     => CLOSED_HOST,
    "login_port"     => CLOSED_PORT,
    "login_user"     => "dbuser",
    "login_password" => "s3cretpass",
    "config_file"    => "/nonexistent/krikri.cnf",
  }.merge(extra)
end

private def run_info(extra : Hash(String, String)) : JSON::Any
  PluginSpecHelper.run("mysql_info", tls_params(extra))
end

private def driver_gate_message?(result : JSON::Any) : Bool
  result["msg"]?.try(&.as_s?) == Krikri::PluginHelpers::MysqlConnection::MYSQL_DRIVER_FAIL_MSG
end

# mysql_info.py's connection wrapper, connector identity and all.
private def wrapped?(result : JSON::Any, detail : String) : Bool
  msg = result["msg"]?.try(&.as_s?) || ""
  return false unless msg.starts_with?("unable to connect to database using ")
  msg.ends_with?("has the credentials. Exception message: #{detail}")
end

# `skip` is only available inside an `it` block; the helper raises the
# same exception the runner reports as a skip.
private def skip_without_driver : NoReturn
  raise Minitest::Skip.new("no PyMySQL/MySQLdb for the plugin's target interpreter")
end

private def assert_tls_failure(result : JSON::Any, detail : String)
  skip_without_driver if driver_gate_message?(result)
  result["failed"].as_bool.must_equal(true)
  wrapped?(result, detail).must_equal(true, result["msg"]?.try(&.as_s?) || "")
end

describe "mysql_info TLS material preflight" do
  it "reports an absent ca_cert as ENOENT before the dial" do
    assert_tls_failure(run_info({"ca_cert" => "$HOME/missing-krikri-ca.pem"}),
      "[Errno 2] No such file or directory")
  end

  it "reports a directory ca_cert as EISDIR before the dial" do
    dir = PluginSpecHelper.tmp_path("mysql-info-ca-dir")
    Dir.mkdir_p(dir)
    assert_tls_failure(run_info({"ca_cert" => dir}), "[Errno 21] Is a directory")
  end

  it "reports an absent client_cert before the dial" do
    assert_tls_failure(run_info({"client_cert" => "$HOME/missing-krikri-cert.pem"}),
      "[Errno 2] No such file or directory")
  end

  it "reports an absent ssl_cert alias the same way" do
    assert_tls_failure(run_info({"ssl_cert" => "$HOME/missing-krikri-cert.pem"}),
      "[Errno 2] No such file or directory")
  end

  it "opens a client_key only when a client_cert is given" do
    result = run_info({"client_key" => "$HOME/missing-krikri-key.pem"})
    skip_without_driver if driver_gate_message?(result)
    # A lone key is never opened by load_cert_chain, so the dial happens and
    # the refusal is the failure (no [Errno 2]).
    msg = result["msg"].as_s
    msg.wont_include("[Errno 2] No such file or directory")
    msg.must_include("(2003, ")
  end

  it "reports a TLS file error ahead of the connect_timeout range check" do
    # PyMySQL builds the SSL context before its own
    # `0 < connect_timeout <= 31536000` check, so the file error wins.
    assert_tls_failure(run_info({
      "ca_cert"         => "$HOME/missing-krikri-ca.pem",
      "connect_timeout" => "0",
    }), "[Errno 2] No such file or directory")
  end
end
