require "../minitest_helper"
require "file_utils"
require "../../src/krikri/plugin_helpers/mysql_connection"

# Two interpreter fallback candidates at once, the shape the benchmark
# goldens have: discovery picks the first, and the second stands in for
# the next candidate up Ansible's INTERPRETER_FALLBACK list. Each shim
# answers the two driver-probe imports with the requested outcome.
private def with_mysql_driver_gate_shim(first_imports : Bool, second_imports : Bool, &) : Nil
  dir = PluginSpecHelper.tmp_path("mysql-driver-gate-shim")
  FileUtils.rm_rf(dir)
  FileUtils.mkdir_p(dir)

  [{Krikri::INTERPRETER_FALLBACK[0], first_imports},
   {Krikri::INTERPRETER_FALLBACK[1], second_imports}].each do |name, imports|
    interpreter = File.join(dir, name)
    File.write(interpreter, <<-SHIM)
      #!/bin/sh
      case "$*" in
        *"import pymysql"*|*"import MySQLdb"*)
          exit #{imports ? 0 : 1} ;;
        *) exit 0 ;;
      esac
      SHIM
    File.chmod(interpreter, 0o755)
  end

  original_path = ENV["PATH"]?
  ENV["PATH"] = "#{dir}:#{original_path}"
  begin
    yield dir
  ensure
    ENV["PATH"] = original_path if original_path
    FileUtils.rm_rf(dir)
  end
end

describe Krikri::PluginHelpers::MysqlConnection do
  # Mutates process-global ENV["PATH"]: non-serial tests read PATH for
  # interpreter discovery, so serial! (serial-vs-serial only) is not enough.
  exclusive!

  describe ".add_mariadb_warning" do
    it "adds the ansible.mysql MariaDB warning once for a MariaDB version string" do
      result = Krikri::PluginResult.new(changed: false, failed: false)
      Krikri::PluginHelpers::MysqlConnection.add_mariadb_warning(result, "10.11.6-MariaDB-0ubuntu0.24.04.1")
      Krikri::PluginHelpers::MysqlConnection.add_mariadb_warning(result, "10.11.6-MariaDB")
      result.extra["warnings"].as_a.map(&.as_s).must_equal([Krikri::PluginHelpers::MysqlConnection::MARIADB_WARNING])
    end

    it "leaves a plain MySQL version string without warnings" do
      result = Krikri::PluginResult.new(changed: false, failed: false)
      Krikri::PluginHelpers::MysqlConnection.add_mariadb_warning(result, "8.4.0")
      result.extra.has_key?("warnings").must_equal(false)
    end
  end

  describe ".connector_package_dirs" do
    it "expands every PACKAGE_ROOT_GLOBS pattern with the given glob" do
      seen = [] of String
      resolved = Krikri::PluginHelpers::MysqlConnection.connector_package_dirs(glob: ->(pattern : String) {
        seen << pattern
        ["/fake/#{pattern.delete("*")}"]
      })
      seen.must_equal(Krikri::PluginHelpers::MysqlConnection::PACKAGE_ROOT_GLOBS)
      resolved.size.must_equal(Krikri::PluginHelpers::MysqlConnection::PACKAGE_ROOT_GLOBS.size)
    end
  end

  describe ".mysqldb_connector_on_host?" do
    # Upstream's connector gate (module_utils/mysql.py): `import pymysql`
    # first, MySQLdb only when PyMySQL is absent - so the warning fires only
    # in the python3-mysqldb-without-pymysql shape this suite cannot count
    # on any dev host to have; the scratch directories make the layout's
    # contents tangible instead.
    it "detects MySQLdb from MySQLdb alone (the python3-mysqldb shape)" do
      pkg = PluginSpecHelper.tmp_path("mysqldb_only")
      Dir.mkdir_p(File.join(pkg, "MySQLdb"))
      Krikri::PluginHelpers::MysqlConnection.mysqldb_connector_on_host?(package_dirs: [pkg]).must_equal(true)
    end

    it "does not detect MySQLdb with pymysql present (imports pymysql first)" do
      pkg = PluginSpecHelper.tmp_path("mysqldb_pymysql")
      Dir.mkdir_p(File.join(pkg, "MySQLdb"))
      Dir.mkdir_p(File.join(pkg, "pymysql"))
      Krikri::PluginHelpers::MysqlConnection.mysqldb_connector_on_host?(package_dirs: [pkg]).must_equal(false)
    end

    it "does not detect MySQLdb with pymysql alone" do
      pkg = PluginSpecHelper.tmp_path("pymysql_only")
      Dir.mkdir_p(File.join(pkg, "pymysql"))
      Krikri::PluginHelpers::MysqlConnection.mysqldb_connector_on_host?(package_dirs: [pkg]).must_equal(false)
    end

    it "does not detect anything with neither package installed" do
      pkg = PluginSpecHelper.tmp_path("no_connector")
      Dir.mkdir_p(pkg)
      Krikri::PluginHelpers::MysqlConnection.mysqldb_connector_on_host?(package_dirs: [pkg]).must_equal(false)
    end

    it "treats the import as global over every package root" do
      # MySQLdb in one root, pymysql in another: pymysql wins (it would be
      # importable from its sys.path entry).
      mysqldb_pkg = PluginSpecHelper.tmp_path("mysqldb_root")
      pymysql_pkg = PluginSpecHelper.tmp_path("pymysql_root")
      Dir.mkdir_p(File.join(mysqldb_pkg, "MySQLdb"))
      Dir.mkdir_p(File.join(pymysql_pkg, "pymysql"))
      Krikri::PluginHelpers::MysqlConnection.mysqldb_connector_on_host?(package_dirs: [mysqldb_pkg, pymysql_pkg]).must_equal(false)
    end

    it "honors an injected existence check instead of the filesystem" do
      Krikri::PluginHelpers::MysqlConnection
        .mysqldb_connector_on_host?(package_dirs: ["/anywhere"], exists: ->(p : String) { p.ends_with?("MySQLdb") }).must_equal(true)
      Krikri::PluginHelpers::MysqlConnection
        .mysqldb_connector_on_host?(package_dirs: ["/anywhere"], exists: ->(p : String) { p.ends_with?("pymysql") }).must_equal(false)
    end
  end

  describe ".add_mysqldb_connector_warning" do
    it "appends the connector warning when MySQLdb resolves (MySQLdb-only dirs)" do
      pkg = PluginSpecHelper.tmp_path("mysqldb_warn")
      Dir.mkdir_p(File.join(pkg, "MySQLdb"))
      result = Krikri::PluginResult.new(changed: false, failed: false)
      Krikri::PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result, package_dirs: [pkg]).must_equal(result)
      result.extra["warnings"].as_a.map(&.as_s).must_equal(
        [Krikri::PluginHelpers::MysqlConnection::MYSQLDB_CONNECTOR_WARNING])
    end

    it "adds nothing when pymysql is installed or no connector exists" do
      pymysql_pkg = PluginSpecHelper.tmp_path("pymysql_warn")
      Dir.mkdir_p(File.join(pymysql_pkg, "pymysql"))
      empty_pkg = PluginSpecHelper.tmp_path("empty_warn")
      Dir.mkdir_p(empty_pkg)
      {pymysql_pkg, empty_pkg}.each do |pkg|
        result = Krikri::PluginResult.new(changed: false, failed: false)
        Krikri::PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result, package_dirs: [pkg])
        result.extra.has_key?("warnings").must_equal(false)
      end
    end

    it "records the connector warning before the MariaDB one and dedupes repeat appends" do
      # Upstream records module.warn() texts in call order, connector warn
      # (inside mysql_connect) first, the MariaDB one (right after the
      # connect) second - and the list dedupes a second identical warn.
      pkg = PluginSpecHelper.tmp_path("mysqldb_both_warn")
      Dir.mkdir_p(File.join(pkg, "MySQLdb"))
      result = Krikri::PluginResult.new(changed: false, failed: false)
      Krikri::PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result, package_dirs: [pkg])
      Krikri::PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result, package_dirs: [pkg])
      Krikri::PluginHelpers::MysqlConnection.add_mariadb_warning(result, "10.11.6-MariaDB-0ubuntu0.24.04.1")
      result.extra["warnings"].as_a.map(&.as_s).must_equal([
        Krikri::PluginHelpers::MysqlConnection::MYSQLDB_CONNECTOR_WARNING,
        Krikri::PluginHelpers::MysqlConnection::MARIADB_WARNING,
      ])
    end
  end

  describe ".mysql_driver_importable?" do
    # The gate asks an interpreter, not a package-root scan: the import the
    # module payload performs resolves pip user-site and venv layouts a
    # directory scan cannot see. /bin/true and /bin/false stand in for
    # interpreters with and without an importable driver - both run, so
    # the "interpreter cannot execute at all" rescue (which keeps today's
    # carry-on behavior) never muddies the assertion.
    it "reports importable only when the probed interpreter imports a driver" do
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_importable?(interpreter: "/bin/true").must_equal(true)
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_importable?(interpreter: "/bin/false").must_equal(false)
    end

    it "probes the task's pinned ansible_python_interpreter" do
      vars = {"ansible_python_interpreter" => JSON::Any.new("/bin/false")}
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_importable?(vars).must_equal(false)
    end

    it "falls back to the discovery fact when no interpreter is pinned" do
      vars = {"discovered_interpreter_python" => JSON::Any.new("/bin/false")}
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_importable?(vars).must_equal(false)
    end

    it "treats an auto* interpreter directive as unpinned (discovery decides)" do
      # auto* values are discovery directives, not interpreter names (the
      # same treatment pip.cr's candidate list gives them); with discovery
      # overridden by the explicit interpreter:, the directive itself must
      # never be probed as a command.
      vars = {"ansible_python_interpreter" => JSON::Any.new("auto")}
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_importable?(vars, interpreter: "/bin/false").must_equal(false)
    end

    it "treats an unexecutable interpreter as inconclusive, not driver-missing" do
      # Real ansible fails the module run itself when its interpreter does
      # not exist - a different failure this gate does not invent.
      Krikri::PluginHelpers::MysqlConnection
        .mysql_driver_importable?(interpreter: "/krikri-no-such-python").must_equal(true)
    end
  end

  describe ".mysql_driver_missing_result" do
    it "fails with upstream's byte-for-byte mysql_driver_fail_msg when no driver imports" do
      result = Krikri::PluginHelpers::MysqlConnection.mysql_driver_missing_result(interpreter: "/bin/false")
      result.try(&.msg).must_equal(
        "A MySQL module is required: for Python 2.7 either PyMySQL, or " \
        "MySQL-python, or for Python 3.X mysqlclient or PyMySQL. " \
        "Consider setting ansible_python_interpreter to use " \
        "the intended Python version.")
      result.try(&.failed?).must_equal(true)
      result.try(&.changed?).must_equal(false)
    end

    it "returns nil so the module carries on when a driver imports" do
      Krikri::PluginHelpers::MysqlConnection.mysql_driver_missing_result(interpreter: "/bin/true").must_be_nil
    end
  end

  # Issue #1394: the benchmark's krikri-side rocky golden has only a
  # driver-capable python3.9 (the role installs python3-PyMySQL for it),
  # the reference-side golden adds a driver-less python3.12, and both
  # engines run Ansible's discovery - so the gate has to keep asking the
  # interpreter discovery picks first, never search the rest of the list
  # for one whose import succeeds.
  describe "mysql driver gate under interpreter discovery" do
    it "fails when discovery picks a driver-less interpreter, though a lower-ranked one imports PyMySQL" do
      with_mysql_driver_gate_shim(first_imports: false, second_imports: true) do |dir|
        Krikri.discovered_target_python.must_equal(File.join(dir, Krikri::INTERPRETER_FALLBACK[0]))
        result = Krikri::PluginHelpers::MysqlConnection.mysql_driver_missing_result
        result.try(&.failed?).must_equal(true)
        result.try(&.msg).must_equal(Krikri::PluginHelpers::MysqlConnection::MYSQL_DRIVER_FAIL_MSG)
      end
    end

    it "carries on when discovery picks a driver-capable interpreter, though a lower-ranked one does not import one" do
      with_mysql_driver_gate_shim(first_imports: true, second_imports: false) do |dir|
        Krikri.discovered_target_python.must_equal(File.join(dir, Krikri::INTERPRETER_FALLBACK[0]))
        Krikri::PluginHelpers::MysqlConnection.mysql_driver_missing_result.must_be_nil
      end
    end
  end

  describe ".build_uri" do
    it "defaults to localhost:3306, with the current OS user as the connection username" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_user = ENV["USER"]?
        ENV["USER"] = "specuser"
        begin
          Krikri::PluginHelpers::MysqlConnection.build_uri.must_equal("mysql://specuser@localhost:3306?ssl-mode=disabled&connect_timeout=30")
        ensure
          if original_user
            ENV["USER"] = original_user
          else
            ENV.delete("USER")
          end
        end
      end
    end

    it "builds a TCP URI with host/port/user/password" do
      uri = Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", port: "3307", user: "root", password: "secret")
      uri.must_equal("mysql://root:secret@db.example.com:3307?ssl-mode=disabled&connect_timeout=30")
    end

    it "threads connect_timeout into the URI, defaulting to the argument spec's 30 (issue #1961)" do
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", connect_timeout: "3")
        .must_include("connect_timeout=3")
      # The module's own argument-spec default, applied when the task omits
      # the parameter (real defaults it inside the module).
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com")
        .must_include("connect_timeout=30")
      # A non-positive or non-integer value never reaches the driver: an
      # out-of-range integer fails the task before build_uri (PyMySQL's own
      # range check, see .connect_timeout_out_of_range?), and a non-integer
      # is rejected by the plugins that carry argument validation.
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", connect_timeout: "abc")
        .wont_include("connect_timeout=")
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", connect_timeout: "0")
        .wont_include("connect_timeout=")
    end

    it "flags an integer connect_timeout outside PyMySQL's (0, 31536000] range (issue #1961)" do
      # Live-verified vs ansible-core 2.21.6: real fails both cases in
      # milliseconds with CONNECT_TIMEOUT_RANGE_MSG as the wrapper's tail,
      # where the shard's own parse drops the value and would hang.
      {"0", "-5", "31536001"}.each do |value|
        Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
          {"connect_timeout" => value}).must_equal(true, value)
      end
      # Python's int() has no width: such a value passes the argument spec
      # (type='int') and PyMySQL's range check is what rejects it, so a
      # 32-bit parse must not read it as "not an integer" and let the shard
      # drop it (issue #1975).
      {"99999999999999", "999999999999999999999"}.each do |value|
        Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
          {"connect_timeout" => value}).must_equal(true, value)
      end
      {"1", "30", "31536000", "+5"}.each do |value|
        Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
          {"connect_timeout" => value}).must_equal(false, value)
      end
      # Not this check's scope: a non-integer (or the param's absence) is
      # the module argument validation's business.
      Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
        {"connect_timeout" => "abc"}).must_equal(false)
      Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(Hash(String, String).new).must_equal(false)
    end

    it "composes the connection-failure wrappers with a detail override" do
      params = {"login_host" => "127.0.0.1", "login_port" => "33399"} of String => String
      result = Krikri::PluginHelpers::MysqlConnection.connection_failed_result(params, nil,
        detail_override: Krikri::PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG)
      result.failed?.must_equal(true)
      cnf = Krikri::PluginHelpers::MysqlConnection.option_file_display(nil)
      result.msg.must_equal("unable to connect to database, check login_user and login_password are correct or #{cnf} has the credentials. " \
                            "Exception message: connect_timeout should be >0 and <=31536000")
      # mysql_info's variant names the connector (the corpus case excludes
      # it for pinning the connector version; the composition is pinned here).
      connector = Krikri::PluginHelpers::MysqlConnection::ConnectorIdentity.new("pymysql", "1.2.3")
      info = Krikri::PluginHelpers::MysqlConnection.info_connection_failed_result(params, nil, connector,
        detail_override: Krikri::PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG)
      info.msg.must_equal("unable to connect to database using pymysql 1.2.3, check login_user and login_password are correct or #{cnf} has the credentials. " \
                          "Exception message: connect_timeout should be >0 and <=31536000")
      # The timed-out tail rides the info wrapper too (live-verified #1961).
      timed_out = Krikri::PluginHelpers::MysqlConnection.info_connection_failed_result(params, nil, connector,
        connect_timed_out: true)
      timed_out.msg.must_include("Exception message: (2003, \"Can't connect to MySQL server on '127.0.0.1' (timed out)\")")
    end

    it "builds a unix socket URI, ignoring host/port" do
      uri = Krikri::PluginHelpers::MysqlConnection.build_uri(host: "ignored", port: "9999", user: "root", unix_socket: "/var/run/mysqld/mysqld.sock")
      uri.must_equal("mysql://root@/var/run/mysqld/mysqld.sock?ssl-mode=disabled&connect_timeout=30")
    end

    it "falls back to 'root' as the connection username when neither user: nor $USER is available" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_user = ENV["USER"]?
        ENV.delete("USER")
        begin
          Krikri::PluginHelpers::MysqlConnection.build_uri(host: "localhost").must_equal("mysql://root@localhost:3306?ssl-mode=disabled&connect_timeout=30")
        ensure
          ENV["USER"] = original_user if original_user
        end
      end
    end

    it "keeps TLS disabled when no TLS parameter is given (PyMySQL's own default)" do
      Krikri::PluginHelpers::MysqlConnection.build_uri.must_include("ssl-mode=disabled&connect_timeout=30")
      Krikri::PluginHelpers::MysqlConnection.tls_options({} of String => String).mode.must_equal("disabled")
    end

    it "requires TLS without verification when only a client cert/key is given" do
      tls = Krikri::PluginHelpers::MysqlConnection.tls_options({
        "client_cert" => "/etc/mysql/client.pem",
        "client_key"  => "/etc/mysql/client-key.pem",
      })
      tls.mode.must_equal("required")
      tls.client_cert.must_equal("/etc/mysql/client.pem")
      tls.client_key.must_equal("/etc/mysql/client-key.pem")
    end

    it "verifies the chain and hostname when ca_cert is given (PyMySQL's default)" do
      tls = Krikri::PluginHelpers::MysqlConnection.tls_options({"ca_cert" => "/etc/mysql/ca.pem"})
      tls.mode.must_equal("verify-identity")
      tls.ca_cert.must_equal("/etc/mysql/ca.pem")
    end

    it "verifies the chain but not the hostname when check_hostname is false" do
      tls = Krikri::PluginHelpers::MysqlConnection.tls_options({
        "ca_cert"        => "/etc/mysql/ca.pem",
        "check_hostname" => "False",
      })
      tls.mode.must_equal("verify-ca")
    end

    it "accepts the real module's ssl_ca/ssl_cert/ssl_key aliases" do
      tls = Krikri::PluginHelpers::MysqlConnection.tls_options({
        "ssl_ca"   => "/etc/mysql/ca.pem",
        "ssl_cert" => "/etc/mysql/client.pem",
        "ssl_key"  => "/etc/mysql/client-key.pem",
      })
      tls.mode.must_equal("verify-identity")
      tls.ca_cert.must_equal("/etc/mysql/ca.pem")
      tls.client_cert.must_equal("/etc/mysql/client.pem")
      tls.client_key.must_equal("/etc/mysql/client-key.pem")
    end

    it "passes the TLS material into the URI as the shard's query params" do
      tls = Krikri::PluginHelpers::MysqlConnection.tls_options({
        "ca_cert"     => "/etc/mysql/ca.pem",
        "client_cert" => "/etc/mysql/client.pem",
        "client_key"  => "/etc/mysql/client-key.pem",
      })
      uri = URI.parse(Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", tls: tls))
      params = uri.query_params
      params["ssl-mode"].must_equal("verify-identity")
      params["ssl-ca"].must_equal("/etc/mysql/ca.pem")
      params["ssl-cert"].must_equal("/etc/mysql/client.pem")
      params["ssl-key"].must_equal("/etc/mysql/client-key.pem")
    end

    it "passes the initial database as a query param, not a URI path" do
      # login_db must reach the shard as `?database=`, not `/dbname` in the
      # path: for unix-socket connections the shard reads the socket path
      # FROM uri.path, so a path component would clobber it. Found via the
      # 2026-09-13 ad-hoc CLI sweep: mysql_query dropped login_db entirely,
      # so every unqualified query failed with "No database selected".
      uri = Krikri::PluginHelpers::MysqlConnection.build_uri(host: "127.0.0.1", user: "compat", password: "pw", db: "compatdb")
      uri.must_equal("mysql://compat:pw@127.0.0.1:3306?ssl-mode=disabled&database=compatdb&connect_timeout=30")
    end

    it "keeps the database param working over a unix socket" do
      uri = Krikri::PluginHelpers::MysqlConnection.build_uri(unix_socket: "/var/run/mysqld/mysqld.sock", user: "root", db: "compatdb")
      uri.must_equal("mysql://root@/var/run/mysqld/mysqld.sock?ssl-mode=disabled&database=compatdb&connect_timeout=30")
    end

    it "omits the database param when no db: is given" do
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "127.0.0.1", user: "root").wont_include("database=")
    end
  end

  describe ".resolve_socket" do
    NO_DEFS = {user: nil, password: nil, socket: nil}

    it "keeps an explicit login_unix_socket no matter what else is set" do
      Krikri::PluginHelpers::MysqlConnection.resolve_socket("/explicit.sock", "localhost", NO_DEFS, exists: ->(_p : String) { true })
        .must_equal("/explicit.sock")
    end

    it "maps the implicit and the explicit 'localhost' login host to a default socket (libmariadb/MySQLdb semantics)" do
      # Only the first candidate that "exists" is picked; with a real
      # Debian-family MariaDB this is /var/run/mysqld/mysqld.sock, which is
      # how real ansible's mysql_user connects as root/'' (the Debian
      # root@localhost is native-'invalid'-OR-unix_socket, so TCP is denied
      # while the socket authenticates the OS root user via SO_PEERCRED -
      # round 2300215 fiaasco.mariadb).
      expected = Krikri::PluginHelpers::MysqlConnection::DEFAULT_SOCKET_CANDIDATES.first
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, nil, NO_DEFS, exists: ->(_p : String) { true })
        .must_equal(expected)
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "localhost", NO_DEFS, exists: ->(_p : String) { true })
        .must_equal(expected)
    end

    it "picks the first candidate that exists, in order" do
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "localhost", NO_DEFS, exists: ->(p : String) { p == "/var/lib/mysql/mysql.sock" })
        .must_equal("/var/lib/mysql/mysql.sock")
    end

    it "stays on TCP when no default socket exists (pure-TCP servers keep working)" do
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, nil, NO_DEFS, exists: ->(_p : String) { false })
        .must_be_nil
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "localhost", NO_DEFS, exists: ->(_p : String) { false })
        .must_be_nil
    end

    it "does not map a non-localhost login host to a socket" do
      # host='127.0.0.1' is TCP even with sockets present (same denial real
      # ansible gets through MySQLdb for an explicit 127.0.0.1 login host).
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "127.0.0.1", NO_DEFS, exists: ->(_p : String) { true })
        .must_be_nil
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "db.example.com", NO_DEFS, exists: ->(_p : String) { true })
        .must_be_nil
    end

    it "prefers an option-file [client] socket over the default candidates" do
      defs = {user: "root", password: "pw", socket: "/mycnf.sock"}
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, nil, defs, exists: ->(_p : String) { true })
        .must_equal("/mycnf.sock")
    end

    it "still prefers an option-file socket only for localhost-style hosts" do
      defs = {user: "root", password: "pw", socket: "/mycnf.sock"}
      Krikri::PluginHelpers::MysqlConnection.resolve_socket(nil, "db.example.com", defs, exists: ->(_p : String) { true })
        .must_be_nil
    end
  end

  describe ".default_socket_file" do
    it "returns nil when none of the candidate paths exists" do
      Krikri::PluginHelpers::MysqlConnection.default_socket_file(exists: ->(_p : String) { false }).must_be_nil
    end

    it "scans the candidates in declaration order" do
      seen = [] of String
      result = Krikri::PluginHelpers::MysqlConnection.default_socket_file(exists: ->(p : String) { seen << p; p.ends_with?(".sock") && seen.size > 1 })
      result.must_equal(Krikri::PluginHelpers::MysqlConnection::DEFAULT_SOCKET_CANDIDATES[1])
      seen.first.must_equal(Krikri::PluginHelpers::MysqlConnection::DEFAULT_SOCKET_CANDIDATES[0])
    end

    it "falls back to the real filesystem check when no predicate is given" do
      # No MySQL server socket is expected on the test host; whatever the
      # real answer is, it must be one of the candidates.
      result = Krikri::PluginHelpers::MysqlConnection.default_socket_file
      if result
        Krikri::PluginHelpers::MysqlConnection::DEFAULT_SOCKET_CANDIDATES.must_include(result)
        File.exists?(result).must_equal(true)
      else
        Krikri::PluginHelpers::MysqlConnection::DEFAULT_SOCKET_CANDIDATES.each { |candidate| File.exists?(candidate).must_equal(false) }
      end
    end
  end

  describe ".connect_error_detail" do
    NO_SOCKET = ->(_path : String) { false }
    REFUSED   = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new(errno: Errno::ECONNREFUSED.value) }
    NO_PROBE  = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new }
    GREETED   = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new(greeted: true) }
    TIMED_OUT = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new(timed_out: true) }

    it "words a missing default socket the way libmariadb does (issue #1563)" do
      # Real's live capture with python3-mysqldb installed and mariadb not
      # running yet: libmariadb resolves the localhost login_host to its
      # compiled-in socket even though no such file exists, and names the
      # bare errno.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        os_family: "Debian", mysqldb: true, exists: NO_SOCKET
      ).must_equal(%((2002, "Can't connect to local MySQL server through socket '/var/run/mysqld/mysqld.sock' (2)")))
    end

    it "names the explicit socket a MySQLdb connection dialed, with ECONNREFUSED once the file exists" do
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_unix_socket: "/run/mysqld/mysqld.sock", mysqldb: true, exists: ->(_p : String) { true }
      ).must_equal(%((2002, "Can't connect to local MySQL server through socket '/run/mysqld/mysqld.sock' (111)")))
    end

    it "uses the packaging family's compiled-in default when no candidate exists" do
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        os_family: "RedHat", mysqldb: true, exists: NO_SOCKET
      ).must_equal(%((2002, "Can't connect to local MySQL server through socket '/var/lib/mysql/mysql.sock' (2)")))
    end

    it "words a refused TCP connect the way PyMySQL does (live-verified)" do
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "127.0.0.1", mysqldb: false, tcp_probe: REFUSED
      ).must_equal(%((2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection refused)")))
    end

    it "keeps PyMySQL's host-only wording for an explicit missing socket (live-verified)" do
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_unix_socket: "/run/krikri-no-such-mysql.sock", mysqldb: false, exists: NO_SOCKET
      ).must_equal(%((2003, "Can't connect to MySQL server on 'localhost' ([Errno 2] No such file or directory)")))
    end

    it "renders Python's gaierror text for a host that does not resolve" do
      unresolvable = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new(errno: -2) }
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "nosuchhost.invalid", mysqldb: false, tcp_probe: unresolvable
      ).must_equal(%((2003, "Can't connect to MySQL server on 'nosuchhost.invalid' ([Errno -2] Name or service not known)")))
    end

    it "words libmysql's TCP failure with the bare errno, and stays silent when it is unknown" do
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "db.example.com", mysqldb: true, tcp_probe: REFUSED
      ).must_equal(%((2003, "Can't connect to MySQL server on 'db.example.com' (111)")))
      # CR_UNKNOWN_HOST's text is not verified here, and a probe that
      # learned nothing gives none either - both keep the old empty tail.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "db.example.com", mysqldb: true, tcp_probe: NO_PROBE
      ).must_be_nil
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "db.example.com", mysqldb: false, tcp_probe: NO_PROBE
      ).must_be_nil
    end

    it "words a retry that connected as the first dial's refusal (issue #3594)" do
      # The port came up between the driver's failed dial and the probe's
      # retry. Real's one dial failed against the closed port, so its errno
      # is the refusal the driver raised DB::ConnectionRefused for; the
      # tail must not be empty just because the retry reached a listener.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "127.0.0.1", mysqldb: false, tcp_probe: GREETED
      ).must_equal(%((2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection refused)")))
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "127.0.0.1", mysqldb: true, tcp_probe: GREETED
      ).must_equal(%((2003, "Can't connect to MySQL server on '127.0.0.1' (111)")))
      # A known timeout is not a refusal - MySQLdb's timeout wording stays
      # unverified, so a retry that connects does not turn it into ECONNREFUSED.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "127.0.0.1", connect_timed_out: true, mysqldb: true, tcp_probe: GREETED
      ).must_be_nil
    end

    it "tells a refusal from a dropped connection by the second dial (issue #3594)" do
      # Each text is what real printed for the same listener (2.21.6, PyMySQL).
      {
        "greets"   => %((2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection refused)")),
        "hangs up" => "(2013, 'Lost connection to MySQL server during query')",
        "resets"   => "(2013, 'Lost connection to MySQL server during query ([Errno 104] Connection reset by peer)')",
      }.each do |behaviour, expected|
        server = TCPServer.new("127.0.0.1", 0)
        port = (server.local_address || raise "unexpected nil").port
        spawn do
          if client = server.accept?
            client.write(Bytes[74]) if behaviour == "greets"
            client.linger = 0 if behaviour == "resets"
            client.close
          end
        end
        begin
          Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
            login_host: "127.0.0.1", login_port: port.to_s, mysqldb: false
          ).must_equal(expected)
        ensure
          server.close
        end
      end
    end

    it "words a PyMySQL connect timeout with Python's TimeoutError text, no re-probe (live-verified, issue #1961)" do
      # Real fails the task AT connect_timeout with
      #   (2003, "Can't connect to MySQL server on '192.0.2.1' (timed out)")
      # - str(TimeoutError('timed out')) as the parenthesized tail. The
      # probe must not run at all: the connect already burned the
      # task's timeout and a second one would double the failure latency.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "192.0.2.1", connect_timed_out: true, mysqldb: false, tcp_probe: NO_PROBE
      ).must_equal(%((2003, "Can't connect to MySQL server on '192.0.2.1' (timed out)")))
      # The MySQLdb connector's timeout wording is not verified; it keeps
      # the probe (and the empty tail when the probe learns nothing).
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "192.0.2.1", connect_timed_out: true, mysqldb: true, tcp_probe: NO_PROBE
      ).must_be_nil
      # A refused connect is not a timed-out one: the probe decides the tail.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "127.0.0.1", connect_timed_out: false, mysqldb: false, tcp_probe: REFUSED
      ).must_equal(%((2003, "Can't connect to MySQL server on '127.0.0.1' ([Errno 111] Connection refused)")))
    end

    it "keeps the driver's message when the shard loses the timeout marker (issue #2844)" do
      # crystal-mysql rescues every IO::Error - a connect the kernel refused
      # at once as well as the connect_timeout expiry - into a bare
      # DB::ConnectionRefused, so the marker is sometimes gone. The probe
      # repeats the bounded dial: if the target still blackholes the SYN,
      # that dial expires at the same deadline and the tail is the timeout
      # wording, never an empty one.
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "192.0.2.1", connect_timed_out: false, mysqldb: false, tcp_probe: TIMED_OUT
      ).must_equal(%((2003, "Can't connect to MySQL server on '192.0.2.1' (timed out)")))
      # An unreachable route answers at once instead: the tail names that
      # errno the way real's driver words the same OSError.
      unreachable = ->(_host : String, _port : String) { Krikri::PluginHelpers::MysqlConnection::ConnectProbe.new(errno: Errno::EHOSTUNREACH.value) }
      Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "192.0.2.1", connect_timed_out: false, mysqldb: false, tcp_probe: unreachable
      ).must_equal(%((2003, "Can't connect to MySQL server on '192.0.2.1' ([Errno 113] No route to host)")))
    end
  end

  describe ".connector_identity" do
    it "reports the name and version the target's interpreter prints" do
      # ansible.mysql's get_connector_name/get_connector_version read the
      # connector its module bootstrap imported, which is a property of the
      # target's Python - not of this engine.
      dir = PluginSpecHelper.tmp_path("mysql-connector-identity")
      Dir.mkdir_p(dir)
      interpreter = File.join(dir, "fake-python")
      File.write(interpreter, "#!/bin/sh\nprintf 'MySQLdb 2.1.1\\n'\n")
      File.chmod(interpreter, 0o755)

      identity = Krikri::PluginHelpers::MysqlConnection.connector_identity(interpreter: interpreter)
      identity.name.must_equal("MySQLdb")
      identity.version.must_equal("2.1.1")
    end

    it "falls back to the identity this engine always reported when no interpreter answers" do
      Krikri::PluginHelpers::MysqlConnection
        .connector_identity(interpreter: "/nonexistent/krikri-python")
        .must_equal(Krikri::PluginHelpers::MysqlConnection::FALLBACK_CONNECTOR)
    end
  end

  describe ".connection_failed_result" do
    it "wraps a refusal in the shared mysql_* wrapper, blaming the expanded option file" do
      result = Krikri::PluginHelpers::MysqlConnection.connection_failed_result(
        {"login_unix_socket" => "/run/krikri-no-such-mysql.sock"}, nil)
      result.failed?.must_equal(true)
      # The "Exception message:" tail follows the connector the target
      # resolves, so only the wrapper's own wording is asserted here.
      result.msg.must_match(
        /\Aunable to connect to database, check login_user and login_password are correct or #{Regex.escape(File.join(ENV["HOME"]? || "", ".my.cnf"))} has the credentials\. Exception message: \(\d{4}, "Can't connect to (local )?MySQL server/)
    end

    it "names the missing option file when the module checks for it (mysql_db/mysql_variables)" do
      dir = PluginSpecHelper.tmp_path("mysql-missing-cnf")
      Dir.mkdir_p(dir)
      missing = File.join(dir, "no-such.cnf")

      result = Krikri::PluginHelpers::MysqlConnection.connection_failed_result(
        {"login_unix_socket" => "/run/krikri-no-such-mysql.sock", "config_file" => missing},
        nil, check_option_file: true)
      result.msg.must_match(/\Aunable to find #{Regex.escape(missing)}\. Exception message: \(/)
    end

    it "keeps the credentials wording when the option file the module checks does exist" do
      path = File.join(PluginSpecHelper.tmp_path("mysql-existing-cnf"), "my.cnf")
      Dir.mkdir_p(File.dirname(path))
      File.write(path, "")

      result = Krikri::PluginHelpers::MysqlConnection.connection_failed_result(
        {"login_unix_socket" => "/run/krikri-no-such-mysql.sock", "config_file" => path},
        nil, check_option_file: true)
      result.msg.starts_with?(
        "unable to connect to database, check login_user and login_password are correct " \
        "or #{path} has the credentials. Exception message: ").must_equal(true)
    end
  end

  describe ".info_connection_failed_result" do
    it "leads with the connector and version mysql_info names" do
      connector = Krikri::PluginHelpers::MysqlConnection::ConnectorIdentity.new("pymysql", "1.2.3")
      result = Krikri::PluginHelpers::MysqlConnection.info_connection_failed_result(
        {"login_unix_socket" => "/run/krikri-no-such-mysql.sock"}, nil, connector)

      result.failed?.must_equal(true)
      result.msg.starts_with?(
        "unable to connect to database using pymysql 1.2.3, check login_user and login_password " \
        "are correct or #{File.join(ENV["HOME"]? || "", ".my.cnf")} has the credentials. " \
        "Exception message: (").must_equal(true)
    end
  end

  describe "option-file (config_file) fallback" do
    # Writes a throwaway my.cnf-format file and returns its path.
    private def setup(contents : String)
      path = File.join(Dir.tempdir, "crystal_ansible_spec_mycnf_#{Random.rand(100_000)}")
      File.write(path, contents)
      path
    end

    private def teardown(path : String)
      File.delete?(path)
    end

    it "reads [client] user/password from the option file when no login params are given" do
      p = setup("[client]\nuser=\"root\"\npassword=\"supersecret\"\n")
      begin
        uri = Krikri::PluginHelpers::MysqlConnection.build_uri(config_file: p)
        uri.must_equal("mysql://root:supersecret@localhost:3306?ssl-mode=disabled&connect_timeout=30")
      ensure
        teardown(p)
      end
    end

    it "lets an explicit login_user/login_password override the option file" do
      p = setup("[client]\nuser=\"root\"\npassword=\"fromfile\"\n")
      begin
        uri = Krikri::PluginHelpers::MysqlConnection.build_uri(user: "bob", password: "explicit", config_file: p)
        uri.must_equal("mysql://bob:explicit@localhost:3306?ssl-mode=disabled&connect_timeout=30")
      ensure
        teardown(p)
      end
    end

    it "uses only user/password from the option file when login_host is explicit (host not overridden)" do
      p = setup("[client]\nuser=\"root\"\npassword=\"pw\"\nsocket=/run/mysqld/mysqld.sock\n")
      begin
        # login_host given => socket from the file is ignored, host honored,
        # but user/password still come from the file.
        uri = Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", config_file: p)
        uri.must_equal("mysql://root:pw@db.example.com:3306?ssl-mode=disabled&connect_timeout=30")
      ensure
        teardown(p)
      end
    end

    it "does not honor a [client] socket when login_host is explicit" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_user = ENV["USER"]?
        ENV["USER"] = "specuser"
        p = setup("[client]\nsocket=/run/mysqld/mysqld.sock\n")
        begin
          # login_host given => socket ignored, host honored; no user in the
          # file, so the connection username falls back to the OS user.
          uri = Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db", config_file: p)
          uri.must_equal("mysql://specuser@db:3306?ssl-mode=disabled&connect_timeout=30")
        ensure
          teardown(p)
          ENV["USER"] = original_user if original_user
        end
      end
    end

    it "returns no error for a missing option file (treated as absent)" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_user = ENV["USER"]?
        ENV["USER"] = "specuser"
        begin
          uri = Krikri::PluginHelpers::MysqlConnection.build_uri(config_file: "/no/such/my.cnf")
          uri.must_equal("mysql://specuser@localhost:3306?ssl-mode=disabled&connect_timeout=30")
        ensure
          ENV["USER"] = original_user if original_user
        end
      end
    end

    it "ignores comments and !includedir-style lines, and strips quotes" do
      p = setup("#comment\n[client]\n!includedir /etc/mysql/conf.d/\nuser=root\npassword='letmein'\nsocket=/tmp/mysql.sock\n")
      begin
        uri = Krikri::PluginHelpers::MysqlConnection.build_uri(config_file: p)
        uri.must_equal("mysql://root:letmein@/tmp/mysql.sock?ssl-mode=disabled&connect_timeout=30")
      ensure
        teardown(p)
      end
    end

    it "uses defaults when the file has no [client] section" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_user = ENV["USER"]?
        ENV["USER"] = "specuser"
        p = setup("[mysqld]\nuser=someuser\npassword=whatever\n")
        begin
          uri = Krikri::PluginHelpers::MysqlConnection.build_uri(config_file: p)
          uri.must_equal("mysql://specuser@localhost:3306?ssl-mode=disabled&connect_timeout=30")
        ensure
          teardown(p)
          ENV["USER"] = original_user if original_user
        end
      end
    end
  end

  # HOME/USER are process-global and ENV_MUTEX only serializes
  # serial-vs-serial, so a non-serial test keeps reading them through the
  # window (issue #1191). build_uri resolves "~" from this process's own
  # ENV, so the override cannot go to a child: quiesce the process instead.
  describe "config_file ~ expansion from a substituted HOME" do
    exclusive!

    it "expands a leading ~ in the config_file using $HOME (matches os.path.expanduser)" do
      original_user = ENV["USER"]?
      original_home = ENV["HOME"]?
      ENV["USER"] = "specuser"
      home = File.join(Dir.tempdir, "crystal_ansible_spec_home_#{Random.rand(100_000)}")
      Dir.mkdir_p(home)
      ENV["HOME"] = home
      File.write(File.join(home, ".my.cnf"), "[client]\nuser=\"root\"\npassword=\"tildehome\"\n")
      begin
        # DEFAULT_OPTION_FILE is "~/.my.cnf" - must resolve via $HOME, not
        # against the CWD (Crystal's File.expand_path does not expand ~).
        uri = Krikri::PluginHelpers::MysqlConnection.build_uri(config_file: "~/.my.cnf")
        uri.must_equal("mysql://root:tildehome@localhost:3306?ssl-mode=disabled&connect_timeout=30")
      ensure
        File.delete?(File.join(home, ".my.cnf"))
        Dir.delete?(home)
        ENV["USER"] = original_user if original_user
        ENV["HOME"] = original_home if original_home
      end
    end
  end

  describe "Ansible's int conversion for login_port and connect_timeout (issue #1977)" do
    it "reads the text decimal.Decimal does, not Crystal's #to_i" do
      parse = ->(text : String) { Krikri::PluginHelpers::MysqlConnection.python_int(text) }
      parse.call("1_000").must_equal(1000_i64)
      parse.call(" 42 ").must_equal(42_i64)
      parse.call("-1_0").must_equal(-10_i64)
      parse.call("+7").must_equal(7_i64)
      # ansible-core's check_type_int parses with Decimal and requires the
      # value to equal its own truncation, so these all convert too.
      parse.call("1__0").must_equal(10_i64)
      parse.call("_1").must_equal(1_i64)
      parse.call("1.0").must_equal(1_i64)
      parse.call("1e3").must_equal(1000_i64)
      # Decimal rejects these, so the argument spec would have failed first.
      # `inf` is a deliberate difference: real's conversion computes
      # int(Decimal('Infinity')) and dies with an unhandled OverflowError
      # instead of an argument error, which is not worth reproducing.
      ["1.5", "abc", "", "0x10", "inf", "-inf", "nan"].each do |text|
        parse.call(text).must_be_nil(text)
      end
      # Past Int64 the value saturates: every caller compares a range.
      parse.call("999999999999999999999").must_equal(Int64::MAX)
      parse.call("-999999999999999999999").must_equal(Int64::MIN)
    end

    it "reduces an out-of-range login_port to the port real's getaddrinfo dials" do
      wire = ->(text : String?) { Krikri::PluginHelpers::MysqlConnection.wire_port(text) }
      wire.call("3307").must_equal(3307)
      wire.call("1_000").must_equal(1000)
      wire.call("1__0").must_equal(10)
      # Real hands the converted int to getaddrinfo, which truncates it to
      # the 16 bits sockaddr_in holds - 70000 dials 4464 - and the residue is
      # taken on the BigInt, so a value past Int64 is not saturated first
      # (real's conversion has no width). Checked against Python's own socket
      # module: it connected to a listener bound on the truncated port.
      wire.call("70000").must_equal(4464)
      wire.call("99999999999999").must_equal(16383)
      # ...except when the cast to a C int leaves bit 31 set: getaddrinfo
      # refuses the service with EAI_SERVICE and nothing is dialled, so these
      # are NOT their 16-bit residues (measured against CPython 3.13's socket
      # module, issue #1979).
      wire.call("999999999999999999998").must_equal(0)
      wire.call("2147483648").must_equal(0)
      wire.call(Krikri.bigint_sentinel("999999999999999999999999")).must_equal(0)
      # The low 32 bits decide, so one past 2**32 is port 1.
      wire.call("4294967297").must_equal(1)
      # A negative port is never dialled (getaddrinfo's EAI_SERVICE); 0 is
      # the placeholder no socket ever accepts.
      wire.call("-5").must_equal(0)
      wire.call(nil).must_equal(3306)
    end

    it "builds a URI from the reduced port and threads underscore timeouts" do
      build = ->(port : String?, connect_timeout : String?) do
        Krikri::PluginHelpers::MysqlConnection.build_uri(host: "db.example.com", port: port,
          user: "root", connect_timeout: connect_timeout)
      end
      build.call("1_000", nil).must_include("db.example.com:1000")
      build.call("70000", nil).must_include("db.example.com:4464")
      # `connect_timeout: "1_000"` is 1000 to Python's int(), so the shard
      # must bound the connect where a bare #to_i dropped the timeout.
      build.call(nil, "1_000").must_include("connect_timeout=1000")
    end

    it "flags underscore integer connect_timeouts outside PyMySQL's range" do
      Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
        {"connect_timeout" => "1_000"}).must_equal(false)
      Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
        {"connect_timeout" => "31_536_001"}).must_equal(true)
      Krikri::PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(
        {"connect_timeout" => "0_0"}).must_equal(true)
    end

    it "reports a negative login_port with getaddrinfo's EAI_SERVICE wording" do
      # Live-verified vs ansible-core 2.21.6 / ansible.mysql 5.2.0:
      # (2003, "Can't connect to MySQL server on 'localhost' ([Errno -8]
      # Servname not supported for ai_socktype)").
      detail = Krikri::PluginHelpers::MysqlConnection.connect_error_detail(
        login_host: "localhost", login_port: "-5", mysqldb: false)
      detail.must_equal(%((2003, "Can't connect to MySQL server on 'localhost' ([Errno -8] Servname not supported for ai_socktype)")))
    end
  end

  # Ansible's path-type params go through
  # os.path.expanduser(os.path.expandvars(...)), and PyMySQL's own option
  # file reader tests the values it gets with Python truthiness. These pin
  # the shapes live-verified against ansible-core 2.21.6 / ansible.mysql
  # 5.2.0 (issue #2578's mysql_variables review).
  describe ".expand_path" do
    it "expands $VAR and ${VAR} from the environment, then a leading tilde" do
      PluginSpecHelper::ENV_MUTEX.synchronize do
        original_home = ENV["HOME"]?
        original_var = ENV["KRIKRI_MYSQL_PATH_TEST"]?
        ENV["HOME"] = "/spec/home"
        ENV["KRIKRI_MYSQL_PATH_TEST"] = "/spec/var"
        begin
          Krikri::PluginHelpers::MysqlConnection.expand_path("$HOME/my.cnf").must_equal("/spec/home/my.cnf")
          Krikri::PluginHelpers::MysqlConnection.expand_path("${KRIKRI_MYSQL_PATH_TEST}/x.cnf").must_equal("/spec/var/x.cnf")
          Krikri::PluginHelpers::MysqlConnection.expand_path("~/my.cnf").must_equal("/spec/home/my.cnf")
          # An undefined name is left verbatim, like os.path.expandvars.
          Krikri::PluginHelpers::MysqlConnection.expand_path("$KRIKRI_UNSET_XYZ/x").must_equal("$KRIKRI_UNSET_XYZ/x")
        ensure
          ENV["HOME"] = original_home if original_home
          if original_var
            ENV["KRIKRI_MYSQL_PATH_TEST"] = original_var
          else
            ENV.delete("KRIKRI_MYSQL_PATH_TEST")
          end
        end
      end
    end
  end

  describe "Python truthiness for empty connection params" do
    EMPTY_DEFS = {user: nil, password: nil, socket: nil}

    it "treats an empty login_unix_socket as no socket (it falls through to the host/port)" do
      Krikri::PluginHelpers::MysqlConnection.resolve_socket("", "127.0.0.1", EMPTY_DEFS)
        .must_be_nil
    end

    it "lets an empty login_unix_socket fall back to the option file's socket" do
      defs = {user: "root", password: "pw", socket: "/mycnf.sock"}
      Krikri::PluginHelpers::MysqlConnection.resolve_socket("", nil, defs, exists: ->(_p : String) { true })
        .must_equal("/mycnf.sock")
    end

    it "dials localhost for an empty login_host (PyMySQL's `host or 'localhost'`)" do
      Krikri::PluginHelpers::MysqlConnection.build_uri(host: "").must_include("@localhost:3306")
    end

    it "lets empty login_user/login_password fall back to the option file" do
      dir = PluginSpecHelper.tmp_path("mysql-empty-credentials")
      Dir.mkdir_p(dir)
      path = File.join(dir, "my.cnf")
      File.write(path, "[client]\nuser=cnfuser\npassword=cnfpass\n")

      uri = Krikri::PluginHelpers::MysqlConnection.build_uri(
        host: "db.example.com", user: "", password: "", config_file: path)
      uri.must_include("mysql://cnfuser:cnfpass@db.example.com")
    end
  end

  describe ".tls_file_error" do
    it "reports PyMySQL's OSError text for a missing ca or client cert" do
      tls = Krikri::PluginHelpers::MysqlConnection::TlsOptions.new("verify-identity", "/nonexistent/ca.pem")
      Krikri::PluginHelpers::MysqlConnection.tls_file_error(tls)
        .must_equal("[Errno 2] No such file or directory")

      tls = Krikri::PluginHelpers::MysqlConnection::TlsOptions.new("required", nil, "/nonexistent/cert.pem")
      Krikri::PluginHelpers::MysqlConnection.tls_file_error(tls)
        .must_equal("[Errno 2] No such file or directory")
    end

    it "reports a directory ca as EISDIR, the way ssl's parser reports it" do
      tls = Krikri::PluginHelpers::MysqlConnection::TlsOptions.new("verify-identity", "/tmp")
      Krikri::PluginHelpers::MysqlConnection.tls_file_error(tls)
        .must_equal("[Errno 21] Is a directory")
    end

    it "never opens a lone client_key (PyMySQL only loads it alongside a cert)" do
      tls = Krikri::PluginHelpers::MysqlConnection::TlsOptions.new("required", nil, nil, "/nonexistent/key.pem")
      Krikri::PluginHelpers::MysqlConnection.tls_file_error(tls).must_be_nil
    end

    it "returns nil when there is no TLS material to open" do
      Krikri::PluginHelpers::MysqlConnection.tls_file_error(
        Krikri::PluginHelpers::MysqlConnection::TlsOptions.new).must_be_nil
    end
  end
end
