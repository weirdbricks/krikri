#!/usr/bin/env crystal

require "json"
require "pg"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/postgresql_connection"
require "../src/krikri/plugin_helpers/postgresql_deprecations"
require "../src/krikri/plugin_helpers/postgresql_errors"
require "../src/krikri/plugin_helpers/postgresql_input_check"
require "../src/krikri/plugin_helpers/postgresql_password_verifier"
require "../src/krikri/plugin_helpers/postgresql_python"
require "../src/krikri/plugin_helpers/postgresql_role_flags"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # PostgreSQL user (role) plugin - compatible with
  # community.postgresql.postgresql_user.
  #
  # Manages roles through the wire protocol like the real module manages
  # them through psycopg2: create/alter/drop, idempotent password
  # verifier comparison, role_attr_flags, encrypted/expires/conn_limit,
  # comment, configuration/reset_unspecified_configuration/
  # quote_configuration_values, fail_on_user, PUBLIC's special-case
  # refusals, trust_input screening, session_role and check mode. SQL
  # statement templates in `queries` and all result/error wordings mirror
  # ansible-core 2.21.6 + community.postgresql 4.2.0.
  class PostgresqlUserPlugin < BasePlugin
    ROLE_ATTR_COLUMNS = %w[rolsuper rolinherit rolcreaterole rolcreatedb rolcanlogin rolreplication rolbypassrls]

    # Ansible's exit_json(**kw) with kw = dict(user=user) then
    # kw['user_removed'], kw['changed'], kw['queries']
    # (postgresql_user.py:919, 955/965, 975-976) - `failed: false` is
    # backfilled by the controller after the module's own kwargs.
    SUCCESS_KEY_ORDER = %w[user user_removed changed queries failed]

    private class OperationFailure < Exception
    end

    private class InvalidFlagsFailure < Exception
    end

    private class ModuleCrash < Exception
    end

    # community.postgresql's shared connection spec still ACCEPTS its
    # deprecated aliases, and Ansible warns about each one the task uses
    # (both on stderr and in the registered result's trailing
    # `deprecations` list) - see PluginHelpers::PostgresqlDeprecations.
    def finalize_result(result : PluginResult) : PluginResult
      PluginHelpers::PostgresqlDeprecations.finalize(result, @params, db_alias: true)
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      name = @params["name"]? || @params["user"]?
      unless name
        return failure("missing required arguments: user")
      end

      state = @params["state"]? || "present"
      unless state == "present" || state == "absent"
        return failure("value of state must be one of: absent, present, got: #{state}")
      end

      configuration = parse_configuration
      unless trust_input_enabled?
        if msg = check_input_failure(name, configuration)
          return failure(msg)
        end
      end

      if gate = PluginHelpers::PostgresqlConnection.psycopg2_gate
        return gate
      end

      begin
        run_with_connection(name, state, configuration)
      rescue ex : OperationFailure
        failure(ex.message || "")
      rescue ex : InvalidFlagsFailure
        failure(ex.message || "")
      rescue ex : PluginHelpers::SqlQuoting::SQLParseError
        failure(ex.message || "")
      rescue ex : ModuleCrash
        PluginResult.module_crash(ex.message || "")
      rescue ex : DB::ConnectionRefused
        PluginHelpers::DbErrors.pg_connection_failed(ex, @params)
      rescue ex : PQ::PQError
        failure(PluginHelpers::PostgresqlErrors.format(ex))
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

    private def parse_configuration : Hash(String, JSON::Any)
      raw = @params["configuration"]?
      return {} of String => JSON::Any if raw.nil? || raw.strip.empty?
      parsed = JSON.parse(raw)
      parsed.as_h? || {} of String => JSON::Any
    rescue JSON::ParseException
      {} of String => JSON::Any
    end

    private def check_input_failure(name : String, configuration : Hash(String, JSON::Any)) : String?
      values = [
        JSON::Any.new(name),
        json_string(@params["password"]?),
        json_string(@params["expires"]?),
        json_string(@params["role_attr_flags"]? || ""),
        json_string(@params["comment"]?),
        json_string(@params["session_role"]?),
        json_string(@params["comment"]?),
        JSON::Any.new(configuration),
      ]
      PluginHelpers::PostgresqlInputCheck.error(values)
    end

    private def json_string(value : String?) : JSON::Any
      value ? JSON::Any.new(value) : JSON::Any.new(nil)
    end

    private def run_with_connection(name : String, state : String, configuration : Hash(String, JSON::Any)) : PluginResult
      login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
      login_db = @params["login_db"]? || @params["db"]?
      login_db = nil if login_db && login_db.empty?
      user = login[:user] || "postgres"
      uri = PluginHelpers::PostgresqlConnection.build_uri(
        host: login[:host],
        port: login[:port],
        user: user,
        password: login[:password],
        unix_socket: login[:unix_socket],
        dbname: login_db || user,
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
        run_role_operation(db, name, state, configuration)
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

    private def run_role_operation(db : DB::Database, name : String, state : String, configuration : Hash(String, JSON::Any)) : PluginResult
      check_mode = true?(@params["_ansible_check_mode"]?)
      password = @params["password"]?
      encrypted = bool_param("encrypted", true)
      expires = @params["expires"]?
      conn_limit = parse_int_or_nil(@params["conn_limit"]?)
      role_flags_raw = @params["role_attr_flags"]? || ""
      comment = @params["comment"]?
      no_password_changes = bool_param("no_password_changes", false)
      fail_on_user = bool_param("fail_on_user", bool_param("fail_on_role", true))

      result = nil.as(PluginResult?)
      db.transaction do |tx|
        conn = tx.connection
        server_version = server_version(conn)
        sanitize_configuration(configuration)

        flags_string = parse_role_flags(role_flags_raw, server_version)

        queries = [] of String
        kw_user_removed = nil.as(Bool?)
        changed = false

        if state == "present"
          changed = present_user(conn, db, name, password, flags_string, encrypted, expires,
            no_password_changes, conn_limit, comment, configuration, queries)
        else
          outcome = absent_user(conn, name, check_mode, fail_on_user, queries)
          case outcome
          when :not_found
            changed = false
          when :dropped
            changed = true
            kw_user_removed = true
          when :removed_failed
            changed = false
            kw_user_removed = false
          when :failed
            raise OperationFailure.new(@operation_error || "Unable to remove user")
          end
        end

        if check_mode
          tx.rollback
        end

        result = user_result(name, changed, queries, kw_user_removed)
      end
      result || failure("unable to manage user")
    end

    @operation_error : String? = nil

    private def parse_int_or_nil(value : String?) : Int32?
      return nil if value.nil? || value.empty?
      value.to_i32?
    end

    # Real sanitizes configuration values (escaping single quotes) with
    # quote_configuration_values (default true), and rejects keys holding
    # quotes. Values are expected to be strings; a non-string value raises
    # AttributeError in real's `.replace` call (an uncaught module crash).
    private def sanitize_configuration(configuration : Hash(String, JSON::Any)) : Nil
      quote_values = bool_param("quote_configuration_values", true)
      return unless quote_values
      configuration.each do |key, value|
        if key.includes?('"') || key.includes?('\'')
          raise OperationFailure.new("The key of a configuration may not contain single or double quotes")
        end
        unless value.as_s?
          raise OperationFailure.new("Task failed: Module failed: 'int' object has no attribute 'replace'")
        end
        configuration[key] = JSON::Any.new(value.as_s.gsub("'", "''"))
      end
    end

    private def parse_role_flags(raw : String, server_version : Int32) : String
      flags = PluginHelpers::PostgresqlRoleFlags.parse(raw, server_version)
      PluginHelpers::PostgresqlRoleFlags.to_sql(flags)
    rescue ex : PluginHelpers::PostgresqlRoleFlags::InvalidFlagsError
      raise InvalidFlagsFailure.new(ex.message || "")
    end

    private def server_version(conn : DB::Connection) : Int32
      conn.scalar("SHOW server_version_num").to_s.to_i
    rescue ex : PQ::PQError
      raise OperationFailure.new(PluginHelpers::PostgresqlErrors.format(ex, "SHOW server_version_num"))
    end

    private def user_result(
      name : String, changed : Bool, queries : Array(String), user_removed : Bool? = nil,
    ) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, user: name, queries: queries,
        failed_flag: true, key_order: SUCCESS_KEY_ORDER)
      result.extra["user_removed"] = JSON::Any.new(user_removed) unless user_removed.nil?
      result
    end

    private def present_user(
      conn : DB::Connection, db : DB::Database, name : String, password : String?,
      flags_string : String, encrypted : Bool, expires : String?, no_password_changes : Bool,
      conn_limit : Int32?, comment : String?, configuration : Hash(String, JSON::Any),
      queries : Array(String),
    ) : Bool
      exists = user_exists(conn, name)
      changed = if exists
                  alter_user(conn, name, password, flags_string, encrypted, expires,
                    no_password_changes, conn_limit, queries)
                else
                  add_user(conn, name, password, flags_string, encrypted, expires, conn_limit, queries)
                end
      if !comment.nil?
        changed = add_comment(conn, name, comment, queries) || changed
      end
      changed = update_configuration(conn, name, configuration, queries) || changed
      changed
    end

    private def user_exists(conn : DB::Connection, name : String) : Bool
      return true if name == "PUBLIC"
      count = conn.query_one("SELECT count(*) FROM pg_roles WHERE rolname = $1", name, as: Int64)
      count > 0
    end

    # _pg_quote_user(): pre-quote a user without a leading/trailing quote so
    # dots survive pg_quote_identifier's role-level one-fragment rule, and
    # reject mismatched leading/trailing quotes.
    private def quote_user(user : String) : String
      raise PluginHelpers::SqlQuoting::SQLParseError.new("Identifier name unspecified or unquoted trailing dot") if user.empty?
      starts = user[0] == '"'
      ends = user[user.size - 1] == '"'
      if !starts && !ends
        return PluginHelpers::SqlQuoting.pg_quote_identifier(%("#{user}"), "role")
      end
      if starts != ends
        raise OperationFailure.new("The value of the user-field can't contain a double-quote in the end " \
                                   "if it doesn't start with one and vice-versa.")
      end
      PluginHelpers::SqlQuoting.pg_quote_identifier(user, "role")
    end

    private def encrypted_sql(encrypted : Bool) : String
      encrypted ? "ENCRYPTED" : "UNENCRYPTED"
    end

    private def add_user(
      conn : DB::Connection, name : String, password : String?, flags_string : String,
      encrypted : Bool, expires : String?, conn_limit : Int32?, queries : Array(String),
    ) : Bool
      quoted_user = quote_user(name)
      parts = ["CREATE USER #{quoted_user}"]
      if !password.nil? && !password.empty?
        parts << "WITH #{encrypted_sql(encrypted)}"
        parts << "PASSWORD %(password)s"
      end
      if !expires.nil?
        parts << "VALID UNTIL %(expires)s"
      end
      if !conn_limit.nil?
        parts << "CONNECTION LIMIT #{conn_limit}"
      end
      parts << flags_string
      template = parts.join(" ")
      queries << template
      sql = render_user_sql(template, password, expires)
      begin
        conn.exec(sql)
      rescue ex : PQ::PQError
        code = ex.field_message(:code) || ""
        if code.starts_with?("42") || code.starts_with?("21")
          raise OperationFailure.new(
            "Unable to add user with given requirement due to : #{PluginHelpers::PostgresqlErrors.format(ex, sql)}")
        else
          raise ModuleCrash.new(PluginHelpers::PostgresqlErrors.format(ex, sql).chomp)
        end
      end
      true
    end

    private def render_user_sql(template : String, password : String?, expires : String?) : String
      sql = template
      if password && !password.empty? && sql.includes?("%(password)s")
        sql = sql.gsub("%(password)s", PluginHelpers::PostgresqlPython.sql_literal(JSON::Any.new(password)))
      end
      if expires && !expires.empty? && sql.includes?("%(expires)s")
        sql = sql.gsub("%(expires)s", PluginHelpers::PostgresqlPython.sql_literal(JSON::Any.new(expires)))
      end
      sql
    end

    private def alter_user( # ameba:disable Metrics/CyclomaticComplexity
conn : DB::Connection, name : String, password : String?, flags_string : String,
                           encrypted : Bool, expires : String?, no_password_changes : Bool, conn_limit : Int32?,
                           queries : Array(String),) : Bool
      if name == "PUBLIC"
        if !password.nil?
          raise OperationFailure.new("cannot change the password for PUBLIC user")
        elsif flags_string != ""
          raise OperationFailure.new("cannot change the role_attr_flags for PUBLIC user")
        else
          return false
        end
      end

      if no_password_changes
        return alter_flags_only(conn, name, flags_string, queries) unless flags_string.empty?
        return false
      end

      has_changes = !password.nil? || flags_string != "" || !expires.nil? || !conn_limit.nil?
      return false unless has_changes

      current_flags = current_flags(conn, name)
      pwchanging = password.nil? ? false : password_should_change?(conn, name, password, encrypted)
      flags_changing = flags_differ?(current_flags || {} of String => Bool, parse_flags_hash(flags_string))
      expires_changing = !expires.nil? && expiration_differs?(conn, name, expires)
      conn_limit_changing = !conn_limit.nil? && conn_limit != current_conn_limit(conn, name)

      unless pwchanging || flags_changing || expires_changing || conn_limit_changing
        return false
      end

      quoted_user = quote_user(name)
      alter = ["ALTER USER #{quoted_user}"]
      if pwchanging
        if password && !password.empty?
          alter << "WITH #{encrypted_sql(encrypted)}"
          alter << "PASSWORD %(password)s"
        else
          alter << "WITH PASSWORD NULL"
        end
        alter << flags_string
      elsif flags_string != ""
        alter << "WITH #{flags_string}"
      end
      if !expires.nil?
        alter << "VALID UNTIL %(expires)s"
      end
      if !conn_limit.nil?
        alter << "CONNECTION LIMIT #{conn_limit}"
      end
      template = alter.join(" ")
      sql = render_user_sql(template, password, expires)
      begin
        conn.exec(sql)
      rescue ex : PQ::PQError
        code = ex.field_message(:code) || ""
        if code.starts_with?("0A") || code == "25006"
          raise OperationFailure.new(ex.field_message(:message) || ex.message)
        end
        raise ModuleCrash.new(PluginHelpers::PostgresqlErrors.format(ex, sql).chomp)
      end
      queries << template
      true
    end

    private def alter_flags_only(conn : DB::Connection, name : String, flags_string : String, queries : Array(String)) : Bool
      desired = parse_flags_hash(flags_string)
      existing = current_flags(conn, name) || {} of String => Bool
      return false unless flags_differ?(existing, desired)
      template = "ALTER USER #{quote_user(name)} WITH #{flags_string}"
      conn.exec(template)
      queries << template
      new_flags = current_flags(conn, name) || {} of String => Bool
      existing != new_flags
    end

    private def parse_flags_hash(flags_string : String) : Hash(String, Bool)
      result = Hash(String, Bool).new
      flags_string.split(' ').each do |token|
        next if token.empty?
        if token.starts_with?("NO")
          result[token[2..]] = false
        else
          result[token] = true
        end
      end
      result
    end

    private def flags_differ?(existing : Hash(String, Bool), desired : Hash(String, Bool)) : Bool
      desired.any? { |flag, value| existing[flag]? != value }
    end

    private def current_flags(conn : DB::Connection, name : String) : Hash(String, Bool)?
      columns = ROLE_ATTR_COLUMNS.join(", ")
      row = conn.query_one? "SELECT #{columns} FROM pg_roles WHERE rolname = $1", name,
        as: {Bool, Bool, Bool, Bool, Bool, Bool, Bool}
      return nil unless row
      {
        "SUPERUSER"   => row[0],
        "INHERIT"     => row[1],
        "CREATEROLE"  => row[2],
        "CREATEDB"    => row[3],
        "LOGIN"       => row[4],
        "REPLICATION" => row[5],
        "BYPASSRLS"   => row[6],
      }
    end

    private def current_conn_limit(conn : DB::Connection, name : String) : Int32?
      conn.query_one? "SELECT rolconnlimit FROM pg_roles WHERE rolname = $1", name, as: Int32?
    end

    # Real compares the desired timestamptz against pg_roles.rolvaliduntil
    # as Python datetimes (SQL NULL != any timestamp); PostgreSQL's own
    # IS NOT DISTINCT FROM comparison gives the same equality on the
    # server without a client-side timezone conversion round trip.
    private def expiration_differs?(conn : DB::Connection, name : String, expires : String) : Bool
      sql = "SELECT (SELECT rolvaliduntil FROM pg_roles WHERE rolname = $1) IS NOT DISTINCT FROM ($2::timestamptz)"
      begin
        !conn.query_one(sql, name, expires, as: Bool)
      rescue ex : PQ::PQError
        raise OperationFailure.new(PluginHelpers::PostgresqlErrors.format(ex, sql))
      end
    end

    private def password_should_change?(conn : DB::Connection, name : String, password : String, encrypted : Bool) : Bool
      current_password = begin
        conn.query_one?("SELECT rolpassword FROM pg_authid WHERE rolname = $1", name, as: String?)
      rescue
        return true
      end
      server_encryption = begin
        conn.scalar("SHOW password_encryption").as(String)
      rescue
        "scram-sha-256"
      end
      PluginHelpers::PostgresqlPasswordVerifier.needs_change?(
        current_password, password, name, server_encryption,
        encrypted ? "ENCRYPTED" : "UNENCRYPTED")
    end

    # Real's add_comment(): reads shobj_description, normalizes NULL to
    # '', and only issues COMMENT ON ROLE when the value differs. Runs
    # inside the transaction even in check mode (rolled back at the end)
    # and always appends the mogrified statement to executed_queries.
    private def add_comment(conn : DB::Connection, name : String, comment : String, queries : Array(String)) : Bool
      current = current_comment(conn, name)
      current = "" if current.nil?
      return false if comment == current
      sql = %(COMMENT ON ROLE "#{name}" IS #{PluginHelpers::PostgresqlPython.sql_literal(JSON::Any.new(comment))})
      begin
        conn.exec(sql)
      rescue ex : PQ::PQError
        raise OperationFailure.new("Unable to add comment on role: #{PluginHelpers::PostgresqlErrors.format(ex, sql)}")
      end
      queries << sql
      true
    end

    private def current_comment(conn : DB::Connection, name : String) : String?
      sql = "SELECT pg_catalog.shobj_description(r.oid, 'pg_authid') AS comment " \
            "FROM pg_catalog.pg_roles AS r WHERE r.rolname = $1"
      conn.query_one?(sql, name, as: String?)
    rescue ex : PQ::PQError
      raise OperationFailure.new("Unable to add comment on role: #{PluginHelpers::PostgresqlErrors.format(ex, sql)}")
    end

    private def update_configuration(
      conn : DB::Connection, name : String, configuration : Hash(String, JSON::Any),
      queries : Array(String),
    ) : Bool
      reset_unspec = bool_param("reset_unspecified_configuration", false)
      quote_values = bool_param("quote_configuration_values", true)
      exists = begin
        conn.query_one("SELECT count(*) FROM pg_roles WHERE rolname = $1", name, as: Int64) > 0
      rescue ex : PQ::PQError
        raise OperationFailure.new(PluginHelpers::PostgresqlErrors.format(ex))
      end
      unless exists
        raise OperationFailure.new("Can't find user #{name} in 'pg_roles'")
      end
      current = current_configuration(conn, name)
      changed = false

      if reset_unspec
        current.each_key do |key|
          next if configuration.has_key?(key)
          query = %(ALTER ROLE #{quote_user(name)} RESET "#{key}";)
          conn.exec(query)
          queries << query
          changed = true
        end
      end

      configuration.each do |key, value|
        desired = value.as_s? || value.to_s
        next if current.has_key?(key) && current[key] == desired
        query = if quote_values
                  %(ALTER ROLE #{quote_user(name)} SET "#{key}" TO '#{desired}';)
                else
                  %(ALTER ROLE #{quote_user(name)} SET "#{key}" TO #{desired};)
                end
        conn.exec(query)
        queries << query
        changed = true
      end
      changed
    rescue ex : PQ::PQError
      raise OperationFailure.new(PluginHelpers::PostgresqlErrors.format(ex))
    end

    private def current_configuration(conn : DB::Connection, name : String) : Hash(String, String)
      result = Hash(String, String).new
      sql = "SELECT unnest(rolconfig) AS setting FROM pg_roles WHERE rolname = $1"
      conn.query_all(sql, name) do |result_set|
        setting = result_set.read.as(String?)
        next unless setting
        key, sep, value = setting.partition('=')
        result[key] = value if sep == "="
      end
      result
    rescue ex : PQ::PQError
      raise OperationFailure.new(PluginHelpers::PostgresqlErrors.format(ex, sql))
    end

    # Returns :not_found / :dropped / :failed / :removed_failed. Real's
    # user_delete() uses a SAVEPOINT and turns a server rejection into
    # (False, err) rather than an exception, so fail_on_user can either
    # fail with "Unable to remove user: <err>" or report
    # user_removed: false alongside the DROP template in queries.
    private def absent_user(
      conn : DB::Connection, name : String, check_mode : Bool, fail_on_user : Bool,
      queries : Array(String),
    ) : Symbol
      unless user_exists(conn, name)
        return :not_found
      end
      if check_mode
        return :dropped
      end
      quoted = quote_user(name)
      query = "DROP USER #{quoted}"
      queries << query
      conn.exec "SAVEPOINT ansible_pgsql_user_delete"
      begin
        conn.exec query
      rescue ex : PQ::PQError
        conn.exec "ROLLBACK TO SAVEPOINT ansible_pgsql_user_delete"
        conn.exec "RELEASE SAVEPOINT ansible_pgsql_user_delete"
        error_text = PluginHelpers::PostgresqlErrors.format(ex)
        @operation_error = "Unable to remove user: #{error_text}"
        if fail_on_user
          return :failed
        else
          return :removed_failed
        end
      end
      conn.exec "RELEASE SAVEPOINT ansible_pgsql_user_delete"
      :dropped
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::PostgresqlUserPlugin.new(config)
plugin.run
