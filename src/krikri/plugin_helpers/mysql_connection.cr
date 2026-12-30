require "big"
require "json"
require "mysql"
require "uri"
require "../base_plugin"
require "system/user"
require "./python_lib_gate"
require "./socket_connect"
require "./db_errors"

module Krikri
  module PluginHelpers
    # MysqlConnection - shared helpers for the mysql_* plugins: the mysql://
    # connection URI (with Ansible's implicit `~/.my.cnf` option-file
    # fallback), connector/MariaDB warnings, driver gate, TLS material and
    # connection-failure wording.
    module MysqlConnection
      # The default option file every one of community.mysql's mysql_*
      # modules threads through as `config_file:` (its argument_spec
      # default is literally `~/.my.cnf`; the module reads it whenever it
      # exists, via the client lib's read_default_file). Explicit login_*
      # params always win over it - it only fills in what a task didn't
      # pass explicitly.
      DEFAULT_OPTION_FILE = "~/.my.cnf"

      # community.mysql/ansible.mysql's mysql_common_argument_spec default
      # for connect_timeout (module_utils mysql.py: "default=30"), which
      # every mysql_* module passes to its driver even when the task omits
      # the parameter.
      DEFAULT_CONNECT_TIMEOUT = "30"

      # ansible.mysql's get_server_implementation() runs right after the
      # connection in mysql_db/mysql_info/mysql_query/mysql_variables and
      # module.warn()s whenever SELECT VERSION() contains "mariadb": the
      # text lands on the console (deduplicated per run) and in the task
      # result's `warnings`. mysql_user reaches it indirectly, through
      # module_utils/user.py's get_user_implementation() inside user_add
      # and user_mod, so a create or a modify warns while user_delete
      # (state=absent) and user_add's check-mode early return never do.
      MARIADB_WARNING = "MariaDB has been detected: its support will be dropped in 6.0.0. " \
                        "For MariaDB automation, please use the ansible.mariadb collection instead."

      def self.add_mariadb_warning(result : PluginResult, version : String) : PluginResult
        return result unless version.downcase.includes?("mariadb")

        append_warning(result, MARIADB_WARNING)
      end

      # Appends one module.warn() text to result.extra["warnings"], keeping
      # the order real's warn calls record (the registered result preserves
      # it) and de-duplicating like Display's warning list does.
      def self.append_warning(result : PluginResult, text : String) : PluginResult
        existing = result.extra["warnings"]?.try(&.as_a?)
        texts = existing ? existing.map(&.as_s) : [] of String
        texts << text unless texts.includes?(text)
        result.extra["warnings"] = JSON::Any.new(texts.map { |entry| JSON::Any.new(entry) })
        result
      end

      # The [WARNING] real prints whenever one of the mysql_* modules connects
      # through the MySQLdb (mysqlclient) Python driver (issue #351,
      # fourforbusiness.shopware, community.mysql 4.x+ / ansible.mysql 5.x via
      # its plugin_routing redirect). Upstream bootstrap-imports PyMySQL
      # first and only falls back to `import MySQLdb` when PyMySQL is absent
      # anywhere, so MySQLdb alongside PyMySQL never warns. The warn call
      # sits inside mysql_connect(), BEFORE the driver's own connect raises,
      # so it rides every result a connection attempt produced (success,
      # the connection-refused fail_json, a later query failure) and reaches
      # the stderr console (deduplicated once per run, like every display
      # warning) and the result's `warnings` list. The text is upstream's
      # own byte-for-byte, including its "mysqlcline" typo (the warn string
      # in module_utils/mysql.py) and the stale "4.0.0"/"5.0.0" versions,
      # which that collection never actually shipped.
      MYSQLDB_CONNECTOR_WARNING = "Support of mysqlcline/MySQLdb connector is deprecated. " \
                                  "We'll stop testing against it in collection version 4.0.0 and remove the related code in 5.0.0. " \
                                  "Use PyMySQL connector instead."

      # The Python package roots a connector module can be importable from
      # on the distro layouts these role stacks run on: Debian/Ubuntu's
      # system interpreter (python3-mysqldb installs MySQLdb under
      # /usr/lib/python3/dist-packages), pip-installed site-packages for
      # both system prefixes and versions, and RHEL's lib64 layout.
      #
      # This approximates the target's python without shelling out to it.
      # Known limit: an interpreter outside these roots (a venv) is not
      # scanned at all, in both directions - a venv-hosted PyMySQL does not
      # silence the warn for a lingering system MySQLdb, and a venv-hosted
      # MySQLdb with nothing below the system roots does not warn. The
      # apt-based connector installs these role stacks generate all land in
      # these roots.
      PACKAGE_ROOT_GLOBS = [
        "/usr/lib/python3/dist-packages",
        "/usr/lib/python3*/site-packages",
        "/usr/local/lib/python3*/dist-packages",
        "/usr/local/lib/python3*/site-packages",
        "/usr/lib64/python3*/site-packages",
      ]

      # The roots that exist on this host, expanded from the patterns. `glob`
      # is injectable so tests can exercise the expansion without needing a
      # real dist-packages layout.
      def self.connector_package_dirs(glob : String -> Array(String) = ->(pattern : String) { Dir.glob(pattern) }) : Array(String)
        PACKAGE_ROOT_GLOBS.flat_map { |pattern| glob.call(pattern) }
      end

      # True when the connector upstream's module bootstrap would resolve to
      # is MySQLdb: a MySQLdb package directory exists under at least one
      # package root and pymysql exists under none (PyMySQL is imported
      # first, so its presence silences this warning no matter where it
      # sits). `package_dirs` overrides the root set for scratch
      # directories; `exists` checks a package directory inside one.
      def self.mysqldb_connector_on_host?(
        package_dirs : Array(String) = connector_package_dirs,
        exists : String -> Bool = ->(path : String) { File.exists?(path) },
      ) : Bool
        has_mysqldb = false
        package_dirs.each do |dir|
          return false if exists.call(File.join(dir, "pymysql"))
          has_mysqldb = true if exists.call(File.join(dir, "MySQLdb"))
        end
        has_mysqldb
      end

      # Appends MYSQLDB_CONNECTOR_WARNING to result.extra["warnings"] when
      # the host's connector resolves to MySQLdb. Call BEFORE
      # add_mariadb_warning: upstream's warns are recorded in call order,
      # mysql_connect's connector warn first and get_server_implementation's
      # MariaDB one second, and the registered result keeps it (the same
      # placement rule PostgresqlDeprecations.add_default_db_warning
      # documents for AnsibleModule's warnings-then-deprecations list).
      def self.add_mysqldb_connector_warning(
        result : PluginResult,
        package_dirs : Array(String) = connector_package_dirs,
        exists : String -> Bool = ->(path : String) { File.exists?(path) },
      ) : PluginResult
        return result unless mysqldb_connector_on_host?(package_dirs, exists)

        append_warning(result, MYSQLDB_CONNECTOR_WARNING)
      end

      # Upstream's module-level import gate (ansible.mysql/community.mysql
      # module_utils/mysql.py): every mysql_* module's bootstrap imports
      # PyMySQL first and MySQLdb only as a fallback, and the module body
      # fails with this exact fail_json - BEFORE any connection attempt,
      # and before most of its own parameter handling - when neither
      # import resolves. krikri's mysql_* plugins talk the wire protocol
      # natively and would otherwise carry on to their own connect
      # failure (or success) on a host where real ansible stops right
      # here (stancel.create_mysql_dbs_and_users, issue #885). Byte-for-byte
      # upstream's own constant, shared by both collections.
      MYSQL_DRIVER_FAIL_MSG = "A MySQL module is required: for Python 2.7 either PyMySQL, or " \
                              "MySQL-python, or for Python 3.X mysqlclient or PyMySQL. " \
                              "Consider setting ansible_python_interpreter to use " \
                              "the intended Python version."

      # nil when the target's Python can import at least one of the two
      # drivers upstream accepts - the module carries on - or the failed
      # result carrying MYSQL_DRIVER_FAIL_MSG when neither imports.
      def self.mysql_driver_missing_result(
        vars : Hash(String, JSON::Any)? = nil,
        interpreter : String? = nil,
      ) : PluginResult?
        return nil if mysql_driver_importable?(vars, interpreter)

        PluginResult.new(changed: false, failed: true, msg: MYSQL_DRIVER_FAIL_MSG)
      end

      # A server error raised while the connection was being ESTABLISHED:
      # the handshake rejected the login (wrong password, unknown
      # login_db, an account whose plugin refuses the password path).
      # Real's mysql_connect() is one call, so every driver exception it
      # raises reaches the module's connection-failure fail_json, not its
      # query-error shape.
      class ConnectFailure < Exception
        getter packet_error : MySql::Connection::PacketError

        def initialize(@packet_error : MySql::Connection::PacketError)
          super(@packet_error.message)
        end
      end

      # DB.open for the mysql_* plugins: its pool dials the first
      # connection (and so runs the handshake) while it is being built, so
      # a server error raised there is wrapped as ConnectFailure. The block
      # then runs against a pool that is known to be connected, which is
      # what keeps a handshake rejection from reaching the plugin's
      # statement-error rescue (the same PacketError type).
      # The block is named only so the return type can carry its value;
      # yielding (rather than block.call) keeps a caller's own `return`
      # inside the block valid, which mysql_db's dump/import path relies on.
      def self.open(uri : String, &block : DB::Database -> T) : T forall T # ameba:disable Lint/UnusedBlockArgument
        db =
          begin
            DB.open(uri)
          rescue ex : MySql::Connection::PacketError
            raise ConnectFailure.new(ex)
          rescue ex : DB::ConnectionLost
            # The server hung up during the handshake: a failed connect too.
            raise DB::ConnectionRefused.new("lost during the handshake", cause: ex)
          end
        begin
          yield db
        ensure
          db.close
        end
      end

      # The module's connection-failure fail_json for either way a connect
      # can fail: a refused/unreachable socket, or a server error raised by
      # the handshake itself (ConnectFailure). One entry point so a plugin's
      # rescue clause names the union and nothing else; Crystal widens a
      # union rescue's variable to Exception, hence the runtime dispatch.
      # A handshake error falls back to krikri's generic statement-error
      # shape when the errno cannot be reconstructed (DbErrors.pymysql_error),
      # so an error this engine cannot word like real keeps the wording it had.
      def self.connect_failed_result(
        params : Hash(String, String),
        vars : Hash(String, JSON::Any)?,
        ex : Exception,
        check_option_file : Bool = false,
      ) : PluginResult
        case ex
        when DB::ConnectionRefused
          connection_failed_result(params, vars, check_option_file: check_option_file,
            connect_timed_out: ex.cause.is_a?(IO::TimeoutError), detail_override: hang_up_detail(ex))
        when ConnectFailure
          if detail = DbErrors.pymysql_error(ex.message || "")
            connection_failed_result(params, vars, check_option_file: check_option_file, detail_override: detail)
          else
            DbErrors.query_failed(ex.packet_error, "MySQL")
          end
        else
          raise ex
        end
      end

      # PyMySQL's text for a server that hung up during the handshake, nil for
      # any other failure (MySQLdb words it differently, not verified here).
      private def self.hang_up_detail(ex : DB::ConnectionRefused) : String?
        lost = ex.cause.as?(DB::ConnectionLost)
        return nil unless lost && lost.cause.is_a?(IO::EOFError)
        mysqldb_connector_on_host? ? nil : lost_detail(0)
      end

      # PyMySQL's OperationalError(2013) for a connection that was accepted and
      # then closed (errno 0) or reset.
      def self.lost_detail(errno : Int32) : String
        reason = errno.zero? ? "" : " (#{python_errno_text(errno)})"
        "(2013, 'Lost connection to MySQL server during query#{reason}')"
      end

      # mysql_info.py's variant of the same, which names the connector.
      def self.info_connect_failed_result(
        params : Hash(String, String),
        vars : Hash(String, JSON::Any)?,
        ex : Exception,
        connector : ConnectorIdentity,
      ) : PluginResult
        case ex
        when DB::ConnectionRefused
          info_connection_failed_result(params, vars, connector,
            connect_timed_out: ex.cause.is_a?(IO::TimeoutError), detail_override: hang_up_detail(ex))
        when ConnectFailure
          if detail = DbErrors.pymysql_error(ex.message || "")
            info_connection_failed_result(params, vars, connector, detail_override: detail)
          else
            DbErrors.query_failed(ex.packet_error, "MySQL")
          end
        else
          raise ex
        end
      end

      # The probe asks an interpreter instead of scanning package roots:
      # the import the module payload performs resolves user-site
      # (~/.local/lib/python3.X/site-packages), dist-packages and venv
      # layouts a directory scan cannot see, and this dev host itself
      # carries PyMySQL in user-site only - a scan would report the
      # driver missing where real ansible imports it fine. The
      # interpreter follows what the module would run under: the task's
      # ansible_python_interpreter when pinned (auto* directives are
      # discovery directives, not names - pip.cr's candidate order treats
      # them the same way), then the discovery fact, then
      # Krikri.discovered_target_python's INTERPRETER_FALLBACK order.
      def self.mysql_driver_importable?(
        vars : Hash(String, JSON::Any)? = nil,
        interpreter : String? = nil,
      ) : Bool
        python = interpreter || probe_interpreter(vars)
        return true unless python

        driver_import_ok?(python, "import pymysql") || driver_import_ok?(python, "import MySQLdb")
      end

      private def self.probe_interpreter(vars : Hash(String, JSON::Any)?) : String?
        if raw = vars.try(&.["ansible_python_interpreter"]?).try(&.as_s?)
          stripped = raw.strip
          return stripped unless Krikri.python_interpreter_discovery_mode?(stripped)
        end
        if discovered = vars.try(&.["discovered_interpreter_python"]?).try(&.as_s?)
          stripped = discovered.strip
          return stripped unless stripped.empty?
        end
        Krikri.discovered_target_python
      end

      private def self.driver_import_ok?(python : String, import_stmt : String) : Bool
        status = Process.run(python, {"-c", import_stmt}, output: Process::Redirect::Close, error: Process::Redirect::Close)
        status.success?
      rescue IO::Error
        # An interpreter that cannot execute at all is not evidence a
        # driver is missing - real ansible fails the module run itself in
        # that shape, a different failure this gate does not invent.
        true
      end

      # ansible.mysql's get_connector_name/get_connector_version: the Python
      # connector its module bootstrap imported (PyMySQL first, MySQLdb only
      # as the fallback) and the three-number version that connector reports
      # (pymysql's VERSION[:3], MySQLdb's version_info[:3]). krikri talks the
      # wire protocol itself, so there is no in-process connector to ask -
      # the identity real reports on a host comes from that host's
      # interpreter, so probe the same one the driver gate probes.
      record ConnectorIdentity, name : String, version : String

      # An interpreter that cannot run, or cannot import either driver,
      # leaves the identity unobservable. This is the pymysql identity the
      # registered connector_version has always carried in that case.
      FALLBACK_CONNECTOR = ConnectorIdentity.new("pymysql", "1.1.1")

      # Upstream's module_utils/mysql.py bootstrap order, printing the name
      # and version exactly as get_connector_name/get_connector_version join
      # them.
      CONNECTOR_IDENTITY_PROGRAM = <<-PY
        try:
            import pymysql as connector
            print(connector.__name__, '.'.join(map(str, connector.VERSION[:3])))
        except ImportError:
            import MySQLdb as connector
            print(connector.__name__, '.'.join(map(str, connector.version_info[:3])))
        PY

      def self.connector_identity(
        vars : Hash(String, JSON::Any)? = nil,
        interpreter : String? = nil,
      ) : ConnectorIdentity
        python = interpreter || probe_interpreter(vars)
        return FALLBACK_CONNECTOR unless python

        probe_connector_identity(python)
      end

      private def self.probe_connector_identity(python : String) : ConnectorIdentity
        output = IO::Memory.new
        status = Process.run(python, {"-c", CONNECTOR_IDENTITY_PROGRAM},
          output: output, error: Process::Redirect::Close)
        return FALLBACK_CONNECTOR unless status.success?

        name, separator, version = output.to_s.strip.partition(' ')
        return FALLBACK_CONNECTOR unless separator == " " && !name.empty? && !version.empty?

        ConnectorIdentity.new(name, version)
      rescue IO::Error
        FALLBACK_CONNECTOR
      end

      # unix_socket, given, takes precedence over host/port (matches
      # Ansible's mysql_db/mysql_user own login_unix_socket precedence).
      #
      # Option-file handling mirrors community.mysql:
      # - config_file defaults to ~/.my.cnf, but is only read if the file
      #   actually exists (like upstream's os.path.exists config_file).
      # - Explicit login_user/login_password override the [client]
      #   user/password (upstream: "If login_user or login_password are
      #   given, they should override the config file").
      # - login_host/login_port are NOT taken from the option file (upstream
      #   keeps host=localhost:3306 unless config_overrides_defaults:) -
      #   only user/password reach the URI, plus a [client] socket when no
      #   login_unix_socket was given and the login host is the
      #   implicit/explicit 'localhost' (libmariadb's read_default_file
      #   [client] socket overrides its compiled-in default in exactly that
      #   situation).
      #
      # Default-socket fallback for a localhost login with no socket given:
      # community.mysql hands host='localhost' to the Python driver, which on
      # the Debian-family target stacks these roles run on is
      # MySQLdb/libmariadb (the role installs python3-mysqldb;
      # community.mysql prefers PyMySQL but it isn't present), and
      # libmariadb maps localhost to its compiled-in unix socket path, NOT to
      # TCP. That bootstraps Debian's dual-auth root@localhost (native-password
      # 'invalid' OR unix_socket) through the socket as the OS root user
      # (SO_PEERCRED): live-verified on Ubuntu 24.04 + MariaDB 10.11,
      # MySQLdb root/'' host='localhost' connects over the socket while
      # host='127.0.0.1' is denied with errno 1698. Going TCP like PyMySQL
      # gets 'Access denied' there (all four mysql_user items of
      # fiaasco.mariadb failed). The fallback only picks a candidate path
      # that actually exists - if none does (no local server socket at a
      # known location), keep TCP so a pure-TCP server still connects.
      def self.resolve_socket(unix_socket : String?, host : String?, defs : NamedTuple(user: String?, password: String?, socket: String?), exists : String -> Bool = ->(path : String) { File.exists?(path) }) : String?
        # mysql_connect tests `if module.params['login_unix_socket']:` -
        # Python truthiness, so an empty string is no socket at all and
        # the driver's own defaults (the option file's socket, else the
        # host/port) apply. Treating "" as a path made the shard try to
        # open the empty filename ("[Errno 2] No such file or directory").
        return unix_socket if unix_socket && !unix_socket.empty?

        localhost = host.nil? || host == "localhost"
        return defs[:socket] if localhost && defs[:socket]
        return default_socket_file(exists) if localhost

        nil
      end

      # Compiled-in default socket paths of the client libraries that
      # resolve host 'localhost' to a socket (libmariadb/MySQLdb), per
      # packaging family. Debian/Ubuntu put the socket under /var/run/mysqld
      # (/var/run -> /run symlink); RHEL-family MariaDB packages use
      # /var/lib/mysql/mysql.sock; upstream tarballs/RPMs use /tmp/mysql.sock.
      DEFAULT_SOCKET_CANDIDATES = [
        "/var/run/mysqld/mysqld.sock",
        "/run/mysqld/mysqld.sock",
        "/var/lib/mysql/mysql.sock",
        "/tmp/mysql.sock",
      ]

      # First default socket path that exists on this host, or nil when
      # none does. `exists` is injectable so tests can exercise the
      # candidate ordering without a real MySQL server's socket files.
      def self.default_socket_file(exists : String -> Bool = ->(path : String) { File.exists?(path) }) : String?
        DEFAULT_SOCKET_CANDIDATES.find { |path| exists.call(path) }
      end

      # Each packaging family's client library compiles in a socket path as
      # the target of a `localhost` connection, and it names that path in
      # its error text even when nothing exists there (libmariadb's
      # Debian/Ubuntu packages: /var/run/mysqld/mysqld.sock, which is what
      # issue #1563's real-host capture reported while mariadb was not yet
      # running).
      def self.family_default_socket(os_family : String?) : String
        case os_family
        when "RedHat" then "/var/lib/mysql/mysql.sock"
        when "Suse"   then "/run/mysql/mysql.sock"
        else               "/var/run/mysqld/mysqld.sock"
        end
      end

      # The `(errno, "...")` repr real appends after "Exception message: "
      # in mysql_user.py's connection-failure wrapper (`to_native(e)` over
      # whatever escaped mysql_connect), rebuilt from the transport the
      # target's driver would have used. The driver decides the wording:
      #
      # - MySQLdb (mysqlclient, the python3-mysqldb package these role
      #   stacks install) hands the dial to libmariadb, which resolves a
      #   `localhost` login_host to its compiled-in socket even when that
      #   file is missing, and words both transports with the bare errno:
      #   `(2002, "Can't connect to local MySQL server through socket
      #   '/var/run/mysqld/mysqld.sock' (2)")` (issue #1563's live
      #   capture) and `(2003, "Can't connect to MySQL server on '<host>'
      #   (<errno>)")` for TCP.
      # - PyMySQL dials only what it is configured with (an explicit
      #   unix_socket, TCP otherwise - never a localhost mapping) and its
      #   OperationalError(2003) carries Python's own OSError repr,
      #   live-verified vs ansible-core 2.21.6: `(2003, "Can't connect to
      #   MySQL server on 'localhost' ([Errno 111] Connection refused)")`,
      #   `[Errno 2] No such file or directory` for an explicit missing
      #   socket, `[Errno -2] Name or service not known` for a host that
      #   does not resolve.
      #
      # The errno is re-derived rather than read off `ex` because
      # crystal-mysql raises DB::ConnectionRefused with no message at all for
      # any IO::Error (mysql/connection.cr drops the underlying error, and with
      # it the errno), so the failed dial has to be repeated once to learn
      # what the kernel said. `exists` and `tcp_probe` are injectable for
      # tests.
      #
      # The probe repeats the dial with the SAME deadline the driver had (the
      # task's connect_timeout, capped by PROBE_TIMEOUT), so it distinguishes
      # the two ways real's own single bounded connect fails, both
      # live-verified against ansible-core 2.21.6 on a target that answers
      # either way (issue #2844):
      #   (2003, "Can't connect to MySQL server on '<host>' (timed out)")
      #     - the SYN went unanswered until the deadline expired,
      #       PyMySQL's str(TimeoutError('timed out'));
      #   (2003, "Can't connect to MySQL server on '<host>' ([Errno 113] No
      #   route to host)")
      #     - the kernel refused it at once, Python's OSError text.
      # The probe can also be accepted. The driver raises ConnectionRefused for
      # a reset during the handshake too, so the probe waits for the server's
      # greeting: a listener that resets or closes it did the same to the
      # driver, and one that greets came up after the refused dial (issue
      # #3594). One that says nothing leaves the tail empty.
      #
      # `connect_timed_out` (the shard's connect-timeout marker: its
      # ConnectionRefused carries the IO::TimeoutError as its cause) short-
      # circuits the probe for the PyMySQL wording real words a connect
      # timeout with. The MySQLdb connector's own timeout wording is not
      # verified here, so that branch keeps the probe.
      def self.connect_error_detail(
        login_host : String? = nil,
        login_port : String? = nil,
        login_unix_socket : String? = nil,
        config_file : String? = nil,
        os_family : String? = nil,
        connect_timed_out : Bool = false,
        connect_timeout : Time::Span? = nil,
        mysqldb : Bool = mysqldb_connector_on_host?,
        exists : String -> Bool = ->(path : String) { File.exists?(path) },
        tcp_probe : String, String -> ConnectProbe = ->(host : String, port : String) { tcp_connect_probe(host, port, connect_timeout) },
      ) : String?
        # Python truthiness throughout: PyMySQL's `host or "localhost"`
        # and mysql_connect's `if module.params['login_unix_socket']:`.
        host = login_host.presence || "localhost"
        return tcp_timeout_detail(host) if connect_timed_out && !mysqldb
        socket = error_dial_socket(login_host, login_unix_socket, config_file, os_family, mysqldb, exists)
        return socket_failure_detail(socket, host, mysqldb, exists) if socket
        tcp_failure_detail(host, mysqldb, tcp_probe.call(host, login_port || "3306"), connect_timed_out)
      end

      # The 2003 wording for a connect that outlived connect_timeout.
      private def self.tcp_timeout_detail(host : String) : String
        %((2003, "Can't connect to MySQL server on '#{host}' (timed out)"))
      end

      # The transport real's driver dials for these params: the socket path
      # (the explicit login_unix_socket, the option file's [client] socket,
      # or the MySQLdb connector's localhost mapping), or nil for TCP.
      def self.error_dial_socket(
        login_host : String?,
        login_unix_socket : String?,
        config_file : String?,
        os_family : String?,
        mysqldb : Bool,
        exists : String -> Bool,
      ) : String?
        return login_unix_socket if login_unix_socket && !login_unix_socket.empty?
        return nil unless login_host.nil? || login_host == "localhost"

        socket = option_file_defaults(config_file)[:socket]
        return socket if socket
        return nil unless mysqldb
        default_socket_file(exists) || family_default_socket(os_family)
      end

      # The 2002/2003 wording for a failed unix-socket dial (see
      # #connect_error_detail for which connector gets which).
      def self.socket_failure_detail(socket : String, host : String, mysqldb : Bool, exists : String -> Bool) : String
        errno = socket_connect_errno(socket, exists)
        return %((2002, "Can't connect to local MySQL server through socket '#{socket}' (#{errno})")) if mysqldb
        %((2003, "Can't connect to MySQL server on '#{host}' (#{python_errno_text(errno)})"))
      end

      # What the probe connect established about a dial that already failed:
      # `errno` is the kernel's answer (Python's OSError text follows),
      # `timed_out` is a connect that outlived the driver's own deadline
      # (which PyMySQL words as str(TimeoutError('timed out'))), `greeted` a
      # server that is up now, and `lost` the errno of a connection that was
      # accepted and then dropped (0 when it was closed without one).
      record ConnectProbe, errno : Int32? = nil, timed_out : Bool = false, greeted : Bool = false, lost : Int32? = nil

      # Upper bound on the connect-failure probe. Real's driver waits its own
      # connect_timeout (30s by default) before it words a bounded connect as
      # timed out; the probe only has to learn WHICH way the target fails, so
      # it uses the task's deadline when that is shorter and never waits
      # longer than this.
      PROBE_TIMEOUT = 3.seconds

      # The 2003 wording for a failed TCP dial, or nil when the probe learned
      # nothing (see #connect_error_detail).
      def self.tcp_failure_detail(host : String, mysqldb : Bool, probe : ConnectProbe, connect_timed_out : Bool = false) : String?
        # MySQLdb's own timeout wording is not verified here, so it keeps the
        # probe and its empty tail when the deadline expired.
        return (mysqldb ? nil : tcp_timeout_detail(host)) if probe.timed_out
        if lost = probe.lost
          return mysqldb ? nil : lost_detail(lost)
        end
        errno = probe.greeted && !connect_timed_out ? Errno::ECONNREFUSED.value : probe.errno
        return nil unless errno
        return nil if mysqldb && errno < 0
        return %((2003, "Can't connect to MySQL server on '#{host}' (#{errno})")) if mysqldb
        %((2003, "Can't connect to MySQL server on '#{host}' (#{python_errno_text(errno)})"))
      end

      # connect(2) against the socket FILE: ENOENT while it is absent, and
      # ECONNREFUSED once a stale file exists with nothing listening.
      private def self.socket_connect_errno(socket : String, exists : String -> Bool) : Int32
        exists.call(socket) ? Errno::ECONNREFUSED.value : Errno::ENOENT.value
      end

      # Python's getaddrinfo errno values that have no libc errno of their
      # own: EAI_NONAME (the host does not resolve) and EAI_SERVICE (the
      # service is not a usable port). Both reach the message tail as
      # "[Errno -N] <gai_strerror text>".
      EAI_NONAME_ERRNO  = -2
      EAI_SERVICE_ERRNO = -8

      # The probe's deadline: the task's own connect_timeout, capped by
      # PROBE_TIMEOUT.
      private def self.probe_deadline(connect_timeout : Time::Span?) : Time::Span
        return PROBE_TIMEOUT unless timeout = connect_timeout
        timeout < PROBE_TIMEOUT ? timeout : PROBE_TIMEOUT
      end

      # How long the probe waits for a server's greeting, which is its first
      # packet and comes at once.
      GREETING_TIMEOUT = 2.seconds

      private def self.greeting_probe(socket : Socket) : ConnectProbe
        socket.read_timeout = GREETING_TIMEOUT
        socket.read_byte ? ConnectProbe.new(greeted: true) : ConnectProbe.new(lost: 0)
      rescue IO::TimeoutError
        ConnectProbe.new
      rescue ex : IO::Error
        ConnectProbe.new(lost: ex.os_error.as?(Errno).try(&.value) || 0)
      ensure
        socket.close
      end

      # Repeats a failed dial to learn what the kernel said (see
      # #connect_error_detail). The errno of a fresh connect, or EAI_NONAME
      # when the host does not resolve, or a deadline expiry, or nothing when
      # the port came back up. A service getaddrinfo refuses never reaches a
      # socket in Python, so EAI_SERVICE is reported without a dial (issues
      # #1977, #1979).
      private def self.tcp_connect_probe(host : String, port : String, connect_timeout : Time::Span?) : ConnectProbe
        return ConnectProbe.new(errno: EAI_SERVICE_ERRNO) if eai_service?(port)
        dial = wire_port(port)
        begin
          Socket::Addrinfo.tcp(host, dial)
        rescue
          return ConnectProbe.new(errno: EAI_NONAME_ERRNO)
        end
        begin
          greeting_probe(SocketConnect.open(host, dial.to_s, probe_deadline(connect_timeout)))
        rescue IO::TimeoutError
          ConnectProbe.new(timed_out: true)
        rescue ex : Socket::ConnectError
          errno = ex.os_error.as?(Errno)
          # Accepted and reset before the connect was even seen to finish.
          return ConnectProbe.new(lost: Errno::ECONNRESET.value) if errno == Errno::ECONNRESET
          ConnectProbe.new(errno: errno.try(&.value))
        rescue ::Socket::Addrinfo::Error
          ConnectProbe.new(errno: EAI_NONAME_ERRNO)
        rescue
          ConnectProbe.new
        end
      end

      private def self.python_errno_text(errno : Int32) : String
        return "[Errno #{errno}] Name or service not known" if errno == EAI_NONAME_ERRNO
        return "[Errno #{errno}] Servname not supported for ai_socktype" if errno == EAI_SERVICE_ERRNO
        SocketConnect.python_error_text(Errno.new(errno))
      end

      # Ansible declares `config_file` with type='path', so AnsibleModule runs
      # os.path.expanduser(os.path.expandvars(...)) over it - the
      # "~/.my.cnf" default included - before the module body ever sees it:
      # every message real builds from it shows the expanded path, never a
      # literal "~" or "$HOME" (live-verified: "$HOME/x.cnf" is reported
      # as "/home/<user>/x.cnf").
      def self.option_file_display(config_file : String?) : String
        expand_path(config_file || DEFAULT_OPTION_FILE)
      end

      # Ansible's path-type conversion: os.path.expandvars, then
      # os.path.expanduser. `$name`/`${name}` come from the process
      # environment and an undefined name is left verbatim, exactly like
      # BasePlugin#expand_dollar_vars.
      def self.expand_path(path : String) : String
        expand_tilde(expand_env_vars(path))
      end

      def self.expand_env_vars(path : String) : String
        String.build do |expanded|
          pos = 0
          path.scan(/\$(\{(\w+)\}|(\w+))/) do |match|
            expanded << path[pos...match.begin(0)]
            name = match[2]? || match[3]?
            expanded << ((name && ENV[name]?) || match[0])
            pos = match.end(0)
          end
          expanded << path[pos..]
        end
      end

      def self.expand_tilde(path : String) : String
        return path unless path.starts_with?('~')

        rest = path[1..]
        username, _, remainder = rest.partition('/')
        home = if username.empty?
                 ENV["HOME"]? || System::User.find_by?(id: LibC.getuid.to_s).try(&.home_directory)
               else
                 System::User.find_by?(name: username).try(&.home_directory)
               end
        home ? File.join(home, remainder) : path
      end

      # #connect_error_detail fed from a plugin's raw task params - the ones
      # real hands its driver - plus the target family, which decides whether
      # a `localhost` login dials a socket (MySQLdb) or TCP (PyMySQL).
      def self.connect_failure_detail(params : Hash(String, String), vars : Hash(String, JSON::Any)?, connect_timed_out : Bool = false) : String?
        connect_error_detail(
          login_host: params["login_host"]?,
          login_port: params["login_port"]?,
          login_unix_socket: params["login_unix_socket"]?,
          config_file: params["config_file"]? || DEFAULT_OPTION_FILE,
          os_family: vars.try(&.["ansible_os_family"]?).try(&.as_s?),
          connect_timed_out: connect_timed_out,
          # The deadline real's driver had, so the probe's own bounded dial
          # fails the same way: a connect_timeout expiry there is an expiry
          # here too (see #connect_error_detail).
          connect_timeout: connect_timeout_span(params["connect_timeout"]?),
        )
      end

      # The task's connect_timeout as the driver would use it, defaulting to
      # the argument spec's 30. An out-of-range value never reaches a connect
      # (see CONNECT_TIMEOUT_RANGE_MSG), so it falls back to the probe cap.
      private def self.connect_timeout_seconds(raw : String?) : Int64?
        seconds = python_int(raw || DEFAULT_CONNECT_TIMEOUT)
        seconds && seconds > 0 ? seconds : nil
      end

      private def self.connect_timeout_span(raw : String?) : Time::Span?
        if seconds = connect_timeout_seconds(raw)
          seconds.seconds
        end
      end

      # The connection-failure wrapper mysql_db.py, mysql_query.py,
      # mysql_user.py and mysql_variables.py share; its "Exception message:"
      # tail is real's `to_native(e)` over the driver's own exception (see
      # #connect_error_detail), so it follows the transport that failed.
      def self.connect_failure_message(config_file : String?, detail : String?) : String
        "unable to connect to database, check login_user and login_password are correct or #{option_file_display(config_file)} has the credentials. Exception message: #{detail || ""}"
      end

      # mysql_info.py's variant of that wrapper: it names the connector and
      # version its bootstrap imported instead of the generic lead.
      def self.connect_failure_message(config_file : String?, detail : String?, connector : ConnectorIdentity) : String
        "unable to connect to database using #{connector.name} #{connector.version}, check login_user and login_password are correct or #{option_file_display(config_file)} has the credentials. Exception message: #{detail || ""}"
      end

      # mysql_db.py and mysql_variables.py branch on os.path.exists(config_file)
      # inside their except clause: with no option file to point at, real
      # reports the file it looked for instead of login_user/login_password.
      def self.missing_option_file_message(config_file : String?, detail : String?) : String
        "unable to find #{option_file_display(config_file)}. Exception message: #{detail || ""}"
      end

      # The fail_json every mysql_* module but mysql_info returns for a
      # refused connection. `check_option_file` mirrors the
      # os.path.exists(config_file) branch mysql_db.py/mysql_variables.py
      # take; mysql_user.py and mysql_query.py always blame the credentials.
      def self.connection_failed_result(
        params : Hash(String, String),
        vars : Hash(String, JSON::Any)?,
        check_option_file : Bool = false,
        connect_timed_out : Bool = false,
        detail_override : String? = nil,
      ) : PluginResult
        config_file = params["config_file"]?
        detail = detail_override || connect_failure_detail(params, vars, connect_timed_out)
        msg = if check_option_file && !File.exists?(option_file_display(config_file))
                missing_option_file_message(config_file, detail)
              else
                connect_failure_message(config_file, detail)
              end
        PluginResult.new(changed: false, failed: true, msg: msg)
      end

      # mysql_info.py's fail_json, which names the connector.
      def self.info_connection_failed_result(
        params : Hash(String, String),
        vars : Hash(String, JSON::Any)?,
        connector : ConnectorIdentity,
        connect_timed_out : Bool = false,
        detail_override : String? = nil,
      ) : PluginResult
        PluginResult.new(changed: false, failed: true,
          msg: connect_failure_message(params["config_file"]?, detail_override || connect_failure_detail(params, vars, connect_timed_out), connector))
      end

      # PyMySQL rejects a connect_timeout outside (0, 31536000] with
      # ValueError("connect_timeout should be >0 and <=31536000") before any
      # socket exists (connections.py's __init__ range check), live-verified
      # vs ansible-core 2.21.6: both `connect_timeout: 0` and `: -5` fail the
      # task in milliseconds with that exact text as the connection-failure
      # wrapper's "Exception message:" tail. The shard silently drops such a
      # value instead (no socket timeout at all), which would hang for the
      # OS's own connect timeout - the very hang issue #1961 is about - so
      # the plugins short-circuit here first. A NON-INTEGER value is out of
      # this check's scope: the module's own argument spec (type='int') fails
      # it before the plugin runs, which the baked argspec validator
      # reproduces for every module that carries one (issue #1975).
      CONNECT_TIMEOUT_RANGE_MSG   = "connect_timeout should be >0 and <=31536000"
      CONNECT_TIMEOUT_MAX_SECONDS = 31536000_i64

      # AnsibleModule's type='int' conversion is decimal.Decimal-based
      # (ansible-core's check_type_int parses the text with Decimal and
      # requires it to equal its own integer truncation), not Python's int():
      # "1_000" is 1000, and so are the looser "_1"/"1__0"/"1.0"/"1e3"
      # spellings, while Crystal's #to_i reads none of them (issue #1977).
      # Real's conversion has no width, so an integral value past Int64 is
      # still accepted; this returns nil only for text Decimal cannot read
      # (`inf` included - real dies with an unhandled OverflowError there,
      # which is not worth reproducing).
      private def self.integer_value(raw : String) : BigInt?
        # A BIGINT_SENTINEL_PREFIX-marked string is the decimal integer it
        # stands for: the controller marks a YAML int too wide for Int64
        # rather than truncating it (issue #1979).
        if digits = Krikri.bigint_digits(raw)
          return BigInt.new(digits)
        end
        bd = BigDecimal.new(Krikri.python_decimal_text(raw))
        value = bd.to_big_i
        bd == BigDecimal.new(value) ? value : nil
      rescue InvalidBigDecimalException
        nil
      end

      # The value as an Int64, saturating past its ends: its callers all
      # compare against a small range (a timeout bound, the sign of a port).
      def self.python_int(raw : String) : Int64?
        value = integer_value(raw) || return nil
        return Int64::MAX if value > Int64::MAX
        return Int64::MIN if value < Int64::MIN
        value.to_i64
      end

      # Python hands getaddrinfo the converted port as an unsigned 64-bit
      # value cast to a C int, which decides both the dial and its errno
      # (measured against CPython 3.13's socket module): a value that does
      # not fit in 64 unsigned bits, a negative one, or one whose low 32
      # bits have bit 31 set is refused as EAI_SERVICE; anything else
      # reaches the socket as the low 16 bits. A 24-digit login_port is
      # therefore refused outright instead of dialling its residue - the
      # reading issue #1979's "wire_port reduces it modulo 65536 like any
      # other port" misses for this value.
      private def self.getaddrinfo_service(raw : String) : {Bool, Int32}?
        value = integer_value(raw) || return nil
        return {true, 0} if value < 0
        return {true, 0} if value >= (BigInt.new(1) << 64)
        low = value & ((BigInt.new(1) << 32) - 1)
        return {true, 0} if low >= (BigInt.new(1) << 31)
        {false, (low % 65536).to_i32}
      end

      # True when real's getaddrinfo refuses the service with EAI_SERVICE.
      # Integer text only - anything else never reaches this check.
      def self.eai_service?(raw : String?) : Bool
        return false unless raw
        service = getaddrinfo_service(raw) || return false
        service[0]
      end

      # The port a dial actually reaches. PyMySQL hands the converted int to
      # getaddrinfo, which truncates a non-negative service to the 16 bits
      # sockaddr_in carries - 70000 dials 4464 - while Crystal's own
      # getaddrinfo rejects a number outside 0-65535, so the number has to
      # be reduced here for the dial (and the errno it fails with) to match
      # real. The reduction runs on the BigInt, never on the saturated
      # Int64. A service getaddrinfo refuses is EAI_SERVICE and never
      # reaches a listener: a connect to port 0 is always refused (bind(0)
      # picks an ephemeral port instead), so the placeholder fails the dial
      # immediately while #tcp_connect_probe reports the getaddrinfo errno
      # real shows (issue #1977, #1979).
      def self.wire_port(raw : String?) : Int32
        return 3306 unless raw
        service = getaddrinfo_service(raw) || return 3306
        service[1]
      end

      def self.connect_timeout_out_of_range?(params : Hash(String, String)) : Bool
        raw = params["connect_timeout"]? || return false
        seconds = python_int(raw) || return false
        seconds < 1 || seconds > CONNECT_TIMEOUT_MAX_SECONDS
      end

      private def self.build_base_uri(socket : String?, host : String?, port : String?) : URI
        if socket
          URI.new(scheme: "mysql", path: socket)
        else
          # PyMySQL's `self.host = host or "localhost"`: an empty login_host
          # is falsy there, so it dials localhost (and names it in its error
          # text) where an empty URI host becomes getaddrinfo's EAI_NONAME.
          URI.new(scheme: "mysql", host: host.presence || "localhost", port: wire_port(port))
        end
      end

      # TLS material a mysql_* task asked for. Ansible's own modules accept
      # `client_cert`/`client_key`/`ca_cert` (aliases `ssl_cert`/`ssl_key`/
      # `ssl_ca`) plus `check_hostname`; PyMySQL only enables TLS when at
      # least one of them is set, so with no TLS param the connection stays
      # plaintext. This mirrors PyMySQL 2.2.8's `_create_ssl_ctx`:
      #   - no ca: CERT_NONE (encrypt, do not verify) -> "required"
      #   - ca: CERT_REQUIRED, hostname checked unless check_hostname=false
      #     -> "verify-identity" / "verify-ca"
      record TlsOptions,
        mode : String = "disabled",
        ca_cert : String? = nil,
        client_cert : String? = nil,
        client_key : String? = nil

      def self.tls_options(params : Hash(String, String)) : TlsOptions
        # Ansible's path type already ran expandvars+expanduser on these
        # before the module handed them to PyMySQL.
        ca_cert = (params["ca_cert"]?.presence || params["ssl_ca"]?.presence).try { |path| expand_path(path) }
        client_cert = (params["client_cert"]?.presence || params["ssl_cert"]?.presence).try { |path| expand_path(path) }
        client_key = (params["client_key"]?.presence || params["ssl_key"]?.presence).try { |path| expand_path(path) }
        check_hostname = params["check_hostname"]?.presence
        no_hostname_check = check_hostname.try(&.downcase).in?("false", "no", "0", "off")

        mode =
          if ca_cert
            no_hostname_check ? "verify-ca" : "verify-identity"
          elsif client_cert || client_key || check_hostname
            "required"
          else
            "disabled"
          end

        TlsOptions.new(mode, ca_cert, client_cert, client_key)
      end

      # PyMySQL's _create_ssl_ctx opens the TLS material inside
      # Connection.__init__, i.e. BEFORE its socket dial: a missing ca or
      # client cert fails the task with the bare OSError text ("[Errno 2]
      # No such file or directory"), never a connection refusal
      # (live-verified on PyMySQL 2.2.8 / MySQL 8.4). A lone client_key is
      # never opened - load_cert_chain only runs when a cert is given, and
      # then opens the key after the cert. Returns that text, or nil when
      # every file PyMySQL would open can be read.
      def self.tls_file_error(tls : TlsOptions) : String?
        if ca = tls.ca_cert
          if error = file_read_error(ca)
            return error
          end
        end
        if cert = tls.client_cert
          if error = file_read_error(cert)
            return error
          end
          if key = tls.client_key
            if error = file_read_error(key)
              return error
            end
          end
        end
        nil
      end

      private def self.file_read_error(path : String) : String?
        File.open(path, "r") { |file| file.read_byte }
        nil
      rescue ex : File::Error | IO::Error
        errno = ex.os_error
        "[Errno #{errno.try(&.value)}] #{errno.try(&.message)}"
      end

      def self.build_uri(
        host : String? = nil,
        port : String? = nil,
        user : String? = nil,
        password : String? = nil,
        unix_socket : String? = nil,
        config_file : String? = nil,
        db : String? = nil,
        tls : TlsOptions = TlsOptions.new,
        connect_timeout : String? = nil,
      ) : String
        defs = option_file_defaults(config_file)

        socket = resolve_socket(unix_socket, host, defs)
        uri = build_base_uri(socket, host, port)

        # Real MySQL client libraries (what Ansible's own mysql_*
        # modules run on, via PyMySQL/mysqlclient), when no login_user:
        # is given at all, default the connection username to the
        # current OS user rather than leaving it empty. This matters for
        # login_unix_socket: connections (unix_socket auth matches the
        # connecting OS user against a MySQL account of the same name;
        # dev-sec mysql_hardening's own tasks all use
        # `login_unix_socket: ... | default(omit)` with no login_user:,
        # relying on this to connect as the OS root user krikri-playbook's
        # own plugin process runs as). An unset uri.user authenticates as
        # an empty-string username instead ("Access denied for user
        # ''@'localhost'") - a different, wrong username.
        uri.user, uri.password = credentials(user, password, defs)

        # The shard's own default (ssl-mode=preferred) is not used: its
        # Preferred mode does not fall back to plaintext when a server
        # advertises SSL in the handshake but cannot complete one (a
        # MariaDB compiled with OpenSSL but `have_ssl: DISABLED`), so it
        # raises a confusing "SSL_connect: ... wrong version number"
        # instead of connecting. PyMySQL does not negotiate "preferred"
        # either - no TLS params means a plaintext connection, and any
        # explicit param makes TLS required - so `tls_options` decides the
        # mode from the task's own parameters and this is always explicit.
        #
        # The initial database (login_db) rides in the query string rather
        # than the URI path on purpose: for unix-socket connections the
        # shard reads the socket path FROM uri.path, so a `/dbname` path
        # component is only usable for TCP. The shard itself accepts a
        # `database` query param for both transports (Options.from_uri).
        # Without it mysql_query silently drops login_db and every
        # unqualified query fails with "No database selected".
        query_params = URI::Params.new
        query_params["ssl-mode"] = tls.mode
        if ca = tls.ca_cert
          query_params["ssl-ca"] = ca
        end
        if cert = tls.client_cert
          query_params["ssl-cert"] = cert
        end
        if key = tls.client_key
          query_params["ssl-key"] = key
        end
        query_params["database"] = db if db && !db.empty?
        append_connect_timeout(query_params, connect_timeout)

        uri.query = query_params.to_s

        uri.to_s
      end

      # PyMySQL's read_default_file helper is `_config(key, arg): if arg
      # ... else cfg.get(...)`, so an empty login_user/login_password
      # falls back to the option file's value, and only then to its own
      # defaults (DEFAULT_USER for user, b"" for password). Explicit ""
      # therefore behaves as absent rather than as the empty string.
      private def self.credentials(user : String?, password : String?, defs : NamedTuple(user: String?, password: String?, socket: String?)) : {String, String?}
        resolved_user = if user && !user.empty?
                          user
                        else
                          defs[:user].presence || ENV["USER"]? || "root"
                        end
        resolved_password = (password || "").presence || defs[:password].presence
        {resolved_user, resolved_password}
      end

      # The connect_timeout the module's argument spec threads into
      # PyMySQL (issue #1961): bounds the TCP connect, exactly like
      # real's - and, like real's, nothing else (see the shard's own
      # note: PyMySQL's handshake read runs on read_timeout, nil by
      # default, so a silent peer blocks both engines forever). The
      # argument-spec default is 30 (ansible.mysql's module_utils
      # mysql.py), applied here because the plugin call sites pass the
      # task's raw param and real defaults it inside the module.
      private def self.append_connect_timeout(query_params : URI::Params, connect_timeout : String?)
        if seconds = connect_timeout_seconds(connect_timeout)
          query_params["connect_timeout"] = seconds.to_s
        end
      end

      # Parses a MySQL option file (my.cnf-format) for the [client]
      # credentials relevant to a direct client-lib connection: user,
      # password, and socket. Returns all-nil when the file is absent,
      # unreadable, or has no [client] section - never raises. Comment and
      # quoting semantics follow Python's configparser as closely as a small
      # parser reasonably can (upstream uses configparser with
      # comment_prefixes ('#', ';', '!') so `!includedir` lines don't crash
      # parsing): '#', ';', and '!' start comments; '=' separates an
      # unquoted/quoted value; surrounding single/double quotes are stripped.
      private def self.comment_line?(line : String) : Bool
        line.empty? || line.starts_with?('#') || line.starts_with?(';') || line.starts_with?('!')
      end

      private def self.read_client_section(path : String) : Hash(String, String)
        client = {} of String => String
        in_client = false
        File.each_line(path) do |raw|
          line = raw.strip
          next if comment_line?(line)
          if line.starts_with?('[')
            section = line[1...-1].strip.downcase
            in_client = section == "client"
            next
          end
          next unless in_client
          equals = line.index('=')
          next unless equals
          key = line[0...equals].strip.downcase
          value = line[(equals + 1)..].strip
          client[key] = strip_quotes(value) unless key.empty?
        end
        client
      end

      def self.option_file_defaults(config_file : String?) : NamedTuple(user: String?, password: String?, socket: String?)
        empty = {user: nil, password: nil, socket: nil}
        return empty if config_file.nil? || config_file.empty?

        begin
          path = resolve_option_file_path(config_file)
          return empty unless File.exists?(path)

          client = read_client_section(path)
        rescue
          # An unreadable/malformed option file is treated as absent - never
          # fail a connection attempt over a config-file parse error.
          return empty
        end

        {user: client["user"]?, password: client["password"]?, socket: client["socket"]?}
      end

      # Resolves a config_file path the way Python's
      # os.path.expanduser(os.path.expandvars(...)) does: expands `$VAR`/
      # `${VAR}` anywhere and a leading `~` (Ansible's path-type params pass
      # through that before any existence check). Crystal's own
      # File.expand_path expands neither, which is why this hand-rolls both.
      def self.resolve_option_file_path(config_file : String) : String
        expand_path(config_file)
      end

      def self.strip_quotes(value : String) : String
        if (value.starts_with?('"') && value.ends_with?('"')) || (value.starts_with?('\'') && value.ends_with?('\''))
          value[1...-1]
        else
          value
        end
      end
    end
  end
end
