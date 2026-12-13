require "../minitest_helper"
require "socket"

describe "wait_for plugin" do
  it "fails clearly when both path and port are given" do
    result = PluginSpecHelper.run("wait_for", {"port" => "80", "path" => "/etc/hostname"})
    result["failed"].as_bool.must_equal(true)
  end

  it "is skipped under check_mode, matching Ansible's own skip text" do
    result = PluginSpecHelper.run("wait_for", {"timeout" => "1", "_ansible_check_mode" => "true"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["skipped"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("remote module (wait_for) does not support check mode")
  end

  it "times out waiting for a closed port, with host:port in the message" do
    result = PluginSpecHelper.run("wait_for", {"port" => "1", "host" => "127.0.0.1", "timeout" => "1", "connect_timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for 127.0.0.1:1")
  end

  it "honors a custom msg: on timeout" do
    result = PluginSpecHelper.run("wait_for", {"port" => "1", "timeout" => "1", "msg" => "custom timeout message"})
    result["msg"].as_s.must_equal("custom timeout message")
  end

  it "spends the delay inside the timeout budget, failing at elapsed=timeout" do
    result = PluginSpecHelper.run("wait_for", {"port" => "1", "host" => "127.0.0.1", "delay" => "1", "timeout" => "2", "connect_timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["elapsed"].as_i.must_equal(2)
  end

  it "succeeds immediately when an open port is already listening" do
    server = TCPServer.new("127.0.0.1", 0)
    result = PluginSpecHelper.run("wait_for", {"port" => server.local_address.port.to_s, "host" => "127.0.0.1", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    server.try(&.close)
  end

  it "succeeds immediately when state: stopped and the port is already closed" do
    result = PluginSpecHelper.run("wait_for", {"port" => "1", "state" => "stopped", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "succeeds immediately when a path already exists" do
    path = File.tempname("wait-for-spec")
    File.write(path, "x")

    result = PluginSpecHelper.run("wait_for", {"path" => path, "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["path"].as_s.must_equal(path)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "times out waiting for a missing path, with the file path in the message" do
    result = PluginSpecHelper.run("wait_for", {"path" => "/nonexistent/wait-for-spec-path", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for file /nonexistent/wait-for-spec-path")
  end

  it "succeeds immediately when state: absent and the path is already missing" do
    result = PluginSpecHelper.run("wait_for", {"path" => "/nonexistent/wait-for-spec-path", "state" => "absent", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "matches search_regex against an existing file's content" do
    path = File.tempname("wait-for-spec")
    File.write(path, "some log line\nneedle here\nmore text\n")

    result = PluginSpecHelper.run("wait_for", {"path" => path, "search_regex" => "needle", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "matches search_regex against a file whose content is not valid UTF-8" do
    # wait_for.py matches the file's raw bytes (mmap, or read() on the
    # fallback) against a bytes-compiled pattern, so a binary file holding
    # the search string still succeeds - ansible-verified against this exact
    # shape. Decoding it as UTF-8 first raised "Regex match error: UTF-8
    # error: illegal byte" instead.
    path = PluginSpecHelper.tmp_path("binary-with-needle.bin")
    File.write(path, Bytes[0x00, 0xfe, 0xff, 0x80, 0x6e, 0x65, 0x65, 0x64, 0x6c, 0x65, 0xff])

    result = PluginSpecHelper.run("wait_for", {"path" => path, "search_regex" => "needle", "timeout" => "3"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["match_groups"].as_a.must_equal([] of JSON::Any)
  end

  it "times out with a search-string message when search_regex never matches" do
    path = File.tempname("wait-for-spec")
    File.write(path, "no match in here\n")

    result = PluginSpecHelper.run("wait_for", {"path" => path, "search_regex" => "needle", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for search string needle in #{path}")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  describe "search_regex against an open socket (not just a file)" do
    # Real bug found via a proactive scope-cut audit: search_regex was
    # only ever matched against a file's content, never against data
    # read from an open port - the Ansible module's own
    # source connects, then reads (accumulating bytes) until the regex
    # matches, the connection closes, or the overall timeout passes.
    it "succeeds once the server sends data matching the regex" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.local_address.port
      spawn do
        client = server.accept
        client.puts "starting up..."
        sleep 50.milliseconds
        client.puts "server ready OpenSSH_9.0"
        client.flush
      end

      result = PluginSpecHelper.run("wait_for", {
        "port" => port.to_s, "host" => "127.0.0.1", "search_regex" => "OpenSSH", "timeout" => "5",
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    ensure
      server.try(&.close)
    end

    it "times out with Ansible's own search-string message when the regex never appears" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.local_address.port
      spawn do
        client = server.accept
        client.puts "nothing relevant here"
        client.flush
      end

      result = PluginSpecHelper.run("wait_for", {
        "port" => port.to_s, "host" => "127.0.0.1", "search_regex" => "NEVER_APPEARS_XYZ", "timeout" => "1",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Timeout when waiting for search string NEVER_APPEARS_XYZ in 127.0.0.1:#{port}")
    ensure
      server.try(&.close)
    end
  end

  it "never reports changed" do
    result = PluginSpecHelper.run("wait_for", {"timeout" => "0"})
    # Ansible's wait_for wire carries no changed at all (exit_json passes
    # none; the task executor backfills failed, changed onto the
    # registered result).
    result["changed"]?.must_equal(nil)
  end

  it "crashes the way ansible does when state: drained is given without a port:" do
    # wait_for.py does not validate this: TCPConnectionInfo formats the port
    # with "%0.4X" % int(port), so int(None) raises TypeError and
    # AnsibleModule's top-level handler reports it as a module crash
    # (live-verified against ansible-playbook 2.21.6).
    result = PluginSpecHelper.run("wait_for", {"state" => "drained", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Task failed: Module failed: int() argument must be a string, a bytes-like object or a real number, not 'NoneType'")
  end

  it "fails clearly when exclude_hosts: is given without state: drained" do
    result = PluginSpecHelper.run("wait_for", {"port" => "80", "exclude_hosts" => "10.0.0.1", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("exclude_hosts should only be with state=drained")
  end

  it "resolves host: for state: drained, IPv6 included" do
    # Ansible's TCPConnectionInfo resolves host: with getaddrinfo (and pairs
    # every v4 result with its IPv4-mapped IPv6 form), so an IPv6 literal and
    # a hostname are both valid - and an unusable name is an uncaught
    # socket.gaierror, a module crash carrying the resolver's own strerror.
    server = TCPServer.new("::1", 0)
    port = server.local_address.port
    client = TCPSocket.new("::1", port)
    accepted = server.accept

    result = PluginSpecHelper.run("wait_for", {"port" => port.to_s, "state" => "drained", "host" => "::1", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for ::1:#{port} to drain")

    bogus = PluginSpecHelper.run("wait_for", {"port" => "1", "state" => "drained", "host" => "no.such.host.invalid", "timeout" => "1"})
    bogus["failed"].as_bool.must_equal(true)
    bogus["msg"].as_s.must_equal("Task failed: Module failed: [Errno -2] Name or service not known")
  ensure
    client.try(&.close)
    accepted.try(&.close)
    server.try(&.close)
  end

  it "succeeds immediately with state: drained on a port nothing is connected to" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    server.close # closed immediately - never actually accepted a connection

    result = PluginSpecHelper.run("wait_for", {"port" => port.to_s, "state" => "drained", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  end

  it "times out with state: drained while a real ESTABLISHED connection is still open on that port" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    client = TCPSocket.new("127.0.0.1", port)
    accepted = server.accept

    result = PluginSpecHelper.run("wait_for", {"port" => port.to_s, "state" => "drained", "timeout" => "1", "sleep" => "1"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for 127.0.0.1:#{port} to drain")
  ensure
    client.try(&.close)
    accepted.try(&.close)
    server.try(&.close)
  end

  it "reports drained once active_connection_states: is scoped away from the connection's actual state" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    client = TCPSocket.new("127.0.0.1", port)
    accepted = server.accept

    # The real connection is ESTABLISHED, not SYN_SENT - scoping
    # active_connection_states: to a state that can never match proves
    # the parameter is actually threaded through, not just accepted and
    # ignored.
    result = PluginSpecHelper.run("wait_for", {
      "port" => port.to_s, "state" => "drained", "active_connection_states" => "SYN_SENT", "timeout" => "3",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    client.try(&.close)
    accepted.try(&.close)
    server.try(&.close)
  end

  # The stop/absent loop is a different loop from started/present, with its
  # own wording and its own semantics (issue #2646): it reports the condition
  # that never stopped holding, in Ansible's words, and never mentions a
  # search_regex: it does not look at.
  it "reports ansible's stop wording while the port stays open" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port

    result = PluginSpecHelper.run("wait_for", {"port" => port.to_s, "host" => "127.0.0.1", "state" => "stopped", "timeout" => "1"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for 127.0.0.1:#{port} to stop.")
  ensure
    server.try(&.close)
  end

  it "reports ansible's absent wording while the path stays" do
    path = File.tempname("wait-for-spec")
    File.write(path, "x")

    result = PluginSpecHelper.run("wait_for", {"path" => path, "state" => "absent", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for #{path} to be absent.")

    # ...including when a pattern is also given: the absent loop ignores it,
    # so the message cannot be the search-string one.
    with_pattern = PluginSpecHelper.run("wait_for", {"path" => path, "state" => "absent", "search_regex" => "x", "timeout" => "1"})
    with_pattern["failed"].as_bool.must_equal(true)
    with_pattern["msg"].as_s.must_equal("Timeout when waiting for #{path} to be absent.")
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "satisfies state: absent with a search_regex on a path that is already gone" do
    result = PluginSpecHelper.run("wait_for", {"path" => "/nonexistent/wait-for-spec-path", "state" => "absent", "search_regex" => "x", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["state"].as_s.must_equal("absent")
  end

  # Ansible checks its deadline BEFORE the first probe (`while now < end`), so
  # timeout: 0 reports the timeout instead of succeeding on a condition that
  # already holds.
  it "never probes with timeout: 0" do
    path = File.tempname("wait-for-spec")
    File.write(path, "x")

    result = PluginSpecHelper.run("wait_for", {"path" => path, "timeout" => "0"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for file #{path}")
    result["elapsed"].as_i.must_equal(0)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "rejects an unusable search_regex the way python's re does, before waiting" do
    result = PluginSpecHelper.run("wait_for", {"path" => "/nonexistent/wait-for-spec-path", "search_regex" => "[", "timeout" => "5"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Invalid regular expression: unterminated character set at position 0")
    # fail_json(msg=...) without elapsed: the pattern is compiled before the
    # module starts its clock.
    result["elapsed"]?.must_equal(nil)
  end

  it "fails an unstattable path with the OS's own strerror" do
    path = File.tempname("wait-for-spec")
    File.write(path, "x")

    result = PluginSpecHelper.run("wait_for", {"path" => "#{path}/child", "timeout" => "5"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Failed to stat #{path}/child, Not a directory")
    result["elapsed"].as_i.must_equal(0)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "keeps polling a path it cannot read instead of erroring" do
    dir = PluginSpecHelper.tmp_path("wait-for-spec-dir")
    Dir.mkdir_p(dir)

    result = PluginSpecHelper.run("wait_for", {"path" => dir, "search_regex" => "x", "timeout" => "1"})
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Timeout when waiting for search string x in #{dir}")
  ensure
    Dir.delete(dir) if dir && Dir.exists?(dir)
  end

  it "reports python's match groups and named groupdict" do
    path = File.tempname("wait-for-spec")
    File.write(path, "optional\n")

    optional = PluginSpecHelper.run("wait_for", {"path" => path, "search_regex" => "(?P<word>optional)(?P<suffix>-missing)?", "timeout" => "5"})
    optional["match_groups"].as_a.map { |group| group.raw }.must_equal(["optional", nil])
    optional["match_groupdict"].as_h["word"].as_s.must_equal("optional")
    optional["match_groupdict"].as_h["suffix"].raw.must_equal(nil)
  ensure
    File.delete(path) if path && File.exists?(path)
  end

  it "reports no match groups for a socket hit" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    # The plugin opens its OWN connection, so every accept has to answer:
    # write the line and hold the socket open for the reader.
    spawn do
      loop do
        conn = server.accept
        conn << "user=alice\n"
        conn.flush
      rescue
        break
      end
    end

    result = PluginSpecHelper.run("wait_for", {"port" => port.to_s, "search_regex" => "user=(?P<who>\\w+)", "timeout" => "5"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    # wait_for.py's socket branch only records `matched`; match_groups and
    # match_groupdict are filled by the FILE branch alone.
    result["match_groups"].as_a.must_equal([] of JSON::Any)
    result["match_groupdict"].as_h.must_equal({} of String => JSON::Any)
  ensure
    server.try(&.close)
  end

  it "accepts an empty active_connection_states list" do
    result = PluginSpecHelper.run("wait_for", {"port" => "1", "host" => "127.0.0.1", "state" => "drained", "active_connection_states" => "[]", "timeout" => "3"})
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["state"].as_s.must_equal("drained")
  end
end
