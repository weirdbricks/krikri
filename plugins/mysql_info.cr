#!/usr/bin/env crystal

require "json"
require "mysql"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/mysql_command_resolver"
require "../src/krikri/plugin_helpers/mysql_connection"
require "../src/krikri/plugin_helpers/mysql_info_convert"
require "../src/krikri/plugin_helpers/mysql_info_version"
require "../src/krikri/plugin_helpers/mysql_privileges"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # MySQL info plugin - reads server metadata. Compatible (for the
  # filters implemented here) with Ansible's community.mysql.mysql_info
  # module.
  #
  # See plugins/mysql_db.cr's module comment for the shared architecture
  # note (talks to the server directly over MySQL's own wire protocol via
  # a fork of crystal-lang/crystal-mysql).
  #
  # Supported parameters:
  # - filter: comma-separated list (or a YAML list) of the subset names
  #   Ansible's own module accepts - version, databases, settings,
  #   global_status, engines, users, users_info, master_status,
  #   slave_hosts, slave_status - with Ansible's `!name` exclusion form and
  #   its "an include wins over an exclude" rule. Only the keys the
  #   filter keeps are emitted, exactly as Ansible's get_info does.
  # - exclude_fields: a list (or comma-separated string) of per-database
  #   fields to skip - db_size, db_table_count. Anything else is
  #   silently ignored, exactly as Ansible's own docs promise; an excluded
  #   field is dropped from the `databases` dict AND from the query that
  #   would have produced it.
  # - return_empty_dbs: include databases that hold no tables at all
  #   (Ansible reports them with size/tables 0).
  # - login_host/login_port/login_user/login_password/login_unix_socket
  #
  # Result:
  # - version: {major, minor, release, full, suffix} - parsed exactly the
  #   way Ansible's mysql_info does it (its __get_global_variables):
  #   `full` is the ENTIRE `SELECT VERSION()` string unmodified;
  #   major/minor are the first two dot components, `release` is the third
  #   dot component up to its first `-`, and `suffix` is that same third
  #   component after the first `-` (empty when there is none). Note the
  #   Ansible module only ever looks inside that third component, so a
  #   version like "10.11.14-MariaDB-0ubuntu0.24.04.1" gets suffix
  #   "MariaDB-0ubuntu0" (the ".24.04.1" tail lands in later dot
  #   components it never reads) - reproduced here for parity, verified
  #   against the installed module, not from memory.
  # - settings: {variable_name => value}, from `SHOW VARIABLES` - every
  #   variable, not filtered to a known subset, since callers (mysql_
  #   hardening's own configure.yml) read arbitrary keys like `datadir`/
  #   `log_error` directly.
  #
  # Not implemented: proxy-privilege-only accounts in users_info, and the
  # remaining mysql.user columns this vendored driver cannot decode at all
  # (the blob family) - see UNREADABLE_COLUMN_TYPES. authentication_string
  # (a LONGTEXT) is read too, via a server-side CAST to a type the driver
  # does decode.
  #
  # Never reports changed (a pure read), matches Ansible.
  class MysqlInfoPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Ansible's exit_json kwargs in its own order (mysql_info.py's
    # module.exit_json), live-verified against ansible-playbook 2.19.11
    # with community.mysql 5.0.2 on a MySQL 8.4 server.
    private SUCCESS_KEY_ORDER = %w[
      changed server_engine connector_name connector_version
      version databases settings global_status engines
      users users_info master_status slave_hosts slave_status failed
    ]

    # Every subset name Ansible's `filter:` accepts, in the order Ansible's own
    # self.info dict declares (and therefore emits) them.
    private SUBSETS = %w[
      version databases settings global_status engines
      users users_info master_status slave_hosts slave_status
    ]

    # mysql.user column types whose wire representation this vendored
    # driver cannot always read raw (the base "not supported read" raise
    # covers the blob family and JSON on every server, ENUM on MySQL 8's
    # binary protocol, and LONGTEXT on MariaDB): each is selected through
    # LEFT(col, 8192), which the server returns as a plain VARCHAR
    # (VarString) on both engines. (8192, not 65535: MySQL reports a
    # string-function result longer than a TEXT field's byte capacity as
    # LONGTEXT on the wire again, which is exactly the type the wrap is
    # escaping.) Every wrapped type is part of Ansible's
    # SELECT * FROM mysql.user output, so wrapping - not dropping - is
    # what matches real; the wrapped values (password hashes, enum Y/N
    # flags, user attributes JSON) are far under the bound in practice,
    # and a value that would be truncated has no MySQL-side equivalent
    # this driver could read anyway.
    private UNREADABLE_COLUMN_TYPES = {
      "tinytext", "text", "mediumtext", "longtext",
      "tinyblob", "blob", "mediumblob", "longblob", "json",
      "enum", "set",
    }

    # The Ansible module's merged argument_spec (community.mysql's
    # mysql_common_argument_spec + mysql_info's own update) in
    # declaration order - values are the spec's aliases.
    SPEC = {
      "login_user"        => [] of String,
      "login_password"    => [] of String,
      "login_host"        => [] of String,
      "login_port"        => [] of String,
      "login_unix_socket" => [] of String,
      "config_file"       => [] of String,
      "connect_timeout"   => [] of String,
      "client_cert"       => ["ssl_cert"],
      "client_key"        => ["ssl_key"],
      "ca_cert"           => ["ssl_ca"],
      "check_hostname"    => [] of String,
      "login_db"          => [] of String,
      "filter"            => [] of String,
      "exclude_fields"    => [] of String,
      "return_empty_dbs"  => [] of String,
    }

    INT_PARAMS  = {"login_port", "connect_timeout"}
    BOOL_PARAMS = {"check_hostname", "return_empty_dbs"}

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      filters = parse_filter(@params["filter"]?)
      unknown = filters.reject { |entry| SUBSETS.includes?(entry.lstrip('!')) }
      excluded_fields = parse_filter(@params["exclude_fields"]?)

      # mysql_info.py fails with mysql_driver_fail_msg when neither PyMySQL
      # nor MySQLdb imports, after its filter handling and before the
      # connection attempt.
      if err = PluginHelpers::MysqlConnection.mysql_driver_missing_result(@vars)
        return err
      end

      uri = PluginHelpers::MysqlConnection.build_uri(
        host: @params["login_host"]?,
        port: @params["login_port"]?,
        user: @params["login_user"]?,
        password: @params["login_password"]?,
        unix_socket: @params["login_unix_socket"]?,
        config_file: @params["config_file"]? || "~/.my.cnf",
        # mysql_info.py passes login_db to mysql_connect like every other
        # module in the collection: the connect itself selects it, so an
        # unknown database fails there (live-verified: real refuses with
        # the connection wrapper, not a successful info dump) even though
        # none of the collectors below address a table in it.
        db: @params["login_db"]?,
        tls: PluginHelpers::MysqlConnection.tls_options(@params),
        connect_timeout: @params["connect_timeout"]?,
      )

      wanted = resolve_filter(filters.reject { |entry| unknown.includes?(entry) })

      engine_name = "MySQL"
      # Real names the PYTHON connector it actually used (its own
      # get_connector_* helpers, called before the connection attempt): this
      # engine talks to the server with its own MySQL wire implementation,
      # but the identity callers see - in the registered result and in the
      # connection-failure message - must be the one real would report on
      # this host, so it comes from that host's interpreter.
      connector = PluginHelpers::MysqlConnection.connector_identity(@vars)
      result = PluginResult.new(changed: false, failed: false, msg: "",
        server_engine: engine_name,
        connector_name: connector.name,
        connector_version: connector.version,
        key_order: SUCCESS_KEY_ORDER)

      # Upstream's mysql_connect warns about the MySQLdb connector before
      # get_server_implementation warns about MariaDB, and get_info emits its
      # per-filter warnings last; all three land in the same `warnings` list
      # in that record order.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)

      # PyMySQL opens ca_cert/client_cert inside Connection.__init__,
      # BEFORE its own connect_timeout range check and before the socket
      # dial, so absent or unreadable TLS material fails the task with the
      # bare OSError text rather than a refusal (or the range message).
      tls = PluginHelpers::MysqlConnection.tls_options(@params)
      if tls_error = PluginHelpers::MysqlConnection.tls_file_error(tls)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.info_connection_failed_result(@params, @vars, connector,
            detail_override: tls_error))
      end

      # PyMySQL fails a connect_timeout outside (0, 31536000] from its own
      # __init__ range check, before any socket exists; the shard would
      # otherwise drop such a value and hang for the OS's connect timeout
      # (see MysqlConnection.connect_timeout_out_of_range?).
      if PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(@params)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.info_connection_failed_result(@params, @vars,
            PluginHelpers::MysqlConnection.connector_identity(@vars),
            detail_override: PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG))
      end

      PluginHelpers::MysqlConnection.open(uri) do |connection|
        version = server_version(connection)
        engine_name = implementation_of(connection)
        result.extra["server_engine"] = JSON::Any.new(engine_name)
        PluginHelpers::MysqlConnection.add_mariadb_warning(result, version)

        # Ansible's module.warn for every filter element that isn't a known
        # subset name (mysql_info.py's get_info, which runs after the
        # connection): the element is ignored and the warning rides on the
        # result, after `failed`.
        unless unknown.empty?
          texts = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
          texts += unknown.map { |entry| JSON::Any.new("filter element: #{entry} is not allowable, ignored") }
          result.extra["warnings"] = JSON::Any.new(texts)
        end

        collect(connection, wanted, excluded_fields) do |name, value|
          result.extra[name] = value
        end
      end

      result
    rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
      # mysql_info.py builds its "unable to connect" fail_json after
      # mysql_connect raised, so the connector warn (already recorded by
      # module.warn inside mysql_connect) rides this failure result there -
      # a rejected login included.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
        PluginHelpers::MysqlConnection.info_connect_failed_result(@params, @vars, ex,
          PluginHelpers::MysqlConnection.connector_identity(@vars)))
    rescue ex : MySql::Connection::PacketError
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(PluginHelpers::DbErrors.query_failed(ex, "MySQL"))
    end

    # Ansible's get_server_implementation: a server that identifies itself
    # as MariaDB is the only thing it ever calls MariaDB.
    private def implementation_of(db : DB::Database) : String
      server_version(db).downcase.includes?("mariadb") ? "MariaDB" : "MySQL"
    end

    private def server_version(db : DB::Database) : String
      first = rows(db, "SELECT VERSION() AS version").first?
      first ? (first["version"]?.try(&.as_s?) || "") : ""
    end

    # Every row of *sql* as a {column => typed value} Hash, with the column
    # types preserved the way Ansible's DictCursor preserves them: a NULL
    # stays null, a DATETIME/DATE arrives as the driver's Time, a DECIMAL
    # as a float, an integer as an int. A text-only view cannot tell a
    # NULL from "", and real's collectors convert those types differently
    # (__convert left None alone; the JSON encoder renders datetime with
    # a "T"). See MysqlInfoConvert.
    private def rows(db : DB::Database, sql : String) : Array(Hash(String, JSON::Any))
      rows = [] of Hash(String, JSON::Any)
      db.query(sql) do |result_set|
        # crystal-db's default is a prepared statement, so the shard's
        # binary-protocol ResultSet is the runtime type - the one carrying
        # the column specs the conversions below need.
        columns = result_set.as(MySql::ResultSet).columns
        result_set.each do
          row = {} of String => JSON::Any
          columns.each { |column| row[column.name] = typed_cell(result_set, column) }
          rows << row
        end
      end
      rows
    end

    # MySQL's column-definition flag for an UNSIGNED integer; the binary
    # protocol carries the value in the same width, so a value past the
    # signed type's range arrives negative and has to be widened back.
    private UNSIGNED_FLAG = 0x20_u16

    # MySQL's protocol type code for DECIMAL/NUMERIC (the driver reads it
    # as Float64, which real receives as decimal.Decimal).
    private NEWDECIMAL_TYPE_CODE = 0xf6_u8

    # One column read with its MySQL type intact, in the JSON form the
    # driver's Python equivalent would hand real's __convert.
    private def typed_cell(result_set : DB::ResultSet, column : MySql::ColumnSpec) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
      case value = result_set.read
      when Nil   then JSON::Any.new(nil)
      when Time  then JSON::Any.new(PluginHelpers::MysqlInfoConvert.iso_time(value, column.column_type_code))
      when Bytes then JSON::Any.new(String.new(value))
      when Int8
        column.flags.bits_set?(UNSIGNED_FLAG) && value < 0 ? JSON::Any.new(value.unsafe_as(UInt8).to_i64) : JSON::Any.new(value.to_i64)
      when Int16
        column.flags.bits_set?(UNSIGNED_FLAG) && value < 0 ? JSON::Any.new(value.unsafe_as(UInt16).to_i64) : JSON::Any.new(value.to_i64)
      when Int32
        column.flags.bits_set?(UNSIGNED_FLAG) && value < 0 ? JSON::Any.new(value.unsafe_as(UInt32).to_i64) : JSON::Any.new(value.to_i64)
      when Int64
        if column.flags.bits_set?(UNSIGNED_FLAG) && value < 0
          JSON::Any.new(Krikri.bigint_sentinel(value.unsafe_as(UInt64).to_s))
        else
          JSON::Any.new(value)
        end
        # __convert turns a Python float into int() (truncation) but keeps
        # a Decimal as float(); MySQL's DECIMAL/NEWDECIMAL is the Decimal
        # path, FLOAT/DOUBLE the float one.
      when Float32 then JSON::Any.new(value.to_f64.to_i64)
      when Float64 then JSON::Any.new(column.column_type_code == NEWDECIMAL_TYPE_CODE ? value : value.to_i64)
      when String  then JSON::Any.new(value)
      else              JSON::Any.new(value.to_s)
      end
    end

    # A dict key as JSON can carry it (Python's json.dumps stringifies a
    # non-string key; None becomes "null").
    private def key_text(value : JSON::Any?) : String
      case raw = value.try(&.raw)
      when Nil     then "null"
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then PluginHelpers::MysqlInfoConvert.python_float_text(raw)
      when Bool    then raw ? "True" : "False"
      else              raw.to_s
      end
    end

    # The `filter:` value as Ansible's own list argument spec sees it: a YAML
    # list or a comma-separated string, either way a list of subset names
    # (Ansible's argspec coerces a plain string into one too). Real strips
    # every ELEMENT but keeps an empty one - `filter: ""` is one unknown
    # name (and warns about it), never "no filter".
    private def parse_filter(raw : String?) : Array(String)
      # An omitted `filter:` param must not warn; only an explicit empty
      # string is one unknown name (real ansible-core 2.21.6, issue #3306).
      return [] of String if raw.nil?
      text = raw.strip
      # A literal YAML list (see the mysql_info entries in
      # playbook_parser/module_params.cr) and
      # a list that reaches the plugin through a variable or templated args
      # (`filter: "{{ flt }}"`) both arrive as JSON array text; only a
      # scalar string is comma-split. Keeping the two apart is what stops
      # an element like "version,databases" from being split in two.
      if text.starts_with?('[')
        begin
          return Array(JSON::Any).from_json(text).map { |item| filter_element(item).strip }
        rescue JSON::ParseException
        end
      end
      text.split(',').map(&.strip)
    end

    # elements='str' (check_type_str) applied to one list member, then the
    # strip real's list comprehension applies.
    private def filter_element(value : JSON::Any) : String
      # A parser-marked non-string list member ("nonmember:<json>") keeps
      # its native type on the wire; check_type_str sees that type.
      if text = value.as_s?
        if native = Krikri.non_string_member_scalar(text)
          value = native
        end
      end
      case raw = value.raw
      when String      then raw
      when Nil         then ""
      when Bool        then raw ? "True" : "False"
      when Int64       then raw.to_s
      when Float64     then PluginHelpers::MysqlInfoConvert.python_float_text(raw)
      when Array, Hash then PluginHelpers::MysqlInfoConvert.python_repr(value)
      else                  raw.to_s
      end
    end

    # Ansible's own filter handling (mysql_info.py's get_info): `!name`
    # entries are exclusions, plain names are inclusions, and any
    # inclusion at all makes the exclusions irrelevant. With no filter
    # every subset is collected, in self.info declaration order.
    private def resolve_filter(filters : Array(String)) : Array(String)
      return SUBSETS.dup if filters.empty?

      includes = filters.reject { |entry| entry.starts_with?("!") }.map(&.lstrip('!')).select { |entry| SUBSETS.includes?(entry) }
      excludes = filters.select(&.starts_with?("!")).map(&.lstrip('!')).select { |entry| SUBSETS.includes?(entry) }

      return SUBSETS.select { |subset| includes.includes?(subset) } if includes.present?
      SUBSETS.reject { |subset| excludes.includes?(subset) }
    end

    # Runs each wanted subset's collector, in SUBSETS order, and hands
    # each result to the block - real builds the dict in that same order,
    # which is what the registered key order shows.
    private def collect(db : DB::Database, wanted : Array(String), excluded_fields : Array(String), &) : Nil
      collectors = {
        "global_status" => ->(connection : DB::Database) { collect_global_status(connection) },
        "databases"     => ->(connection : DB::Database) { collect_databases(connection, excluded_fields) },
        "engines"       => ->(connection : DB::Database) { collect_engines(connection) },
        "users"         => ->(connection : DB::Database) { collect_users(connection) },
        "users_info"    => ->(connection : DB::Database) { collect_users_info(connection) },
        "master_status" => ->(connection : DB::Database) { collect_master_status(connection) },
        "slave_hosts"   => ->(connection : DB::Database) { collect_slave_hosts(connection) },
        "slave_status"  => ->(connection : DB::Database) { collect_slave_status(connection) },
      }

      wanted.each do |name|
        # Real collects `settings` whenever `version` is wanted too (its
        # __get_global_variables reads one SHOW GLOBAL VARIABLES for
        # both), but only ever REPORTS the subset the filter kept.
        if name == "version" || name == "settings"
          variables = global_variables(db)
          yield "version", fetch_version(variables) if name == "version"
          yield "settings", JSON::Any.new(variables) if name == "settings"
          next
        end
        next unless collector = collectors[name]?
        yield name, collector.call(db)
      end
    end

    private def collect_global_status(db : DB::Database) : JSON::Any
      status = {} of String => JSON::Any
      rows(db, "SHOW GLOBAL STATUS").each do |row|
        status[key_text(row["Variable_name"]?)] = convert(row["Value"]?)
      end
      JSON::Any.new(status)
    end

    # Ansible's `exclude_fields:` (mysql_info.py's __get_databases): it drops
    # the named per-database fields from the emitted dict AND from the
    # query itself, so an excluded field costs nothing to collect. Only
    # `db_size` and `db_table_count` are supported; anything else is
    # silently ignored (live-verified: `exclude_fields: bogus_field`
    # emits no warning and returns the full dict). `size` is emitted
    # first, then `tables`, exactly as Ansible's create_db_info builds it -
    # and a database whose every field is excluded gets an empty dict.
    private def collect_databases(db : DB::Database, excluded_fields : Array(String)) : JSON::Any
      databases = {} of String => JSON::Any
      want_size = !excluded_fields.includes?("db_size")
      want_tables = !excluded_fields.includes?("db_table_count")

      columns = ["table_schema AS name"]
      columns << "SUM(data_length + index_length) AS size" if want_size
      columns << "COUNT(table_name) AS tables" if want_tables
      sql = "SELECT #{columns.join(", ")} FROM information_schema.TABLES GROUP BY table_schema"

      rows(db, sql).each do |row|
        databases[key_text(row["name"]?)] = database_entry(row["size"]?, row["tables"]?, want_size, want_tables)
      end

      if true?(@params["return_empty_dbs"]?)
        rows(db, "SHOW DATABASES").each do |row|
          databases[key_text(row["Database"]?)] ||= database_entry(nil, nil, want_size, want_tables)
        end
      end

      JSON::Any.new(databases)
    end

    private def database_entry(size : JSON::Any?, tables : JSON::Any?, want_size : Bool = true, want_tables : Bool = true) : JSON::Any
      entry = {} of String => JSON::Any
      # create_db_info runs int() over each aggregate: SUM's DECIMAL is
      # truncated to an int and a database the grouped query never
      # returned (return_empty_dbs only) has no aggregate at all, which
      # Ansible reads as 0.
      entry["size"] = JSON::Any.new(PluginHelpers::MysqlInfoConvert.sql_int(size)) if want_size
      entry["tables"] = JSON::Any.new(PluginHelpers::MysqlInfoConvert.sql_int(tables)) if want_tables
      JSON::Any.new(entry)
    end

    private def collect_engines(db : DB::Database) : JSON::Any
      engines = {} of String => JSON::Any
      rows(db, "SHOW ENGINES").each do |row|
        engine = row["Engine"]?
        next unless engine
        entry = {} of String => JSON::Any
        row.each do |column, value|
          # The engine name itself is the dict key, not a field (real
          # skips the `Engine` column explicitly), and SHOW ENGINES
          # reports NULL for the columns an engine does not support -
          # Ansible passes those NULLs straight through, and never runs
          # __convert over them.
          next if column == "Engine"
          entry[column] = value
        end
        engines[key_text(engine)] = JSON::Any.new(entry)
      end
      JSON::Any.new(engines)
    end

    # mysql.user's own columns, every one of them Ansible's
    # SELECT * FROM mysql.user reports (see UNREADABLE_COLUMN_TYPES for
    # the LEFT() wrapping).
    private def user_rows(db : DB::Database) : Array(Hash(String, JSON::Any))
      # information_schema.COLUMNS's own VARCHAR columns come over the
      # wire as MYSQL_TYPE_VARCHAR, which this driver cannot read raw -
      # LEFT() rewrites both as readable VAR_STRINGs (same trick as the
      # wrapped mysql.user columns below).
      column_types = db.query_all(
        "SELECT COLUMN_NAME, LEFT(DATA_TYPE, 64) AS DATA_TYPE FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = 'mysql' AND TABLE_NAME = 'user'",
        as: {String, String}
      )

      # Ansible's users collector runs SELECT * FROM mysql.user, whose first
      # two columns are Host and User; keep that leading order and
      # information_schema's own order for the rest.
      select_columns = ["`Host`", "`User`"]
      column_types.each do |column, data_type|
        next if column == "Host" || column == "User"
        if UNREADABLE_COLUMN_TYPES.includes?(data_type)
          select_columns << "LEFT(`#{column}`, 8192) AS `#{column}`"
        else
          select_columns << "`#{column}`"
        end
      end
      rows(db, "SELECT #{select_columns.join(", ")} FROM mysql.user")
    end

    private def collect_users(db : DB::Database) : JSON::Any
      users = {} of String => JSON::Any
      user_rows(db).each do |row|
        host = row["Host"]?.try(&.as_s?) || ""
        user = row["User"]?.try(&.as_s?) || ""
        attributes = {} of String => JSON::Any
        row.each do |column, value|
          next if column == "Host" || column == "User"
          attributes[column] = convert(value)
        end
        by_host = (users[host]?.try(&.as_h?) || {} of String => JSON::Any)
        by_host[user] = JSON::Any.new(attributes)
        users[host] = JSON::Any.new(by_host)
      end
      JSON::Any.new(users)
    end

    # mysql_info.py's __get_users_info: one entry per account, built from
    # the account row plus SHOW GRANTS, the plugin/authentication_string
    # pair, the TLS requirements and (on MariaDB) the ACCOUNT LOCK flag.
    private def collect_users_info(db : DB::Database) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
      entries = [] of JSON::Any
      mariadb = implementation_of(db) == "MariaDB"
      user_rows(db).each do |row|
        user = row["User"]?.try(&.as_s?) || ""
        host = row["Host"]?.try(&.as_s?) || ""
        # MariaDB roles have no host, and real's privileges_get switches
        # to its role form (no @host) for exactly that shape.
        is_role = mariadb && host.empty?
        privileges = privileges_for(db, user, host, is_role)
        next if privileges.empty?

        strings = [] of String
        privileges.each do |target, privs|
          # Real skips a grant of exactly PROXY(+GRANT): it cannot
          # round-trip through a GRANT statement.
          priv_set = privs.to_set
          next if priv_set == Set{"PROXY", "GRANT"} || priv_set == Set{"PROXY"}
          strings << "#{target}:#{privs.join(",")}"
        end
        # Real removes only the FIRST *.*:USAGE occurrence.
        if strings.size > 1
          if usage_at = strings.index("*.*:USAGE")
            strings.delete_at(usage_at)
          end
        end
        next if strings.empty?

        entry = {} of String => JSON::Any
        entry["name"] = JSON::Any.new(user)
        entry["host"] = JSON::Any.new(host)
        entry["priv"] = JSON::Any.new(strings.join("/"))
        if limits = resource_limits(row)
          entry["resource_limits"] = limits
        end
        if tls = tls_requires(db, row, user, host, mariadb)
          entry["tls_requires"] = tls
        end
        if auth = existing_authentication(db, user, host, mariadb)
          entry["plugin"] = JSON::Any.new(auth[0])
          entry["plugin_hash_string"] = JSON::Any.new(auth[1])
        end
        # mysql_info.py only asks for the lock state when the account row
        # carries an is_role flag saying it is not a role; MySQL's
        # mysql.user has no such column at all.
        if !is_role && row["is_role"]?.try(&.as_s?) == "N"
          entry["locked"] = JSON::Any.new(locked?(db, user, host))
        end
        entries << JSON::Any.new(entry)
      end
      JSON::Any.new(entries)
    end

    # privileges_get: every SHOW GRANTS line parsed and accumulated per
    # target, in the order the server printed them (an account with both
    # static and dynamic privileges has two lines for *.*).
    private def privileges_for(db : DB::Database, user : String, host : String, mariadb_role : Bool) : Hash(String, Array(String))
      sql = if mariadb_role
              "SHOW GRANTS FOR #{PluginHelpers::SqlQuoting.quote_str(user)}"
            else
              "SHOW GRANTS FOR #{PluginHelpers::SqlQuoting.quote_str(user)}@#{PluginHelpers::SqlQuoting.quote_str(host)}"
            end
      privileges = Hash(String, Array(String)).new { |hash, key| hash[key] = [] of String }
      rows(db, sql).each do |grant_row|
        grant = PluginHelpers::MysqlPrivileges.parse_show_grants_line(key_text(grant_row.values.first?))
        next unless grant
        # mysql_info's own unquote_db_table strips single quotes as well
        # as the backticks parse_show_grants_line already removed.
        privileges[grant.target.delete('\'')].concat(grant.privileges.to_a)
      end
      privileges
    end

    # Real drops a resource limit whose value is 0, and the whole key
    # when nothing is left. MariaDB's extra MAX_STATEMENT_TIME is not
    # reported: real leaves its Decimal unconverted and Ansible's JSON
    # encoder then fails the task ("Value of unknown type:
    # <class 'decimal.Decimal'>"), a real crash not reproduced here.
    private def resource_limits(row : Hash(String, JSON::Any)) : JSON::Any?
      limits = {} of String => JSON::Any
      {"MAX_QUERIES_PER_HOUR"     => "max_questions",
       "MAX_UPDATES_PER_HOUR"     => "max_updates",
       "MAX_CONNECTIONS_PER_HOUR" => "max_connections",
       "MAX_USER_CONNECTIONS"     => "max_user_connections"}.each do |label, column|
        value = row[column]?.try(&.as_i64?)
        next unless value
        next if value == 0
        limits[label] = JSON::Any.new(value)
      end
      limits.empty? ? nil : JSON::Any.new(limits)
    end

    # get_existing_authentication: the account's plugin and hash string.
    # MariaDB unions the legacy `password` column with
    # `authentication_string` (before 10.4 the two could disagree); the
    # longtext columns are LEFT()-wrapped so this driver can read them.
    # nil when the account has no row, exactly like real's empty list.
    private def existing_authentication(db : DB::Database, user : String, host : String, mariadb : Bool) : {String, String}?
      sql =
        if mariadb
          if host.empty?
            "SELECT plugin, LEFT(auth, 8192) AS auth FROM (" \
            "SELECT plugin, password AS auth FROM mysql.user WHERE user = ? " \
            "UNION SELECT plugin, authentication_string AS auth FROM mysql.user WHERE user = ?" \
            ") x GROUP BY plugin, auth"
          else
            "SELECT plugin, LEFT(auth, 8192) AS auth FROM (" \
            "SELECT plugin, password AS auth FROM mysql.user WHERE user = ? AND host = ? " \
            "UNION SELECT plugin, authentication_string AS auth FROM mysql.user WHERE user = ? AND host = ?" \
            ") x GROUP BY plugin, auth"
          end
        else
          "SELECT plugin, LEFT(authentication_string, 8192) AS auth FROM mysql.user " \
          "WHERE user = #{host.empty? ? "?" : "? AND host = ?"} GROUP BY plugin, authentication_string"
        end

      args = if mariadb
               host.empty? ? [user, user] : [user, host, user, host]
             else
               host.empty? ? [user] : [user, host]
             end
      auth_rows = db.query_all(sql, args: args, as: {String?, String?})
      first = auth_rows.first?
      first ? {first[0] || "", first[1] || ""} : nil
    end

    # get_tls_requires. MariaDB reads the dedicated mysql.user columns;
    # MySQL parses the REQUIRE clause out of SHOW CREATE USER exactly
    # like real's regex + shlex.split (which zips consecutive tokens into
    # key/value pairs, so "CIPHER 'x' AND ISSUER 'y'" really is the odd
    # dict it looks like).
    private def tls_requires(db : DB::Database, row : Hash(String, JSON::Any), user : String, host : String, mariadb : Bool) : JSON::Any?
      requires = mariadb ? mariadb_tls_requires(row) : mysql_tls_requires(show_create_user(db, user, host))
      requires
    end

    private def mariadb_tls_requires(row : Hash(String, JSON::Any)) : JSON::Any? # ameba:disable Metrics/CyclomaticComplexity
      ssl_type = row["ssl_type"]?.try(&.as_s?) || ""
      cipher = row["ssl_cipher"]?.try(&.as_s?) || ""
      issuer = row["x509_issuer"]?.try(&.as_s?) || ""
      subject = row["x509_subject"]?.try(&.as_s?) || ""
      return nil if ssl_type.empty? && cipher.empty? && issuer.empty? && subject.empty?

      requires = {} of String => JSON::Any
      requires["SSL"] = JSON::Any.new(nil) if ssl_type == "ANY"
      requires["X509"] = JSON::Any.new(nil) if ssl_type == "X509"
      requires["CIPHER"] = JSON::Any.new(cipher) unless cipher.empty?
      requires["ISSUER"] = JSON::Any.new(issuer) unless issuer.empty?
      requires["SUBJECT"] = JSON::Any.new(subject) unless subject.empty?
      JSON::Any.new(requires)
    end

    # implementations/mysql/user.py's get_tls_requires, verbatim: the text
    # between REQUIRE and PASSWORD (or the end), then None/SSL/X509 by
    # prefix, else shlex.split zipped into pairs.
    private def mysql_tls_requires(create_user : String) : JSON::Any?
      match = /(?<=\bREQUIRE\b)(.*?)(?=(?:\bPASSWORD\b|$))/.match(create_user)
      requires = match ? match[0].strip : ""
      return nil if requires.starts_with?("NONE")
      return JSON::Any.new({"SSL" => JSON::Any.new(nil)}) if requires.starts_with?("SSL")
      return JSON::Any.new({"X509" => JSON::Any.new(nil)}) if requires.starts_with?("X509")

      tokens = shlex_split(requires)
      return nil if tokens.empty?

      parsed = {} of String => JSON::Any
      tokens.each_slice(2) do |pair|
        next unless pair.size == 2
        parsed[pair[0]] = JSON::Any.new(pair[1])
      end
      parsed.empty? ? nil : JSON::Any.new(parsed)
    end

    # Python's shlex.split with its default (posix) rules: whitespace
    # separates tokens, single quotes are literal, double quotes keep
    # backslash escapes, and a backslash escapes the next character
    # outside quotes. SHOW CREATE USER only ever emits quoted identifiers
    # here, so the common shapes are what this has to match.
    private def shlex_split(text : String) : Array(String)
      tokens = [] of String
      token = String::Builder.new
      token_started = false
      quote = nil
      escape = false
      text.each_char do |char|
        if escape
          token << char
          escape = false
        elsif char == '\\' && quote != '\''
          escape = true
          token_started = true
        elsif quote
          if char == quote
            quote = nil
          else
            token << char
          end
        elsif char == '\'' || char == '"'
          quote = char
          token_started = true
        elsif char.whitespace?
          if token_started
            tokens << token.to_s
            token = String::Builder.new
            token_started = false
          end
        else
          token << char
          token_started = true
        end
      end
      tokens << token.to_s if token_started
      tokens
    end

    # SHOW CREATE USER's text: real joins the first row's values.
    private def show_create_user(db : DB::Database, user : String, host : String) : String
      first = rows(db, "SHOW CREATE USER #{PluginHelpers::SqlQuoting.quote_str(user)}@#{PluginHelpers::SqlQuoting.quote_str(host)}").first?
      return "" unless first
      first.values.compact_map(&.as_s?).join
    end

    # user_is_locked: "ACCOUNT LOCK" anywhere past the start of the
    # SHOW CREATE USER text real reads.
    private def locked?(db : DB::Database, user : String, host : String) : Bool
      text = show_create_user(db, user, host)
      (index = text.index("ACCOUNT LOCK")) ? index > 0 : false
    end

    private def collect_master_status(db : DB::Database) : JSON::Any
      status = {} of String => JSON::Any
      rows(db, replication_command(db, "SHOW MASTER STATUS")).each do |row|
        row.each { |column, value| status[column] = convert(value) }
      end
      JSON::Any.new(status)
    end

    private def collect_slave_hosts(db : DB::Database) : JSON::Any
      hosts = {} of String => JSON::Any
      rows(db, replication_command(db, "SHOW SLAVE HOSTS")).each do |row|
        server_id = row["Server_id"]?
        next unless server_id
        entry = {} of String => JSON::Any
        row.each { |column, value| entry[column] = convert(value) unless column == "Server_id" }
        hosts[key_text(server_id)] = JSON::Any.new(entry)
      end
      JSON::Any.new(hosts)
    end

    # Real nests a replica's status by source host, port and user (one
    # SHOW SLAVE STATUS row holds only one of each), keying on the
    # Master_* column names on old servers and Source_* on MySQL 8.0.22+,
    # and drops those six key columns from the nested status itself.
    private SLAVE_STATUS_KEY_COLUMNS = {
      "Master_Host", "Master_Port", "Master_User",
      "Source_Host", "Source_Port", "Source_User",
    }

    private def collect_slave_status(db : DB::Database) : JSON::Any
      status = {} of String => JSON::Any
      rows(db, replication_command(db, "SHOW SLAVE STATUS")).each do |raw_row|
        host = key_text(raw_row["Master_Host"]? || raw_row["Source_Host"]?)
        port = key_text(raw_row["Master_Port"]? || raw_row["Source_Port"]?)
        user = key_text(raw_row["Master_User"]? || raw_row["Source_User"]?)
        row = {} of String => JSON::Any
        raw_row.each do |column, value|
          next if SLAVE_STATUS_KEY_COLUMNS.includes?(column)
          row[column] = convert(value)
        end
        by_host = status[host]?.try(&.as_h?) || {} of String => JSON::Any
        by_port = by_host[port]?.try(&.as_h?) || {} of String => JSON::Any
        by_port[user] = JSON::Any.new(row)
        by_host[port] = JSON::Any.new(by_port)
        status[host] = JSON::Any.new(by_host)
      end
      JSON::Any.new(status)
    end

    private def replication_command(db : DB::Database, command : String) : String
      PluginHelpers::MysqlCommandResolver.resolve(command, implementation_of(db), server_version(db))
    end

    # Ansible's __convert (see MysqlInfoConvert.convert): a numeric string
    # becomes an int - unbounded, via the bigint wire marker - and anything
    # else is left alone.
    private def convert(value : JSON::Any?) : JSON::Any
      value ? PluginHelpers::MysqlInfoConvert.convert(value) : JSON::Any.new(nil)
    end

    private def collect_settings(db : DB::Database) : JSON::Any
      JSON::Any.new(global_variables(db))
    end

    private def global_variables(db : DB::Database) : Hash(String, JSON::Any)
      settings = {} of String => JSON::Any
      rows(db, "SHOW GLOBAL VARIABLES").each do |row|
        settings[key_text(row["Variable_name"]?)] = convert(row["Value"]?)
      end
      settings
    end

    private def collect_version(db : DB::Database) : JSON::Any
      fetch_version(db)
    end

    # AnsibleModule setup order for this spec (no required /
    # mutually-exclusive / choices constraints): type conversion per
    # param in spec declaration order, then unsupported params last
    # (arg_spec.py's ArgumentSpecValidator appends UnsupportedError
    # after everything else, and the module surfaces errors[0]).
    private def validate_arguments : PluginResult?
      SPEC.each_key do |param|
        value = @params[param]?
        next unless value
        if INT_PARAMS.includes?(param) && !int_convertible?(value)
          return int_type_error(param, value)
        end
        if BOOL_PARAMS.includes?(param) && !bool_convertible?(value)
          return bool_type_error(param, value)
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.mysql.mysql_info", unsupported, SPEC)
      end

      nil
    end

    private def fetch_version(db : DB::Database) : JSON::Any
      JSON::Any.new(PluginHelpers::MysqlInfoVersion.parse(db.query_one("SELECT VERSION()", as: String)))
    end

    # Ansible parses the version out of the `version` SETTING, not a
    # SELECT VERSION() round trip - same string, one fewer query.
    private def fetch_version(variables : Hash(String, JSON::Any)) : JSON::Any
      JSON::Any.new(PluginHelpers::MysqlInfoVersion.parse(variables["version"]?.try(&.as_s) || ""))
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MysqlInfoPlugin.new(config)
plugin.run
