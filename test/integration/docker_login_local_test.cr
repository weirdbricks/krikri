require "../minitest_helper"
require "http/server"
require "json"

# docker_login's login/logout/store surface, end to end against a fake
# Docker daemon on a UNIX socket: the module's client construction (GET
# /version), POST /auth, DockerFileStore's file bytes and credential
# helper dispatch all run for real, with no registry and no docker
# binary (issue #2569). Expected values were live-verified against
# ansible-core 2.21.6 + community.docker 5.2.1 over the same fake daemon
# shapes.
private class FakeLoginDaemon
  getter requests = [] of String
  getter socket_path : String
  # A scratch HOME per daemon: the module's client construction parses
  # the default ~/.docker/config.json, so the developer's own config must
  # never be visible to these specs.
  getter home : String
  @server : HTTP::Server

  def initialize(@socket_path : String,
                 version_code : Int32 = 200,
                 version_body : String = %({"ApiVersion": "1.41", "MinAPIVersion": "1.12", "Version": "24.0.0"}),
                 auth_code : Int32 = 200,
                 auth_body : String = %({"Status": "Login Succeeded", "IdentityToken": ""}))
    @server = HTTP::Server.new do |context|
      method = context.request.method
      path = context.request.path
      @requests << "#{method} #{path}"
      if method == "GET" && path == "/version"
        context.response.status_code = version_code
        context.response.content_type = "application/json"
        context.response.print version_body
      elsif method == "POST" && path.ends_with?("/auth")
        context.response.status_code = auth_code
        context.response.content_type = "application/json"
        context.response.print auth_body
      else
        context.response.status_code = 404
        context.response.print %({"message": "not found"})
      end
    end
    @home = PluginSpecHelper.tmp_path("docker-login-home-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(@home)
    File.delete?(@socket_path)
    @server.bind_unix(@socket_path)
    server = @server
    spawn do
      server.listen
    rescue
    end
  end

  def close : Nil
    @server.close
    File.delete?(@socket_path)
  end
end

private def with_login_daemon(version_code : Int32 = 200,
                              version_body : String = %({"ApiVersion": "1.41", "MinAPIVersion": "1.12", "Version": "24.0.0"}),
                              auth_code : Int32 = 200,
                              auth_body : String = %({"Status": "Login Succeeded", "IdentityToken": ""}), &)
  socket = PluginSpecHelper.tmp_path("docker-login-#{Random::Secure.hex(4)}.sock")
  daemon = FakeLoginDaemon.new(socket, version_code, version_body, auth_code, auth_body)
  begin
    yield daemon
  ensure
    daemon.close
  end
end

private def run_login(daemon : FakeLoginDaemon, params : Hash(String, String), chdir : String? = nil) : JSON::Any
  PluginSpecHelper.run("docker_login", params, chdir: chdir, env: {"HOME" => daemon.home})
end

private def login_config_path(name : String, content : String? = nil) : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, content) if content
  path
end

private def login_params(daemon : FakeLoginDaemon, config_path : String, extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {
    "registry_url" => "registry.example.com",
    "username"     => "alice",
    "password"     => "sekret",
    "config_path"  => config_path,
    "docker_host"  => "unix://#{daemon.socket_path}",
  }.merge(extra)
end

private LOGIN_PRETTY_CONFIG = %({\n    "auths": {\n        "registry.example.com": {\n            "auth": "YWxpY2U6c2VrcmV0"\n        }\n    }\n})

describe "docker_login against a fake daemon" do
  it "writes the daemon-accepted credentials in DockerFileStore's exact bytes" do
    with_login_daemon do |daemon|
      path = login_config_path("login-success.json")
      File.delete?(path)
      result = run_login(daemon, login_params(daemon, path))

      result["changed"].as_bool.must_equal(true)
      result["failed"].as_bool.must_equal(false)
      result["login_result"].as_h.keys.must_equal(["Status", "IdentityToken"])
      result["login_result"]["Status"].as_s.must_equal("Login Succeeded")
      result.as_h.keys.to_a.must_equal(["changed", "login_result", "failed"])
      File.read(path).must_equal(LOGIN_PRETTY_CONFIG)
      File.info(path).permissions.value.must_equal(0o600)
      daemon.requests.must_equal(["GET /version", "POST /auth"])
    end
  end

  it "short-circuits a stored username and returns the stored authcfg as login_result" do
    with_login_daemon do |daemon|
      path = login_config_path("login-idempotent.json",
        %({"auths": {"registry.example.com": {"auth": "YWxpY2U6c2VrcmV0"}}}))
      result = run_login(daemon, login_params(daemon, path))

      result["changed"].as_bool.must_equal(false)
      result["login_result"].as_h.keys.must_equal(["username", "email", "serveraddress"])
      result["login_result"]["username"].as_s.must_equal("alice")
      result["login_result"]["email"].raw.must_be_nil
      result["login_result"]["serveraddress"].as_s.must_equal("registry.example.com")
      daemon.requests.must_equal(["GET /version"])
      JSON.parse(File.read(path))["auths"].as_h["registry.example.com"]["auth"].as_s.must_equal("YWxpY2U6c2VrcmV0")
    end
  end

  it "re-authorizes when the stored username matches but the password differs" do
    with_login_daemon do |daemon|
      path = login_config_path("login-other-password.json",
        %({"auths": {"registry.example.com": {"auth": "#{Base64.strict_encode("alice:old")}"}}}))
      result = run_login(daemon, login_params(daemon, path))

      result["changed"].as_bool.must_equal(true)
      result["login_result"].as_h.keys.must_equal(["Status", "IdentityToken"])
      daemon.requests.must_equal(["GET /version", "POST /auth"])
      File.read(path).must_equal(LOGIN_PRETTY_CONFIG)
    end
  end

  it "re-authorizes and rewrites when reauthorize is true" do
    with_login_daemon do |daemon|
      path = login_config_path("login-reauth.json",
        %({"auths": {"registry.example.com": {"auth": "YWxpY2U6c2VrcmV0"}}}))
      result = run_login(daemon, login_params(daemon, path, {"reauthorize" => "true"}))

      result["changed"].as_bool.must_equal(true)
      daemon.requests.must_equal(["GET /version", "POST /auth"])
    end
  end

  it "authenticates in check mode but writes nothing" do
    with_login_daemon do |daemon|
      path = login_config_path("login-check.json")
      File.delete?(path)
      result = run_login(daemon, login_params(daemon, path, {"_ansible_check_mode" => "true"}))

      result["changed"].as_bool.must_equal(true)
      daemon.requests.must_equal(["GET /version", "POST /auth"])
      File.exists?(path).must_equal(false)
    end
  end

  it "matches a scheme-prefixed config key but stores under the requested registry" do
    with_login_daemon do |daemon|
      path = login_config_path("login-scheme-key.json",
        %({"auths": {"https://registry.example.com": {"auth": "YWxpY2U6c2VrcmV0"}}}))
      result = run_login(daemon, login_params(daemon, path))

      result["changed"].as_bool.must_equal(true)
      result["login_result"]["serveraddress"].as_s.must_equal("https://registry.example.com")
      daemon.requests.must_equal(["GET /version"])
      JSON.parse(File.read(path))["auths"].as_h.keys.must_equal(["https://registry.example.com", "registry.example.com"])
    end
  end

  it "erases the registry entry with real's pretty rewrite and keeps the file mode" do
    with_login_daemon do |daemon|
      path = login_config_path("logout.json",
        %({"auths": {"registry.example.com": {"auth": "YWxpY2U6c2VrcmV0"}, "other.example.com": {"auth": "Ym9iOnB3"}}, "experimental": "disabled"}))
      File.chmod(path, 0o644)
      result = run_login(daemon, login_params(daemon, path, {"state" => "absent"}))

      result["changed"].as_bool.must_equal(true)
      result["login_result"].as_h.empty?.must_equal(true)
      File.info(path).permissions.value.must_equal(0o644)
      File.read(path).must_equal(%({\n    "auths": {\n        "other.example.com": {\n            "auth": "Ym9iOnB3"\n        }\n    },\n    "experimental": "disabled"\n}))
      daemon.requests.must_equal(["GET /version"])

      again = run_login(daemon, login_params(daemon, path, {"state" => "absent"}))
      again["changed"].as_bool.must_equal(false)
    end
  end

  it "leaves the config untouched in check mode on logout" do
    with_login_daemon do |daemon|
      original = %({"auths": {"registry.example.com": {"auth": "YWxpY2U6c2VrcmV0"}}})
      path = login_config_path("logout-check.json", original)
      result = run_login(daemon, login_params(daemon, path, {"state" => "absent", "_ansible_check_mode" => "true"}))

      result["changed"].as_bool.must_equal(true)
      File.read(path).must_equal(original)
    end
  end

  it "quotes the SDK's APIError wording when the daemon rejects the credentials" do
    with_login_daemon(auth_code: 500, auth_body: %({"message": "login attempt to registry.example.com failed with status: 401 Unauthorized"})) do |daemon|
      path = login_config_path("login-rejected.json")
      File.delete?(path)
      result = run_login(daemon, login_params(daemon, path))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Logging into registry.example.com for user alice failed - " \
                                    "500 Server Error for http+docker://localhost/v1.41/auth: Internal Server Error " \
                                    "(\"login attempt to registry.example.com failed with status: 401 Unauthorized\")")
      File.exists?(path).must_equal(false)
    end
  end

  it "renders a /version HTTP failure as real's Error connecting chain" do
    with_login_daemon(version_code: 500, version_body: %({"message": "boom"})) do |daemon|
      path = login_config_path("login-bad-version.json")
      result = run_login(daemon, login_params(daemon, path))

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Error connecting: Error while fetching server API version: " \
                                    "500 Server Error for http+docker://localhost/version: Internal Server Error (\"boom\")")
    end
  end

  it "renders a /version body without message as Python's KeyError repr" do
    with_login_daemon(version_code: 500, version_body: %({"foo": 1})) do |daemon|
      path = login_config_path("login-version-keyerror.json")
      result = run_login(daemon, login_params(daemon, path))

      result["msg"].as_s.must_equal("Error connecting: Error while fetching server API version: 'message'")
    end
  end

  it "skips the /version round trip when api_version is pinned" do
    with_login_daemon(version_code: 500, version_body: %({"message": "boom"})) do |daemon|
      path = login_config_path("login-pinned-version.json")
      result = run_login(daemon, login_params(daemon, path, {"api_version" => "1.41"}))

      result["changed"].as_bool.must_equal(true)
      daemon.requests.must_equal(["POST /auth"])
    end
  end

  it "enforces the daemon's 1.25 API minimum" do
    with_login_daemon(version_body: %({"ApiVersion": "1.24"})) do |daemon|
      path = login_config_path("login-old-daemon.json")
      result = run_login(daemon, login_params(daemon, path))

      result["msg"].as_s.must_equal("Docker API version is 1.24. Minimum version required is 1.25.")
    end
  end

  it "crashes with os.makedirs' Errno 2 for a bare relative config_path" do
    with_login_daemon do |daemon|
      dir = PluginSpecHelper.tmp_path("login-relative-dir")
      FileUtils.mkdir_p(dir)
      result = run_login(daemon, login_params(daemon, "relative-config.json"), chdir: dir)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Task failed: Module failed: [Errno 2] No such file or directory: ''")
    end
  end

  it "reports a malformed auths entry as real's Invalid configuration failure" do
    with_login_daemon do |daemon|
      path = login_config_path("login-malformed.json", %({"auths": {"registry.example.com": "notadict"}}))
      result = run_login(daemon, login_params(daemon, path))

      result["msg"].as_s.must_equal("Logging into registry.example.com for user alice failed - Invalid configuration for registry registry.example.com")
      daemon.requests.must_equal(["GET /version"])
    end
  end

  it "wraps a malformed auths entry on logout as an unexpected Docker error" do
    with_login_daemon do |daemon|
      path = login_config_path("logout-malformed.json", %({"auths": {"registry.example.com": "notadict"}}))
      result = run_login(daemon, login_params(daemon, path, {"state" => "absent"}))

      result["msg"].as_s.must_equal("An unexpected Docker error occurred: Invalid configuration for registry registry.example.com")
      daemon.requests.must_equal(["GET /version"])
    end
  end

  it "censors a password the daemon echoed back into login_result" do
    with_login_daemon(auth_body: %({"Status": "Login Succeeded", "Echo": "sekret", "Wrapped": "user sekret end"})) do |daemon|
      path = login_config_path("login-censor.json")
      result = run_login(daemon, login_params(daemon, path))

      result["login_result"]["Echo"].as_s.must_equal("VALUE_SPECIFIED_IN_NO_LOG_PARAMETER")
      result["login_result"]["Wrapped"].as_s.must_equal("user ******** end")
    end
  end

  it "reports the NoneType wording for an explicit null boolean option" do
    with_login_daemon do |daemon|
      path = login_config_path("login-null-bool.json")
      result = PluginSpecHelper.run_raw("docker_login", {
        "registry_url" => JSON::Any.new("registry.example.com"),
        "username"     => JSON::Any.new("alice"),
        "password"     => JSON::Any.new("sekret"),
        "config_path"  => JSON::Any.new(path),
        "docker_host"  => JSON::Any.new("unix://#{daemon.socket_path}"),
        "reauthorize"  => JSON::Any.new(nil),
      }, env: {"HOME" => daemon.home})

      result["msg"].as_s.must_equal("argument 'reauthorize' is of type NoneType and we were unable to convert to bool: " \
                                    "<class 'NoneType'> cannot be converted to a bool")
    end
  end

  it "seeds a not-found current as empty credentials, so an empty login is a no-op" do
    with_login_daemon do |daemon|
      path = login_config_path("login-empty-noop.json")
      File.delete?(path)
      result = run_login(daemon, login_params(daemon, path, {"username" => "", "password" => ""}))

      result["changed"].as_bool.must_equal(false)
      daemon.requests.must_equal(["GET /version", "POST /auth"])
      File.exists?(path).must_equal(false)
    end
  end

  it "quotes Python's utf-8 decode error for a non-UTF8 auth payload" do
    with_login_daemon do |daemon|
      path = login_config_path("login-bad-utf8.json", %({"auths": {"registry.example.com": {"auth": "//79OnA6"}}}))
      result = run_login(daemon, login_params(daemon, path))

      result["msg"].as_s.must_equal("Logging into registry.example.com for user alice failed - " \
                                    "'utf-8' codec can't decode byte 0xff in position 0: invalid start byte")
    end
  end

  it "reports an uninstalled credential helper unwrapped, like the SDK" do
    with_login_daemon do |daemon|
      path = login_config_path("login-missing-helper.json", %({"credsStore": "krikri-no-such-helper"}))
      result = run_login(daemon, login_params(daemon, path))

      result["msg"].as_s.must_equal("Logging into registry.example.com for user alice failed - " \
                                    "docker-credential-krikri-no-such-helper not installed or not available in PATH")
    end
  end
end
