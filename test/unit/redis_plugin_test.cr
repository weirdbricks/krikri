require "../minitest_helper"
require "file_utils"

# Regression spec for plugins/redis.cr, the native port of
# community.general.redis added for issue #2229 (claranet.redis).
#
# Before the port krikri dropped the role's "ensure redis conf is set
# without password" loop as "uses unimplemented plugin:
# community.general.redis" (every item `skipping:`, exit 4) where real
# Ansible ran the module and answered `ok` for each already-converged key,
# --check included.
#
# Shapes pinned here (all from community.general 13.2.0's redis.py):
# - command=config answers the normalized value it compared with, and
#   changes only when CONFIG GET's stored text differs;
# - --check never writes the value back;
# - `4GB` normalizes to the 4294967296 the server itself reports;
# - a server error reply loses redis-py's leading error code ("ERR ") -
#   real Ansible's "unable to write config:" text has no prefix;
# - a refused connect is redis-py's own "Error 111 connecting to
#   <host>:<port>. Connection refused." text under the module's "unable to
#   connect to database: " prefix;
# - a missing `command` fails with "A valid command must be provided";
# - command=flush reports flushed without touching the server in check
#   mode.
class RedisFixtureServer
  getter port : Int32
  getter config : Hash(String, String)
  getter commands : Array(String)

  def initialize(config : Hash(String, String), immutable : Set(String) = Set(String).new)
    @config = config
    @immutable = immutable
    @commands = [] of String
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.local_address.port
    spawn { accept_loop }
  end

  def close : Nil
    @server.close
  rescue
  end

  private def accept_loop
    while socket = @server.accept?
      spawn { handle(socket) }
    end
  rescue
  end

  private def handle(socket : TCPSocket) : Nil
    socket.read_timeout = 10.seconds
    socket.write_timeout = 10.seconds
    while args = read_command(socket)
      @commands << args.join(" ")
      reply(socket, args)
      socket.flush
    end
  rescue IO::Error
    # The plugin closes the connection when it is done with it.
  ensure
    socket.close rescue nil
  end

  private def reply(socket : TCPSocket, args : Array(String)) : Nil
    case args[0]?
    when "PING"
      socket << "+PONG\r\n"
    when "CONFIG"
      config_reply(socket, args)
    when "INFO"
      body = "role:master\r\nmaster_host:127.0.0.1\r\nmaster_port:6379\r\n"
      socket << "$#{body.bytesize}\r\n#{body}\r\n"
    else
      socket << "+OK\r\n"
    end
  end

  private def config_reply(socket : TCPSocket, args : Array(String)) : Nil
    name = args[2]? || ""
    if args[1]? == "GET"
      value = @config[name]?
      if value
        socket << "*2\r\n$#{name.bytesize}\r\n#{name}\r\n$#{value.bytesize}\r\n#{value}\r\n"
      else
        socket << "*0\r\n"
      end
    else
      # A real redis refuses to set an immutable parameter this way, which
      # is the error surface the module reports verbatim.
      if @immutable.includes?(name)
        socket << "-ERR CONFIG SET failed (possibly related to argument '#{name}') - can't set immutable config\r\n"
        return
      end
      @config[name] = args[3]? || ""
      socket << "+OK\r\n"
    end
  end

  private def read_command(socket : TCPSocket) : Array(String)?
    header = socket.gets("\r\n", true)
    return nil unless header
    return nil unless header.starts_with?('*')

    count = header.byte_slice(1).to_i
    args = Array(String).new(count)
    count.times do
      length_header = socket.gets("\r\n", true) || return nil
      length = length_header.byte_slice(1).to_i
      payload = Bytes.new(length)
      socket.read_fully(payload)
      socket.gets("\r\n", true)
      args << String.new(payload)
    end
    args
  end
end

# Every spec here pins the module's server behavior, which real only
# reaches past community.general's module_utils import gate
# (plugins/module_utils/redis.py's fail_imports, issue #3120): a target
# whose Python cannot import the `redis` library fails at the gate before
# any connection. The test host's python need not carry python3-redis
# (the 3120 corpus case is the shape its absence produces), so each run
# carries a stub `redis` module on PYTHONPATH - enough for module_utils'
# `from redis import Redis` to import - and the plugin's own native client
# does the rest.
private def redis_plugin_stub_env : Hash(String, String)
  root = PluginSpecHelper.tmp_path("redis-plugin-stub")
  FileUtils.mkdir_p(root)
  File.write(File.join(root, "redis.py"),
    "class Redis:\n    pass\n\n\nclass StrictRedis(Redis):\n    pass\n\n\n__version__ = '5.0.0'\n")
  {"PYTHONPATH" => root}
end

describe "redis plugin config command" do
  it "answers ok for a value the server already holds" do
    server = RedisFixtureServer.new({"bind" => "0.0.0.0"})
    begin
      result = PluginSpecHelper.run("redis", {
        "command"             => "config",
        "name"                => "bind",
        "value"               => "0.0.0.0",
        "login_host"          => "127.0.0.1",
        "login_port"          => server.port.to_s,
        "_ansible_check_mode" => "true",
      }, env: redis_plugin_stub_env)

      result["failed"]?.must_be_nil
      result["changed"].as_bool.must_equal(false)
      result["name"].as_s.must_equal("bind")
      result["value"].as_s.must_equal("0.0.0.0")
    ensure
      server.close
    end
  end

  it "reports changed for a stale value under --check and leaves the server alone" do
    server = RedisFixtureServer.new({"maxmemory" => "536870912"})
    begin
      result = PluginSpecHelper.run("redis", {
        "command"             => "config",
        "name"                => "maxmemory",
        "value"               => "806145228",
        "login_host"          => "127.0.0.1",
        "login_port"          => server.port.to_s,
        "_ansible_check_mode" => "true",
      }, env: redis_plugin_stub_env)

      result["changed"].as_bool.must_equal(true)
      result["value"].as_s.must_equal("806145228")
      server.config["maxmemory"].must_equal("536870912")
      server.commands.none?(&.starts_with?("CONFIG SET")).must_equal(true)
    ensure
      server.close
    end
  end

  it "writes the normalized byte count when a size is given as 4GB" do
    server = RedisFixtureServer.new({"maxmemory" => "536870912"})
    begin
      result = PluginSpecHelper.run("redis", {
        "command"    => "config",
        "name"       => "maxmemory",
        "value"      => "4GB",
        "login_host" => "127.0.0.1",
        "login_port" => server.port.to_s,
      }, env: redis_plugin_stub_env)

      result["changed"].as_bool.must_equal(true)
      result["value"].as_s.must_equal("4294967296")
      server.config["maxmemory"].must_equal("4294967296")
    ensure
      server.close
    end
  end

  it "reports the server's refusal without redis-py's error code prefix" do
    server = RedisFixtureServer.new({"dir" => "/var/lib/redis"}, Set{"dir"})
    begin
      result = PluginSpecHelper.run("redis", {
        "command"    => "config",
        "name"       => "dir",
        "value"      => "/srv/redis",
        "login_host" => "127.0.0.1",
        "login_port" => server.port.to_s,
      }, env: redis_plugin_stub_env)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "unable to write config: CONFIG SET failed (possibly related to argument 'dir') - can't set immutable config"
      )
    ensure
      server.close
    end
  end

  it "fails with redis-py's connection text when nothing is listening" do
    probe = TCPServer.new("127.0.0.1", 0)
    port = probe.local_address.port
    probe.close

    result = PluginSpecHelper.run("redis", {
      "command"    => "config",
      "name"       => "bind",
      "value"      => "0.0.0.0",
      "login_host" => "127.0.0.1",
      "login_port" => port.to_s,
    }, env: redis_plugin_stub_env)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "unable to connect to database: Error 111 connecting to 127.0.0.1:#{port}. Connection refused."
    )
  end

  it "fails a task that names no command" do
    result = PluginSpecHelper.run("redis", {"name" => "bind", "value" => "0.0.0.0"}, env: redis_plugin_stub_env)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("A valid command must be provided")
  end
end

describe "redis plugin flush command" do
  it "reports flushed without running FLUSHALL under --check" do
    server = RedisFixtureServer.new({"bind" => "0.0.0.0"})
    begin
      result = PluginSpecHelper.run("redis", {
        "command"             => "flush",
        "login_host"          => "127.0.0.1",
        "login_port"          => server.port.to_s,
        "_ansible_check_mode" => "true",
      }, env: redis_plugin_stub_env)

      result["changed"].as_bool.must_equal(true)
      result["flushed"].as_bool.must_equal(true)
      server.commands.none?(&.starts_with?("FLUSHALL")).must_equal(true)
    ensure
      server.close
    end
  end
end
