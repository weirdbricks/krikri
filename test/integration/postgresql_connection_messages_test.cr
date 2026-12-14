require "../minitest_helper"
require "socket"

# CONNECTION-FAILURE message parity for the community.postgresql.*
# plugins, against a throwaway PostgreSQL at 127.0.0.1:35433 (pended
# when nothing is listening there; the refused-port cases need no
# server at all and always run).
#
# Real (ansible-core 2.19.11 + community.postgresql 4.2.0) does not
# word a failed connect itself: the Ansible module's
# connect_to_db() fails with
#   module.fail_json(msg="unable to connect to database: %s" % conn_err)
# where conn_err is libpq's own connection-error text, so that is
# exactly what each string below is - live-verified against real for
# every case:
#
# - refused TCP port:
#   unable to connect to database: connection to server at "127.0.0.1",
#   port 59999 failed: Connection refused\n\tIs the server running on
#   that host and accepting TCP/IP connections?\n
# - missing Unix socket directory:
#   unable to connect to database: connection to server on socket
#   "/nonexistent/sockdir/.s.PGSQL.5432" failed: No such file or
#   directory\n\tIs the server running locally and accepting
#   connections on that socket?\n
# - wrong password (the server answered, so the text is its own
#   ErrorResponse and NO hint line follows):
#   unable to connect to database: connection to server at "127.0.0.1",
#   port 35433 failed: FATAL:  password authentication failed for user
#   "postgres"\n
# - nonexistent database:
#   unable to connect to database: connection to server at "127.0.0.1",
#   port 35433 failed: FATAL:  database "nosuchdb" does not exist\n
#
# Registered shape is Ansible's plain fail_json(msg=...) one:
# {failed, msg, changed, exception} - krikri emits no deprecations key
# for these (no alias param is set in any of these cases).
#
# Deliberate limit: the unresolvable-host wording is libpq's DNS text
# for whichever getaddrinfo code the connection actually failed with
# ("Name or service not known" for EAI_NONAME, "Temporary failure in
# name resolution" for EAI_AGAIN, etc. - re-derived through a direct
# LibC.getaddrinfo call, since Crystal's Socket::Addrinfo::Error
# carries no gai code). Likewise the strerror strings above are
# libc's, so a non-glibc host prints this host's own translations.
private def pg2_reachable? : Bool
  PluginSpecHelper.postgres_server_at?("127.0.0.1", 35433)
end

private CONN_LOGIN = {
  "login_host"     => "127.0.0.1",
  "login_user"     => "postgres",
  "login_password" => "krikri",
}

private REFUSED_MSG = "unable to connect to database: connection to server at \"127.0.0.1\", port 59999 failed: Connection refused\n" \
                      "\tIs the server running on that host and accepting TCP/IP connections?\n"

private def assert_conn_failure(result : JSON::Any, msg : String, with_db_alias : Bool = false, with_db_warning : Bool = false)
  expected = ["failed", "msg", "changed", "exception"]
  expected << "warnings" if with_db_warning
  expected << "deprecations" if with_db_alias
  # The controller strips the `_ansible_*` engine markers before
  # register (see TaskExecutor#register_result), so compare the
  # registered shape, not the plugin's own wire keys.
  result.as_h.keys.reject { |key| key.starts_with?("_ansible_") }.must_equal(expected)
  result["failed"].as_bool.must_equal(true)
  result["msg"].as_s.must_equal(msg)
  result["changed"].as_bool.must_equal(false)
end

describe "community.postgresql.* connection-failure messages (127.0.0.1:35433)" do
  # Shared external DB state (a fixed login/database name) and the
  # closed-port probe: never run in parallel with sibling workers
  # (see test/minitest_helper.cr).
  serial!

  it "postgresql_query refused port reports libpq's connection-refused text" do
    result = PluginSpecHelper.run("postgresql_query",
      CONN_LOGIN.merge({"login_port" => "59999", "query" => "SELECT 1"}))
    assert_conn_failure(result, REFUSED_MSG, with_db_warning: true)
  end

  it "postgresql_db refused port reports libpq's connection-refused text" do
    result = PluginSpecHelper.run("postgresql_db",
      CONN_LOGIN.merge({"login_port" => "59999", "name" => "connfail_db", "state" => "present"}))
    assert_conn_failure(result, REFUSED_MSG)
  end

  it "postgresql_user refused port reports libpq's connection-refused text" do
    result = PluginSpecHelper.run("postgresql_user",
      CONN_LOGIN.merge({"login_port" => "59999", "name" => "connfail_user"}))
    assert_conn_failure(result, REFUSED_MSG)
  end

  it "postgresql_privs refused port reports libpq's connection-refused text" do
    # `db:` is set here (it names the database to grant on), so this
    # result ALSO carries the trailing deprecated-alias `deprecations`
    # entry - real registers both, in that order (live-verified).
    result = PluginSpecHelper.run("postgresql_privs",
      CONN_LOGIN.merge({"login_port" => "59999", "db" => "postgres", "privs" => "SELECT", "objs" => "TABLE", "role" => "connfail_role"}))
    assert_conn_failure(result, REFUSED_MSG, with_db_alias: true)
  end

  it "postgresql_query missing unix socket directory reports libpq's socket text" do
    result = PluginSpecHelper.run("postgresql_query",
      {"login_unix_socket" => "/nonexistent/sockdir", "login_user" => "postgres", "query" => "SELECT 1"})
    assert_conn_failure(result,
      "unable to connect to database: connection to server on socket \"/nonexistent/sockdir/.s.PGSQL.5432\" failed: No such file or directory\n" \
      "\tIs the server running locally and accepting connections on that socket?\n", with_db_warning: true)
  end

  it "postgresql_query wrong password reports the server's own FATAL text" do
    skip "no PostgreSQL server at 127.0.0.1:35433" unless pg2_reachable?
    result = PluginSpecHelper.run("postgresql_query",
      CONN_LOGIN.merge({"login_port" => "35433", "login_password" => "wrongpw", "query" => "SELECT 1"}))
    # No login_db given: Ansible's postgresql_query also warns about the default database.
    assert_conn_failure(result,
      "unable to connect to database: connection to server at \"127.0.0.1\", port 35433 failed: FATAL:  password authentication failed for user \"postgres\"\n",
      with_db_warning: true)
  end

  it "postgresql_query nonexistent database reports the server's own FATAL text" do
    skip "no PostgreSQL server at 127.0.0.1:35433" unless pg2_reachable?
    result = PluginSpecHelper.run("postgresql_query",
      CONN_LOGIN.merge({"login_port" => "35433", "login_db" => "nosuchdb", "query" => "SELECT 1"}))
    assert_conn_failure(result,
      "unable to connect to database: connection to server at \"127.0.0.1\", port 35433 failed: FATAL:  database \"nosuchdb\" does not exist\n")
  end

  # The option-parse failure is host independent (no socket is ever
  # touched), so both shapes run against no server at all. Pinned real
  # 2.21.6 + community.postgresql 4.2.0 registers the libpq wording with
  # NO `warnings` key - its default-database warning stays on stderr
  # only, unlike the 2.19.11 behavior the refused-port tests above pin
  # (that gap is pre-existing and outside this fix) - so these assert the
  # failure shape without the strict key-list helper.
  def self.assert_port_option_failure(result : JSON::Any, digits : String? = nil)
    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    if digits
      result["msg"].as_s.must_equal("unable to connect to database: invalid port number: \"#{digits}\"\n")
    else
      result["msg"].as_s.must_equal(
        "unable to connect to database: invalid integer value \"999999999999999999999999\" for connection option \"port\"\n")
    end
  end

  it "postgresql_query huge login_port reports libpq's option-parse error" do
    result = PluginSpecHelper.run("postgresql_query",
      {"login_host" => "127.0.0.1", "login_port" => "999999999999999999999999", "query" => "SELECT 1"})
    self.class.assert_port_option_failure(result)
  end

  it "postgresql_query port 0 and -1 report libpq's range wording" do
    # PQconnectPoll's range check (1..65535) refuses 0 and negatives
    # for every host type, before any socket exists (issue #1982).
    # Live-verified against ansible-core 2.21.6 + community.postgresql
    # 4.2.0: "invalid port number: \"0\"\n" / "\"-1\"\n", no host
    # prefix, no warnings key.
    result = PluginSpecHelper.run("postgresql_query",
      {"login_host" => "127.0.0.1", "login_port" => "0", "query" => "SELECT 1"})
    self.class.assert_port_option_failure(result, "0")
    result = PluginSpecHelper.run("postgresql_query",
      {"login_host" => "127.0.0.1", "login_port" => "-1", "query" => "SELECT 1"})
    self.class.assert_port_option_failure(result, "-1")
  end

  it "postgresql_query out-of-range port on a unix socket path reports the range wording" do
    # The range check sits before the host-type switch, so the socket
    # path refuses 65536 too instead of wording a socket-path miss
    # (issue #1982).
    result = PluginSpecHelper.run("postgresql_query",
      {"login_unix_socket" => "/nonexistent/sockdir", "login_port" => "65536", "query" => "SELECT 1"})
    self.class.assert_port_option_failure(result, "65536")
  end

  it "postgresql_query huge login_port without login_host fails the same way" do
    # The reported bug's actual shape: no login_host means krikri's
    # default Unix-socket path, and libpq's option parse runs before
    # TCP-vs-socket is decided, so the wording is identical there too
    # (issue #1981).
    result = PluginSpecHelper.run("postgresql_query",
      {"login_port" => "999999999999999999999999", "query" => "SELECT 1"})
    self.class.assert_port_option_failure(result)
  end
end

# ACCEPT-THEN-CLOSE / ACCEPT-THEN-RST parity, against a bounded python
# listener (spawned per test, killed in ensure) that accepts a TCP
# connection and immediately drops it - the shape libpq words with
# "server closed the connection unexpectedly\n\tThis probably means the
# server terminated abnormally\n\tbefore or while processing the
# request.\n" (no "Is the server running..." hint line, identical for a
# clean close and an SO_LINGER-0 RST). Live-verified against real
# ansible-core 2.19.11 + community.postgresql 4.2.0:
#
#   fatal: [localhost]: FAILED! => {"changed": false, "msg": "unable to
#   connect to database: connection to server at \"127.0.0.1\", port
#   15987 failed: server closed the connection unexpectedly\n\tThis
#   probably means the server terminated abnormally\n\tbefore or while
#   processing the request.\n"}
#
# The old krikri text flapped on the raw exception message here ("read
# (#<TCPSocket:0x...>): Connection reset by peer\n\tIs the server
# running on that host and accepting TCP/IP connections?\n").
private CLOSE_LISTENER = <<-PYTHON
  import socket, struct, sys
  s = socket.socket()
  s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
  s.bind(("127.0.0.1", 0))
  s.listen(16)
  mode = sys.argv[1]
  with open(sys.argv[2], "w") as f:
      f.write(str(s.getsockname()[1]))
  while True:
      c, _ = s.accept()
      if mode == "rst":
          # Give the client's connect() time to return before the RST
          # lands: an RST processed by the client while it is still
          # inside connect() fails the CONNECT (strerror wording) instead
          # of the post-connect read (server-closed wording) - a
          # scheduling race, not the behavior this spec pins. libpq only
          # words the post-connect break once connect() has returned.
          import time
          time.sleep(0.5)
          c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
      c.close()
  PYTHON

private def with_close_listener(mode : String, & : String ->)
  script = PluginSpecHelper.tmp_path("close_on_accept.py")
  portfile = PluginSpecHelper.tmp_path("listener_port")
  File.write(script, CLOSE_LISTENER)
  process = Process.new("python3", [script, mode, portfile],
    input: Process::Redirect::Close, output: Process::Redirect::Close, error: Process::Redirect::Close)
  port : String? = nil
  100.times do
    port = File.read(portfile) if File.exists?(portfile)
    break if port
    sleep 0.1.seconds
  end
  raise "python close listener never reported its port" unless port
  begin
    yield port.not_nil!
  ensure
    begin
      process.signal(Signal::KILL) unless process.terminated?
    rescue
    end
    process.wait
  end
end

describe "community.postgresql.* connection-failure messages (accept-then-close listener)" do
  serial!

  it "postgresql_query behind an accept-then-close listener reports libpq's server-closed text" do
    with_close_listener("close") do |port|
      result = PluginSpecHelper.run("postgresql_query",
        CONN_LOGIN.merge({"login_port" => port, "query" => "SELECT 1"}))
      assert_conn_failure(result,
        "unable to connect to database: connection to server at \"127.0.0.1\", port #{port} failed: " \
        "server closed the connection unexpectedly\n" \
        "\tThis probably means the server terminated abnormally\n" \
        "\tbefore or while processing the request.\n", with_db_warning: true)
    end
  end

  it "postgresql_query behind an accept-then-RST listener reports the same server-closed text" do
    with_close_listener("rst") do |port|
      result = PluginSpecHelper.run("postgresql_query",
        CONN_LOGIN.merge({"login_port" => port, "query" => "SELECT 1"}))
      assert_conn_failure(result,
        "unable to connect to database: connection to server at \"127.0.0.1\", port #{port} failed: " \
        "server closed the connection unexpectedly\n" \
        "\tThis probably means the server terminated abnormally\n" \
        "\tbefore or while processing the request.\n", with_db_warning: true)
    end
  end

  it "postgresql_query in an unroutable netns reports ENETUNREACH's strerror text" do
    # `unshare -rn` (loopback down): real reports
    # "connection to server at \"127.0.0.1\", port N failed: Network is
    # unreachable\n\tIs the server running on that host and accepting
    # TCP/IP connections?\n" - live-verified. krikri used to collapse
    # this into "Connection refused" because the old code hardcoded
    # that text for every Socket::ConnectError; the errno is now
    # re-derived with a direct probe connect at error-report time.
    skip "no `unshare` on this host" unless Process.find_executable("unshare")
    # Creating the namespace needs CAP_SYS_ADMIN (or user namespaces
    # enabled): a plain job container (a GitHub Actions container job,
    # for one) fails `unshare -rn` with EPERM before the plugin ever
    # runs, which would otherwise surface here as an empty plugin
    # output. Probe the capability exactly the way this test uses it.
    unless Process.run("unshare", ["-rn", "/bin/true"],
             output: Process::Redirect::Close, error: Process::Redirect::Close).success?
      skip "cannot create a network namespace here (unshare -rn denied)"
    end
    binary = File.join(PluginSpecHelper::PLUGINS_DIR, "postgresql_query")
    config = {
      "host"   => {"name" => "localhost", "user" => ENV["USER"]? || "root", "port" => 22},
      "params" => CONN_LOGIN.merge({"login_port" => "59999", "query" => "SELECT 1"}),
      "vars"   => {} of String => String,
    }
    output = IO::Memory.new
    errors = IO::Memory.new
    process = Process.new("unshare", ["-rn", binary],
      input: Process::Redirect::Pipe, output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
    # Drain BOTH pipes to EOF BEFORE #wait: #wait closes the process's
    # pipes, so a drain fiber still reading dies on "Closed stream" (see
    # test/minitest_helper.cr). stderr is drained rather than inherited so
    # a spawn/exec failure below can be reported with its own text.
    out_drained = Channel(Exception?).new(1)
    err_drained = Channel(Exception?).new(1)
    spawn do
      IO.copy(process.output, output)
      out_drained.send(nil)
    rescue ex
      out_drained.send(ex)
    end
    spawn do
      IO.copy(process.error, errors)
      err_drained.send(nil)
    rescue ex
      err_drained.send(ex)
    end
    begin
      process.input.print(config.to_json)
      process.input.close
    rescue IO::Error
      # The child died without reading its config (spawn/exec failure);
      # the exit status and stderr checks below say why.
    end
    out_error = out_drained.receive
    err_error = err_drained.receive
    status = process.wait
    raise out_error if out_error
    raise err_error if err_error
    stdout = output.to_s
    stderr = errors.to_s
    # `unshare -rn` can fail to spawn/exec the plugin under load (the
    # capability probe above passed, then the child was killed or its exec
    # was refused): it then exits nonzero with no JSON on stdout, and
    # parsing that reported `JSON::ParseException: unexpected token
    # '<EOF>'` instead of the actual failure (issue #2846). Report the
    # status and stderr as such; a child that DID run still has to match
    # the ENETUNREACH text below.
    unless status.success?
      reason = status.exit_code?.try { |code| "exit #{code}" } || status.exit_reason.to_s
      flunk "unshare -rn #{binary} did not run (#{reason}): stderr=#{stderr.inspect} stdout=#{stdout.inspect}"
    end
    stderr.must_be_empty("the plugin writes nothing to stderr on a connection failure")
    flunk "unshare -rn #{binary} exited 0 but produced no plugin result" if stdout.empty?
    result = JSON.parse(stdout)
    assert_conn_failure(result,
      "unable to connect to database: connection to server at \"127.0.0.1\", port 59999 failed: Network is unreachable\n" \
      "\tIs the server running on that host and accepting TCP/IP connections?\n", with_db_warning: true)
  end
end

# DEPRECATED-ALIAS deprecations for the same four modules. Real
# (ansible-core 2.19.11 + community.postgresql 4.2.0) still ACCEPTS the
# shared connection spec's deprecated aliases and warns about each one
# the task used: a [DEPRECATION WARNING] line on stderr, plus a
# `deprecations` entry appended LAST in the registered result. Every
# alias text below is live-verified against real:
#
#   Alias '<name>' is deprecated. See the module docs for more
#   information. This feature will be removed from collection
#   'community.postgresql' version 5.0.0.        <- console line
#
#   {"msg": "Alias '<name>' is deprecated. See the module docs for more
#    information", "collection_name": "community.postgresql",
#    "version": "5.0.0", "deprecator": {"resolved_name":
#    "community.postgresql", "type": null}}       <- registered entry
#
# The version is the collection release that will DROP the alias, not
# the installed one, so it is hard-coded (see
# PluginHelpers::PostgresqlDeprecations).
#
# The probes here all aim at a closed port: real collects the
# deprecation before the module body connects, so a failed connection
# still registers it - no server needed.
private def dep_entry(name : String) : JSON::Any
  JSON.parse({
    "msg":             "Alias '#{name}' is deprecated. See the module docs for more information",
    "collection_name": "community.postgresql",
    "version":         "5.0.0",
    "deprecator":      {"resolved_name": "community.postgresql", "type": nil},
  }.to_json)
end

private def dep_line(name : String) : String
  "Alias '#{name}' is deprecated. See the module docs for more information. " \
  "This feature will be removed from collection 'community.postgresql' version 5.0.0."
end

describe "community.postgresql.* deprecated-alias deprecations" do
  # A closed port is probed by every test here; serial for parity with
  # the sibling workers rule (see test/minitest_helper.cr).
  serial!

  it "postgresql_user registers host and port alias deprecations in spec order" do
    result = PluginSpecHelper.run("postgresql_user",
      CONN_LOGIN.merge({"login_port" => "59999", "host" => "127.0.0.1", "port" => "59999", "name" => "depr_user"}))
    result.as_h.keys.last.must_equal("deprecations")
    result["deprecations"].as_a.must_equal([dep_entry("host"), dep_entry("port")])
    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([dep_line("host"), dep_line("port")])
  end

  it "postgresql_query registers the db alias deprecation last" do
    result = PluginSpecHelper.run("postgresql_query",
      CONN_LOGIN.merge({"login_port" => "59999", "db" => "postgres", "query" => "SELECT 1"}))
    result.as_h.keys.last.must_equal("deprecations")
    result["deprecations"].as_a.must_equal([dep_entry("db")])
    result["_ansible_core_deprecations"].as_a.map(&.as_s).must_equal([dep_line("db")])
  end

  it "postgresql_db registers host and port alias deprecations and not its own db param" do
    result = PluginSpecHelper.run("postgresql_db",
      CONN_LOGIN.merge({"login_port" => "59999", "host" => "127.0.0.1", "port" => "59999", "name" => "depr_db", "state" => "present"}))
    result.as_h.keys.last.must_equal("deprecations")
    result["deprecations"].as_a.must_equal([dep_entry("host"), dep_entry("port")])
  end

  it "postgresql_privs registers login, host, unix_socket, port and db alias deprecations in spec order" do
    result = PluginSpecHelper.run("postgresql_privs",
      CONN_LOGIN.merge({"login_port" => "59999", "db" => "postgres", "privs" => "SELECT", "objs" => "TABLE",
                        "role" => "depr_role", "login" => "postgres", "host" => "127.0.0.1",
                        "port" => "59999", "unix_socket" => "/var/run/postgresql"}))
    result.as_h.keys.last.must_equal("deprecations")
    result["deprecations"].as_a.must_equal(
      [dep_entry("login"), dep_entry("host"), dep_entry("unix_socket"), dep_entry("port"), dep_entry("db")])
  end

  it "postgresql_query registers no deprecations when no alias is used" do
    result = PluginSpecHelper.run("postgresql_query",
      CONN_LOGIN.merge({"login_port" => "59999", "query" => "SELECT 1"}))
    result.as_h.keys.wont_include("deprecations")
    result.as_h.keys.wont_include("_ansible_core_deprecations")
  end
end
