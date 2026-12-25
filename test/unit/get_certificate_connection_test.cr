require "../minitest_helper"
require "socket"

# Pins plugins/get_certificate.cr's native connection attempt against
# real community.crypto.get_certificate: the module connects natively
# (socket.create_connection, or an explicit hop to the proxy pair when
# proxy_host is set) and wraps ANY connection exception in the same
# fail_json - its `error: {e}` tail is the raw Python exception text
# (gaierror "[Errno -2] Name or service not known" for a DNS failure,
# OSError "[Errno 111] Connection refused" for a closed port).
describe "get_certificate connection errors" do
  it "reports a DNS failure with Python's gaierror text" do
    result = PluginSpecHelper.run("get_certificate", {
      "host" => "krikri-dns-probe-test.invalid",
      "port" => "443",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to get cert from krikri-dns-probe-test.invalid:443, error: [Errno -2] Name or service not known")
  end

  it "reports a refused connection with Python's OSError text" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    server.close

    result = PluginSpecHelper.run("get_certificate", {
      "host" => "127.0.0.1",
      "port" => port.to_s,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to get cert from 127.0.0.1:#{port}, error: [Errno 111] Connection refused")
  end

  it "reports a refused proxy hop via the via-proxy message" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    server.close

    result = PluginSpecHelper.run("get_certificate", {
      "host"       => "example.com",
      "port"       => "443",
      "proxy_host" => "127.0.0.1",
      "proxy_port" => port.to_s,
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to get cert via proxy 127.0.0.1:#{port} from example.com:443, error: [Errno 111] Connection refused")
  end

  # Yields the port of a local listener whose accept queue is full: Linux
  # drops every further SYN, so a connect to it is still in flight when the
  # deadline expires. A reserved address such as 192.0.2.1 does not promise
  # that - some networks answer it with "No route to host".
  private def with_unanswering_port(&)
    server = TCPServer.new("127.0.0.1", 0, backlog: 0)
    clients = [] of TCPSocket
    begin
      port = server.local_address.port
      filled = false
      10.times do
        clients << TCPSocket.new("127.0.0.1", port, connect_timeout: 300.milliseconds)
      rescue IO::TimeoutError
        filled = true
        break
      end
      assert filled, "the listener's accept queue never filled"
      yield port
    ensure
      clients.each(&.close)
      server.close
    end
  end

  it "reports a connect the kernel never answers with Python's TimeoutError text" do
    with_unanswering_port do |port|
      started = Time.instant
      result = PluginSpecHelper.run("get_certificate", {
        "host"    => "127.0.0.1",
        "port"    => port.to_s,
        "timeout" => "1",
      })
      elapsed = Time.instant - started

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Failed to get cert from 127.0.0.1:#{port}, error: timed out")
      # The module applies `timeout` as setdefaulttimeout(), so the connect has
      # to give up on that deadline - not on the kernel's own SYN retries.
      (elapsed < 8.seconds).must_equal(true)
    end
  end

  it "applies the same timeout to the proxy hop" do
    with_unanswering_port do |port|
      started = Time.instant
      result = PluginSpecHelper.run("get_certificate", {
        "host"       => "example.com",
        "port"       => "443",
        "proxy_host" => "127.0.0.1",
        "proxy_port" => port.to_s,
        "timeout"    => "1",
      })
      elapsed = Time.instant - started

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "Failed to get cert via proxy 127.0.0.1:#{port} from example.com:443, error: timed out")
      (elapsed < 8.seconds).must_equal(true)
    end
  end

  # set_ciphers fires after the connect, so a listening socket is enough to
  # reach the module's own SSLError text: Python formats the exception's args
  # tuple into fail_json's `error:` tail.
  it "reports a cipher list OpenSSL cannot resolve the way ssl.set_ciphers does" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port

    begin
      result = PluginSpecHelper.run("get_certificate", {
        "host"    => "127.0.0.1",
        "port"    => port.to_s,
        "ciphers" => "NOT-A-CIPHER",
      })
    ensure
      server.close
    end

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal(
      "Failed to get cert from 127.0.0.1:#{port}, error: ('No cipher can be selected.',)")
  end

  # tls_ctx_options entries resolve through getattr(ssl, name) and must be
  # integers (ssl's own IntFlag/IntEnum members included); an unknown name
  # fails the module after the connect.
  it "reports a tls_ctx_options name ssl does not expose as an int" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port

    begin
      result = PluginSpecHelper.run("get_certificate", {
        "host"            => "127.0.0.1",
        "port"            => port.to_s,
        "tls_ctx_options" => "OP_NOT_A_REAL_OPTION",
      })
    ensure
      server.close
    end

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to determine the numeric value for OP_NOT_A_REAL_OPTION")
  end
end
