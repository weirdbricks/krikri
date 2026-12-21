#!/usr/bin/env crystal

require "json"
require "base64"
require "pg"
require "compress/gzip"
require "xz"
require "bz2"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/postgresql_connection"
require "../src/krikri/plugin_helpers/postgresql_deprecations"
require "../src/krikri/plugin_helpers/postgresql_errors"
require "../src/krikri/plugin_helpers/postgresql_input_check"
require "../src/krikri/plugin_helpers/postgresql_python"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # PostgreSQL database plugin - compatible with
  # community.postgresql.postgresql_db.
  #
  # Talks to the server directly over PostgreSQL's own wire protocol
  # (via will/crystal-pg) and shells out to pg_dump/psql/pg_restore for
  # state dump/restore. Supports present/absent state management
  # (owner, template, encoding, LC_COLLATE/LC_CTYPE, ICU locale/provider,
  # tablespace, conn_limit, comment, force drop), the deprecated rename
  # state, check mode matching the real module's db_matches/db_exists/
  # rename_db paths, trust_input screening, maintenance_db, session_role
  # and the real module's exact result shapes and error wording.
  class PostgresqlDbPlugin < BasePlugin
    RENAME_WARNING = "The rename choice of the state option is deprecated and will be removed " \
                     "in version 5.0.0. Use the community.postgresql.postgresql_query module instead."

    STATE_CHOICES = %w[absent dump present rename restore]

    # Ansible's exit_json(changed=..., db=db, executed_commands=[...])
    # (postgresql_db.py:887) - the registered result carries the db name and
    # the SQL statements actually run, and `failed: false` is backfilled by
    # _return_formatted after the module's own kwargs, hence its position.
    SUCCESS_KEY_ORDER = %w[changed db executed_commands failed]

    @last_db_sql = ""
    @server_version : Int32? = nil

    private class NotSupportedDatabaseError < Exception
    end

    private class DatabaseQueryError < Exception
    end

    def finalize_result(result : PluginResult) : PluginResult
      result = add_rename_warning(result)
      PluginHelpers::PostgresqlDeprecations.finalize(result, @params, db_alias: false)
    end

    private def add_rename_warning(result : PluginResult) : PluginResult
      return result unless @params["state"]? == "rename"
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = existing.map(&.as_s?) || [] of String?
      unless texts.includes?(RENAME_WARNING)
        existing = existing + [JSON::Any.new(RENAME_WARNING)]
        result.extra["warnings"] = JSON::Any.new(existing)
      end
      result
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      name = @params["name"]? || @params["db"]?
      unless name
        return failure("missing required arguments: db")
      end

      state = @params["state"]? || "present"
      unless STATE_CHOICES.includes?(state)
        return failure("value of state must be one of: absent, dump, present, rename, restore, got: #{state}")
      end

      unless trust_input_enabled?
        if msg = check_input_failure(name)
          return failure(msg)
        end
      end

      if state == "rename"
        if err = validate_rename(name)
          return err
        end
      end

      raw_connection = state == "dump" || state == "restore"
      unless raw_connection
        if gate = PluginHelpers::PostgresqlConnection.psycopg2_gate
          return gate
        end
      end

      target = (@params["target"]? || "")
      if target.empty?
        target = File.expand_path("#{name}.sql", Dir.current)
        target = expand_home(target)
      end

      return run_dump_or_restore(state, name, target) if raw_connection

      begin
        if state == "present" || state == "absent" || state == "rename"
          return run_database_operation(state, name, target)
        end
        failure("value of state must be one of: absent, dump, present, rename, restore, got: #{state}")
      rescue ex : NotSupportedDatabaseError
        failure(ex.message || "")
      rescue ex : DatabaseQueryError
        failure(ex.message || "")
      rescue ex : DB::ConnectionRefused
        PluginHelpers::DbErrors.pg_connection_failed(ex, @params)
      rescue ex : PQ::PQError
        failure("Database query failed: #{PluginHelpers::PostgresqlErrors.format(ex, @last_db_sql)}")
      end
    end

    private def failure(msg : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg)
    end

    private def bool_param(key : String, default : Bool) : Bool
      raw = @params[key]?
      return default if raw.nil? || raw.empty? && !@params.has_key?(key)
      return default if raw.nil?
      true?(raw, default)
    end

    private def trust_input_enabled? : Bool
      bool_param("trust_input", true)
    end

    private def check_input_failure(name : String) : String?
      values = [
        json_string(@params["owner"]?),
        json_string(@params["conn_limit"]?),
        json_string(@params["encoding"]?),
        JSON::Any.new(name),
        json_string(@params["template"]?),
        json_string(@params["tablespace"]?),
        json_string(@params["session_role"]?),
        json_string(@params["comment"]?),
      ]
      PluginHelpers::PostgresqlInputCheck.error(values)
    end

    private def json_string(value : String?) : JSON::Any
      value ? JSON::Any.new(value) : JSON::Any.new(nil)
    end

    private def validate_rename(name : String) : PluginResult?
      target = @params["target"]? || ""
      if target.empty?
        return failure("The \"target\" option must be defined when the \"rename\" option is used.")
      end
      if name == target
        return failure("The \"name/db\" option and the \"target\" option cannot be the same.")
      end
      maintenance_db = @params["maintenance_db"]? || "postgres"
      if maintenance_db == name
        return failure("The \"maintenance_db\" option and the \"name/db\" option cannot be the same.")
      end
      nil
    end

    private def expand_home(path : String) : String
      return path unless path.starts_with?("~/")
      home = ENV["HOME"]?
      home ? File.join(home, path[2..]) : path
    end

    private def run_database_operation(state : String, name : String, target : String) : PluginResult
      login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
      maintenance_db = @params["maintenance_db"]? || "postgres"
      uri = PluginHelpers::PostgresqlConnection.build_uri(
        host: login[:host],
        port: login[:port],
        user: login[:user] || "postgres",
        password: login[:password],
        unix_socket: login[:unix_socket],
        dbname: maintenance_db,
        sslmode: login[:ssl_mode],
        ca_cert: login[:ca_cert],
        ssl_cert: login[:ssl_cert],
        ssl_key: login[:ssl_key],
        connect_params: PluginHelpers::PostgresqlConnection.connect_params(@params),
      )
      PluginHelpers::PostgresqlConnection.open(uri, @params) do |db|
        if cp_error = PluginHelpers::PostgresqlConnection.apply_connect_params(db, @params)
          next failure(cp_error)
        end
        if role_failure = apply_session_role(db)
          next role_failure
        end
        check_mode = true?(@params["_ansible_check_mode"]?)
        if check_mode
          check_mode_result(db, state, name, target)
        else
          real_mode_result(db, state, name, target)
        end
      end
    end

    private def apply_session_role(db : DB::Database) : PluginResult?
      role = @params["session_role"]?
      return nil if role.nil? || role.empty?
      begin
        db.exec %(SET ROLE "#{role}")
      rescue ex : PQ::PQError
        return failure("Could not switch role: #{PluginHelpers::PostgresqlErrors.format(ex, %(SET ROLE "#{role}"))}")
      end
      nil
    end

    private def check_mode_result(db : DB::Database, state : String, name : String, target : String) : PluginResult
      changed = case state
                when "absent"
                  db_exists(db, name)
                when "present"
                  !db_matches(db, name)
                when "rename"
                  rename_db(db, name, target, true)
                else
                  false
                end
      # rename_db's failure paths raise DatabaseQueryError-wrapped
      # failures elsewhere; the boolean result here is a normal exit_json.
      db_result(changed, name, [] of String)
    rescue ex : RenameFailure
      failure(ex.message || "")
    end

    private def real_mode_result(db : DB::Database, state : String, name : String, target : String) : PluginResult
      commands = [] of String
      changed = case state
                when "absent"
                  ensure_absent(db, name, commands)
                when "present"
                  ensure_present(db, name, commands)
                when "rename"
                  rename_db(db, name, target, false, commands)
                else
                  false
                end
      db_result(changed, name, commands)
    rescue ex : RenameFailure
      failure(ex.message || "")
    end

    private def db_result(changed : Bool, name : String, executed : Array(String)) : PluginResult
      PluginResult.new(changed: changed, failed: false, db: name,
        executed_commands: executed, failed_flag: true,
        key_order: SUCCESS_KEY_ORDER)
    end

    private class RenameFailure < Exception
    end

    private def db_exists(db : DB::Database, name : String) : Bool
      rows = query_rows(db, "SELECT datname FROM pg_database WHERE datname = $1", name)
      rows.size == 1
    end

    private def query_rows(db : DB::Database, sql : String, *args) : Array(Hash(String, JSON::Any))
      @last_db_sql = sql
      db.query_all(sql, *args) do |result_set|
        row = Hash(String, JSON::Any).new
        result_set.column_count.times do |i|
          row[result_set.column_name(i)] = db_scalar_json(result_set.read)
        end
        row
      end
    rescue ex : PQ::PQError
      raise DatabaseQueryError.new("Database query failed: #{PluginHelpers::PostgresqlErrors.format(ex, sql)}")
    end

    private def query_row(db : DB::Database, sql : String, *args) : Hash(String, JSON::Any)?
      query_rows(db, sql, *args).first?
    end

    private def db_scalar_json(value) : JSON::Any
      case value
      when Nil, Bool, Int, Float, String then JSON::Any.new(value)
      when JSON::PullParser              then JSON::Any.new(value)
      when JSON::Any                     then value
      else                                    JSON::Any.new(value.to_s)
      end
    end

    private def exec_sql(db : DB::Database, sql : String) : Nil
      @last_db_sql = sql
      db.exec sql
    rescue ex : PQ::PQError
      raise DatabaseQueryError.new("Database query failed: #{PluginHelpers::PostgresqlErrors.format(ex, sql)}")
    end

    private def server_version(db : DB::Database) : Int32
      cached = @server_version
      return cached if cached
      value = begin
        db.scalar("SHOW server_version_num").to_s.to_i
      rescue ex : PQ::PQError
        raise DatabaseQueryError.new("Database query failed: #{PluginHelpers::PostgresqlErrors.format(ex, "SHOW server_version_num")}")
      end
      @server_version = value
      value
    end

    private def ensure_absent(db : DB::Database, name : String, commands : Array(String)) : Bool
      return false unless db_exists(db, name)
      force = bool_param("force", false)
      query = %(DROP DATABASE "#{name}")
      if force
        if server_version(db) >= 130000
          query = %(DROP DATABASE "#{name}" WITH (FORCE))
        else
          exec_sql(db, "UPDATE pg_database SET datallowconn = false WHERE datname = #{sql_literal(name)}")
          exec_sql(db, "SELECT pg_terminate_backend(pg_stat_activity.pid) FROM pg_stat_activity " \
                       "WHERE pg_stat_activity.datname = #{sql_literal(name)} AND pid <> pg_backend_pid()")
        end
      end
      commands << query
      exec_sql(db, query)
      true
    end

    private def ensure_present(db : DB::Database, name : String, commands : Array(String)) : Bool
      if db_exists(db, name)
        db_update(db, name, commands)
      else
        db_create(db, name, commands)
      end
    end

    record DbInfo,
      owner : String,
      encoding : String,
      encoding_id : Int32?,
      lc_collate : String,
      lc_ctype : String,
      icu_locale : String?,
      locale_provider : String?,
      conn_limit : Int32,
      tablespace : String,
      comment : String?

    private def get_db_info(db : DB::Database, name : String) : DbInfo?
      version = server_version(db)
      query = if version >= 170000
                "SELECT rolname AS owner, " \
                "pg_encoding_to_char(encoding) AS encoding, encoding AS encoding_id, " \
                "datcollate AS lc_collate, datctype AS lc_ctype, datlocale AS icu_locale, " \
                "CASE datlocprovider WHEN 'c' THEN 'libc' WHEN 'i' THEN 'icu' END AS locale_provider, " \
                "pg_database.datconnlimit AS conn_limit, spcname AS tablespace, " \
                "pg_catalog.shobj_description(pg_database.oid, 'pg_database') AS comment " \
                "FROM pg_database " \
                "JOIN pg_roles ON pg_roles.oid = pg_database.datdba " \
                "JOIN pg_tablespace ON pg_tablespace.oid = pg_database.dattablespace " \
                "WHERE datname = $1"
              elsif version >= 150000
                "SELECT rolname AS owner, " \
                "pg_encoding_to_char(encoding) AS encoding, encoding AS encoding_id, " \
                "datcollate AS lc_collate, datctype AS lc_ctype, daticulocale AS icu_locale, " \
                "CASE datlocprovider WHEN 'c' THEN 'libc' WHEN 'i' THEN 'icu' END AS locale_provider, " \
                "pg_database.datconnlimit AS conn_limit, spcname AS tablespace, " \
                "pg_catalog.shobj_description(pg_database.oid, 'pg_database') AS comment " \
                "FROM pg_database " \
                "JOIN pg_roles ON pg_roles.oid = pg_database.datdba " \
                "JOIN pg_tablespace ON pg_tablespace.oid = pg_database.dattablespace " \
                "WHERE datname = $1"
              else
                "SELECT rolname AS owner, " \
                "pg_encoding_to_char(encoding) AS encoding, encoding AS encoding_id, " \
                "datcollate AS lc_collate, datctype AS lc_ctype, " \
                "null::char AS icu_locale, null::text AS locale_provider, " \
                "pg_database.datconnlimit AS conn_limit, spcname AS tablespace, " \
                "pg_catalog.shobj_description(pg_database.oid, 'pg_database') AS comment " \
                "FROM pg_database " \
                "JOIN pg_roles ON pg_roles.oid = pg_database.datdba " \
                "JOIN pg_tablespace ON pg_tablespace.oid = pg_database.dattablespace " \
                "WHERE datname = $1"
              end
      row = query_row(db, query, name)
      return nil unless row
      DbInfo.new(
        owner: row["owner"].as_s,
        encoding: row["encoding"].as_s,
        encoding_id: row["encoding_id"].as_i?,
        lc_collate: row["lc_collate"].as_s,
        lc_ctype: row["lc_ctype"].as_s,
        icu_locale: row["icu_locale"].as_s?,
        locale_provider: row["locale_provider"].as_s?,
        conn_limit: row["conn_limit"].as_i,
        tablespace: row["tablespace"].as_s,
        comment: row["comment"].as_s?,
      )
    end

    private def get_encoding_id(db : DB::Database, encoding : String) : Int32?
      row = query_row(db, "SELECT pg_char_to_encoding($1) AS encoding_id;", encoding)
      row.try(&.["encoding_id"]?).try(&.as_i?)
    end

    private def db_matches(db : DB::Database, name : String) : Bool # ameba:disable Metrics/CyclomaticComplexity
      return false unless db_exists(db, name)
      info = get_db_info(db, name) || return true
      current_comment = info.comment || ""
      if (encoding = @params["encoding"]?) && !encoding.empty?
        return false if get_encoding_id(db, encoding) != info.encoding_id
      end
      if (lc_collate = @params["lc_collate"]?) && !lc_collate.empty?
        return false if lc_collate != info.lc_collate
      end
      if (lc_ctype = @params["lc_ctype"]?) && !lc_ctype.empty?
        return false if lc_ctype != info.lc_ctype
      end
      if (icu_locale = @params["icu_locale"]?) && !icu_locale.empty?
        return false if icu_locale != info.icu_locale
      end
      if (locale_provider = @params["locale_provider"]?) && !locale_provider.empty?
        return false if locale_provider != info.locale_provider
      end
      if (owner = @params["owner"]?) && !owner.empty?
        return false if owner != info.owner
      end
      conn_limit = @params["conn_limit"]? || ""
      if !conn_limit.empty? && conn_limit != info.conn_limit.to_s
        return false
      end
      if (tablespace = @params["tablespace"]?) && !tablespace.empty?
        return false if tablespace != info.tablespace
      end
      comment = @params["comment"]?
      if !comment.nil? && comment != current_comment
        return false
      end
      true
    end

    private def db_create(db : DB::Database, name : String, commands : Array(String)) : Bool # ameba:disable Metrics/CyclomaticComplexity
      fragments = [%(CREATE DATABASE "#{name}")]
      if (owner = @params["owner"]?) && !owner.empty?
        fragments << %(OWNER "#{owner}")
      end
      if (template = @params["template"]?) && !template.empty?
        fragments << %(TEMPLATE "#{template}")
      end
      if (encoding = @params["encoding"]?) && !encoding.empty?
        fragments << "ENCODING #{sql_literal(encoding)}"
      end
      if (lc_collate = @params["lc_collate"]?) && !lc_collate.empty?
        fragments << "LC_COLLATE #{sql_literal(lc_collate)}"
      end
      if (lc_ctype = @params["lc_ctype"]?) && !lc_ctype.empty?
        fragments << "LC_CTYPE #{sql_literal(lc_ctype)}"
      end
      icu_supported = server_version(db) >= 150000
      if icu_supported && (icu_locale = @params["icu_locale"]?) && !icu_locale.empty?
        fragments << "ICU_LOCALE #{sql_literal(icu_locale)}"
      end
      if icu_supported && (locale_provider = @params["locale_provider"]?) && !locale_provider.empty?
        fragments << "LOCALE_PROVIDER #{sql_literal(locale_provider)}"
      end
      if (tablespace = @params["tablespace"]?) && !tablespace.empty?
        fragments << %(TABLESPACE "#{tablespace}")
      end
      if (conn_limit = @params["conn_limit"]?) && !conn_limit.empty?
        fragments << "CONNECTION LIMIT #{conn_limit}"
      end
      query = fragments.join(" ")
      commands << query
      exec_sql(db, query)
      if (comment = @params["comment"]?) && !comment.empty?
        set_comment(db, name, comment, commands)
      end
      true
    end

    private def db_update(db : DB::Database, name : String, commands : Array(String)) : Bool # ameba:disable Metrics/CyclomaticComplexity
      info = get_db_info(db, name) || return false
      if (encoding = @params["encoding"]?) && !encoding.empty? &&
         get_encoding_id(db, encoding) != info.encoding_id
        raise NotSupportedDatabaseError.new(
          "Changing database encoding is not supported. Current encoding: #{info.encoding}")
      end
      if (lc_collate = @params["lc_collate"]?) && !lc_collate.empty? &&
         lc_collate != info.lc_collate
        raise NotSupportedDatabaseError.new(
          "Changing LC_COLLATE is not supported. Current LC_COLLATE: #{info.lc_collate}")
      end
      if (lc_ctype = @params["lc_ctype"]?) && !lc_ctype.empty? &&
         lc_ctype != info.lc_ctype
        raise NotSupportedDatabaseError.new(
          "Changing LC_CTYPE is not supported." \
          "Current LC_CTYPE: #{info.lc_ctype}")
      end
      if (icu_locale = @params["icu_locale"]?) && !icu_locale.empty? &&
         icu_locale != info.icu_locale
        raise NotSupportedDatabaseError.new(
          "Changing ICU_LOCALE is not supported." \
          "Current ICU_LOCALE: #{info.icu_locale.nil? ? "None" : info.icu_locale}")
      end
      if (locale_provider = @params["locale_provider"]?) && !locale_provider.empty? &&
         locale_provider != info.locale_provider
        raise NotSupportedDatabaseError.new(
          "Changing LOCALE_PROVIDER is not supported." \
          "Current LOCALE_PROVIDER: #{info.locale_provider.nil? ? "None" : info.locale_provider}")
      end

      changed = false
      current_comment = info.comment || ""
      if (owner = @params["owner"]?) && !owner.empty? && owner != info.owner
        query = %(ALTER DATABASE "#{name}" OWNER TO "#{owner}")
        commands << query
        exec_sql(db, query)
        changed = true
      end
      conn_limit = @params["conn_limit"]? || ""
      if !conn_limit.empty? && conn_limit != info.conn_limit.to_s
        query = %(ALTER DATABASE "#{name}" CONNECTION LIMIT #{conn_limit})
        commands << query
        exec_sql(db, query)
        changed = true
      end
      if (tablespace = @params["tablespace"]?) && !tablespace.empty? && tablespace != info.tablespace
        query = %(ALTER DATABASE "#{name}" SET TABLESPACE "#{tablespace}")
        commands << query
        exec_sql(db, query)
        changed = true
      end
      comment = @params["comment"]?
      if !comment.nil? && comment != current_comment
        set_comment(db, name, comment, commands)
        changed = true
      end
      changed
    end

    private def set_comment(db : DB::Database, name : String, comment : String, commands : Array(String)) : Nil
      query = %(COMMENT ON DATABASE "#{name}" IS #{sql_literal(comment)})
      commands << query
      exec_sql(db, query)
    end

    private def rename_db(db : DB::Database, name : String, target : String, check_mode : Bool, commands : Array(String)? = nil) : Bool
      source_db = db_exists(db, name)
      target_db = db_exists(db, target)
      if source_db && target_db
        raise RenameFailure.new("Both the source and the target databases exist.")
      end
      if !source_db && target_db
        return false
      end
      if !source_db && !target_db
        raise RenameFailure.new("The source and the target databases do not exist.")
      end
      return true if check_mode
      query = %(ALTER DATABASE "#{name}" RENAME TO "#{target}")
      if list = commands
        list << query
      end
      exec_sql(db, query)
      true
    end

    private def sql_literal(text : String) : String
      PluginHelpers::PostgresqlPython.sql_literal(JSON::Any.new(text))
    end

    # ---- dump / restore -------------------------------------------------

    PG_RESTORE_FORMATS = {".tar" => "t", ".pgc" => "c", ".dir" => "d"}
    RESTORE_FORMATS    = {".tar" => "Tar", ".pgc" => "Custom", ".dir" => "Directory"}

    private def run_dump_or_restore(state : String, name : String, target : String) : PluginResult
      if true?(@params["_ansible_check_mode"]?)
        return db_result(false, name, [] of String)
      end
      state == "dump" ? run_dump(name, target) : run_restore(name, target)
    end

    # The command-line connection flags real's login_flags() emits:
    # --dbname only when db/prefix requested, --host only when a host (or
    # unix socket via get_conn_params) was set, --port always (argspec
    # default 5432), --username always (argspec default postgres).
    private def login_flags(db_name : String?, db_prefix : Bool = true, role : Bool = false) : String
      flags = String.build do |io|
        if db_name && !db_name.empty?
          io << (db_prefix ? " --dbname=" : " ") << PluginHelpers::PostgresqlPython.shlex_quote(db_name)
        end
        login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
        host = login[:unix_socket] || login[:host]
        if host && !host.empty?
          io << " --host=" << host
        end
        port = login[:port] || "5432"
        io << " --port=" << port
        user = login[:user] || "postgres"
        io << " --username=" << user
        if role && (session_role = @params["session_role"]?) && !session_role.empty?
          io << " --role=" << PluginHelpers::PostgresqlPython.shlex_quote(session_role)
        end
      end
      flags
    end

    private def resolve_required_binary(name : String) : String?
      find_required_binary(name)
    end

    private def binary_failure(name : String) : PluginResult
      failure(missing_executable_message(name))
    end

    # Runs a shell command through remote_exec, staging the password in
    # a 0600 .pgpass file when given; returns the tool's streams/status.
    # The display command (what real reports as `cmd`/`executed_commands`)
    # is built separately and never contains the password.
    private def run_pg_command(display_cmd : String) : NamedTuple(exit_code: Int32, stdout: String, stderr: String)
      exec_cmd = pgpass_wrapped(display_cmd)
      res = remote_exec(exec_cmd)
      {exit_code: res[:exit_code], stdout: res[:stdout].to_s, stderr: res[:stderr].to_s}
    end

    private def pgpass_wrapped(cmd : String) : String
      shell_cmd = "/bin/sh -c #{PluginHelpers::PostgresqlPython.shlex_quote(cmd)}"
      password = @params["login_password"]?
      return shell_cmd if password.nil? || password.empty?
      line = pgpass_line(password)
      encoded = Base64.strict_encode(line)
      "__krikri_pgpass=$(mktemp); " \
      "printf %s #{PluginHelpers::PostgresqlPython.shlex_quote(encoded)} | base64 -d > \"$__krikri_pgpass\"; " \
      "chmod 600 \"$__krikri_pgpass\"; export PGPASSFILE=\"$__krikri_pgpass\"; " \
      "#{shell_cmd}; __krikri_rc=$?; rm -f \"$__krikri_pgpass\"; exit $__krikri_rc"
    end

    private def pgpass_line(password : String) : String
      escape = ->(field : String) { field.gsub(/\\|:/) { |char| "\\#{char}" } }
      login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
      host = login[:unix_socket] || login[:host] || "localhost"
      port = login[:port] || "5432"
      user = login[:user] || "postgres"
      "#{escape.call(host)}:#{port}:*:#{escape.call(user)}:#{escape.call(password)}"
    end

    private def dump_success(result : NamedTuple(exit_code: Int32, stdout: String, stderr: String), cmd : String, commands : Array(String)) : PluginResult
      res = PluginResult.new(changed: true, failed: false, msg: result[:stdout],
        include_empty_msg: true,
        stderr: result[:stderr], rc: result[:exit_code], cmd: cmd, executed_commands: commands,
        failed_flag: true,
        key_order: %w[changed msg stderr rc cmd executed_commands failed])
      res
    end

    private def raw_failure(msg : String, stdout : String, rc : Int32, cmd : String) : PluginResult
      PluginResult.new(changed: false, failed: true, msg: msg,
        stdout: stdout, rc: rc, cmd: cmd,
        key_order: %w[failed msg stdout rc cmd])
    end

    private def run_dump(name : String, target : String) : PluginResult
      pg_dump = resolve_required_binary("pg_dump")
      return binary_failure("pg_dump") unless pg_dump
      ext = File.extname(target)
      comp, missing = compression_program(target)
      return binary_failure(missing) if missing
      if comp
        return run_compressed_dump(pg_dump, name, target, comp)
      end

      cmd = "#{pg_dump}#{login_flags(name, db_prefix: false, role: true)}"
      if letter = PG_RESTORE_FORMATS[ext]?
        cmd += " --format=#{letter}"
      end
      if extra = @params["dump_extra_args"]?
        cmd += " #{extra} " unless extra.empty?
      end
      opts = @params["target_opts"]? || ""
      cmd += " #{opts} " unless opts.empty?
      if PG_RESTORE_FORMATS.has_key?(ext)
        cmd += ext == ".dir" ? " -f #{shlex_quote(target)}" : " > #{shlex_quote(target)}"
      else
        cmd += " > #{shlex_quote(target)}"
      end
      commands = [cmd]
      result = run_pg_command(cmd)
      if result[:exit_code] != 0
        raw_failure(result[:stderr], result[:stdout], result[:exit_code], cmd)
      else
        dump_success(result, cmd, commands)
      end
    end

    private def compression_program(target : String) : {NamedTuple(name: String, path: String)?, String?}
      ext = File.extname(target)
      name = case ext
             when ".gz"  then "gzip"
             when ".bz2" then "bzip2"
             when ".xz"  then "xz"
             else             return {nil, nil}
             end
      bin = if name == "gzip" && (pigz = resolve_optional_binary("pigz"))
              pigz
            else
              resolve_required_binary(name)
            end
      return {nil, name} unless bin
      found = {name: name, path: bin}
      {found, nil}
    end

    private def resolve_optional_binary(name : String) : String?
      find_required_binary(name)
    end

    private def run_compressed_dump(pg_dump : String, name : String, target : String, comp : {name: String, path: String}) : PluginResult
      # Real streams pg_dump through a fifo so the shell returns pg_dump's
      # own exit status; mirror that command shape with a private fifo.
      fifo = create_fifo
      unless fifo
        return failure("Failed to create fifo for compressed dump")
      end
      begin
        base_cmd = "#{pg_dump}#{login_flags(name, db_prefix: false, role: true)}"
        if letter = PG_RESTORE_FORMATS[File.extname(target)]?
          base_cmd += " --format=#{letter}"
        end
        if extra = @params["dump_extra_args"]?
          base_cmd += " #{extra} " unless extra.empty?
        end
        opts = @params["target_opts"]? || ""
        base_cmd += " #{opts} " unless opts.empty?
        cmd = "#{comp[:path]} <#{fifo} > #{shlex_quote(target)} & #{base_cmd} >#{fifo}"
        res = run_pg_command(cmd)
        if res[:exit_code] != 0
          raw_failure(res[:stderr], res[:stdout], res[:exit_code], cmd)
        else
          dump_success(res, cmd, [cmd])
        end
      ensure
        File.delete?(fifo)
      end
    end

    private def create_fifo : String?
      path = File.join(Dir.tempdir, "krikri-pg-fifo-#{Process.pid}-#{Random.new.rand(1_000_000)}")
      res = remote_exec("mkfifo #{shlex_quote(path)} && echo #{shlex_quote(path)}")
      res[:exit_code] == 0 ? path : nil
    end

    private def shlex_quote(text : String) : String
      PluginHelpers::PostgresqlPython.shlex_quote(text)
    end

    private def run_restore(name : String, target : String) : PluginResult
      ext = File.extname(target)
      comp_name = {".gz" => "zcat", ".bz2" => "bzcat", ".xz" => "xzcat"}[ext]?
      if comp_name
        return run_compressed_restore(name, target, comp_name)
      end

      pg_restore = false
      if RESTORE_FORMATS.has_key?(ext)
        binary = resolve_required_binary("pg_restore")
        return binary_failure("pg_restore") unless binary
        pg_restore = true
      else
        binary = resolve_required_binary("psql")
        return binary_failure("psql") unless binary
      end
      cmd = "#{binary}#{login_flags(name, role: pg_restore)}"
      if ext == ".sql"
        cmd += " --file=#{target}"
      elsif fmt = RESTORE_FORMATS[ext]?
        cmd += " --format=#{fmt}"
      end
      cmd += target_opts_clause
      if pg_restore && (ext == ".dir" || ext == ".pgc")
        cmd += " #{shlex_quote(target)}"
      elsif ext != ".sql"
        cmd += " < #{shlex_quote(target)}"
      end
      commands = [cmd]
      result = run_pg_command(cmd)
      if result[:exit_code] != 0
        raw_failure(result[:stderr], result[:stdout], result[:exit_code], cmd)
      else
        dump_success(result, cmd, commands)
      end
    end

    private def target_opts_clause : String
      opts = @params["target_opts"]? || ""
      opts.empty? ? "" : " #{opts} "
    end

    private def run_compressed_restore(name : String, target : String, comp_name : String) : PluginResult
      comp_path = resolve_required_binary(comp_name)
      return binary_failure(comp_name) unless comp_path
      pg_restore = RESTORE_FORMATS.has_key?(File.extname(target))
      binary = pg_restore ? resolve_required_binary("pg_restore") : resolve_required_binary("psql")
      return binary_failure(pg_restore ? "pg_restore" : "psql") unless binary
      cmd = "#{binary}#{login_flags(name, role: pg_restore)}"
      if fmt = RESTORE_FORMATS[File.extname(target)]?
        cmd += " --format=#{fmt}"
      end
      cmd += target_opts_clause
      if pg_restore && (File.extname(target) == ".dir" || File.extname(target) == ".pgc")
        cmd += " #{shlex_quote(target)}"
      end
      # Decompress to a temporary file first so the compressor's own
      # failure is visible, matching real's p1.returncode check.
      tmp = File.join(Dir.tempdir, "krikri-pg-restore-#{Process.pid}-#{Random.new.rand(1_000_000)}.sql")
      begin
        p1 = remote_exec("#{comp_path} #{shlex_quote(target)} > #{shlex_quote(tmp)}")
        if p1[:exit_code] != 0
          return raw_failure(python_bytes_repr(p1[:stderr].to_s), "", p1[:exit_code], "cmd: ****")
        end
        full_cmd = "#{cmd} < #{shlex_quote(tmp)}"
        res = run_pg_command(full_cmd)
        stderr = res[:stderr]
        if res[:exit_code] != 0
          raw_failure(python_bytes_repr(stderr), "", res[:exit_code], "cmd: ****")
        else
          dump_success({exit_code: res[:exit_code], stdout: "", stderr: stderr}, "cmd: ****", ["cmd: ****"])
        end
      ensure
        File.delete?(tmp)
      end
    end

    # Python repr() of a bytes object (the compressed-restore path returns
    # Popen's bytes stderr through fail_json, whose str(bytes) is this).
    private def python_bytes_repr(text : String) : String
      "b" + PluginHelpers::DbErrors.python_str_repr(text)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::PostgresqlDbPlugin.new(config)
plugin.run
