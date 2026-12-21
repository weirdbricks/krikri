#!/usr/bin/env crystal

require "json"
require "pg"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/postgresql_connection"
require "../src/krikri/plugin_helpers/postgresql_deprecations"
require "../src/krikri/plugin_helpers/postgresql_errors"
require "../src/krikri/plugin_helpers/postgresql_input_check"
require "../src/krikri/plugin_helpers/postgresql_python"
require "../src/krikri/plugin_helpers/postgresql_query_heuristics"
require "../src/krikri/plugin_helpers/postgresql_query_types"
require "../src/krikri/plugin_helpers/strict_utf8_response"

module Krikri
  # postgresql_query plugin (community.postgresql.postgresql_query) -
  # runs SQL against PostgreSQL over the wire protocol through the same
  # shared PostgresqlConnection helper as the other community.postgresql
  # plugins (crystal-pg standing in for psycopg2). Params:
  # - login_db: database to connect to. NOT required in the live module
  #   (community.postgresql 4.x dropped required=True; with neither
  #   login_db given, psycopg2 connects to the default database). The
  #   deprecated `db:` spelling IS still accepted as an alias of
  #   login_db (it is in the Ansible 4.2.0 argument_spec, with a
  #   deprecation warning - live-verified against ansible-core 2.21.6 +
  #   community.postgresql 4.2.0).
  # - query: SQL string, or a JSON-encoded list of statements run in
  #   order (the Ansible module's list form). Also not required: Ansible's
  #   argument_spec has no required=True on query; a nil query connects
  #   first and then crashes the statement loop ('NoneType' object is
  #   not iterable), which this reproduces.
  # - positional_args: JSON list of psycopg %s-style binds; named_args:
  #   JSON dict of %(name)s binds. List elements are converted to
  #   PostgreSQL array-literal strings exactly like the module's
  #   convert_elements_to_pg_arrays().
  # - login_host/login_port/login_user/login_password/login_unix_socket
  #   plus the deprecated host/port/login/unix_socket/db aliases.
  # - autocommit, search_path, encoding, session_role, trust_input,
  #   connect_params, check_mode.
  #
  # Results, key order, error wording and value types follow the real
  # module byte for byte: `query`/error-line text is psycopg2's
  # client-side mogrified SQL, `query_result`/`query_all_results` carry
  # psycopg2/Ansible JSON renderings of PostgreSQL types (date/time/
  # timestamp isoformat, timedelta str, numeric float, bytea per-byte
  # text list, arrays as JSON arrays), and a failed statement reports
  # "Cannot execute SQL '<original>' <args repr>: <server error>, query
  # list: <list repr>". Live-verified against ansible-core 2.21.6 +
  # community.postgresql 4.2.0 on a disposable PostgreSQL 16.
  class PostgresqlQueryPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # The Ansible module's merged argument_spec (postgres_common_
    # argument_spec + postgresql_query's own update) in declaration
    # order - values are the spec's aliases.
    SPEC = {
      "login_user"        => ["login"],
      "login_password"    => [] of String,
      "login_host"        => ["host"],
      "login_unix_socket" => ["unix_socket"],
      "login_port"        => ["port"],
      "ssl_mode"          => [] of String,
      "ca_cert"           => ["ssl_rootcert"],
      "ssl_cert"          => [] of String,
      "ssl_key"           => [] of String,
      "connect_params"    => [] of String,
      "query"             => [] of String,
      "login_db"          => ["db"],
      "positional_args"   => [] of String,
      "named_args"        => [] of String,
      "session_role"      => [] of String,
      "autocommit"        => [] of String,
      "encoding"          => [] of String,
      "trust_input"       => [] of String,
      "search_path"       => [] of String,
    }

    INT_PARAMS  = {"login_port"}
    BOOL_PARAMS = {"autocommit", "trust_input"}
    SSL_MODES   = %w[allow disable prefer require verify-ca verify-full]

    # Ansible's kw dict in its own insertion order
    # (exit_json(changed, query, query_list, statusmessage, query_result,
    # query_all_results, rowcount, execution_time_ms)), with `failed: false`
    # backfilled by the controller after the module's kwargs. No msg: Ansible
    # exits with none on success. Live-verified against ansible-core 2.21.6
    # + community.postgresql 4.2.0.
    SUCCESS_KEY_ORDER = %w[
      changed query query_list statusmessage query_result query_all_results
      rowcount execution_time_ms failed
    ]

    @default_db_warning_allowed = false

    def finalize_result(result : PluginResult) : PluginResult
      # postgresql_query is the one community.postgresql module that
      # warns when it connects without a database (its result then
      # carries `warnings`, the last key before `deprecations`) - only
      # once the module body reached get_conn_params(), never on an
      # earlier argument/body failure.
      result = PluginHelpers::PostgresqlDeprecations.add_default_db_warning(
        result, @params, reached_connection: @default_db_warning_allowed)
      PluginHelpers::PostgresqlDeprecations.finalize(result, @params, db_alias: true)
    end

    def execute : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      PluginHelpers::PostgresqlQueryTypes.client_encoding = "UTF8"
      if err = validate_arguments
        return err
      end

      raw_query = query_param
      if type_err = validate_query_type(raw_query)
        return type_err
      end

      unless trust_input_enabled?
        if msg = PluginHelpers::PostgresqlInputCheck.error([json_or_nil(@params["session_role"]?)])
          return failure(msg)
        end
      end

      autocommit = bool_param("autocommit", false)
      check_mode = true?(@params["_ansible_check_mode"]?)

      if autocommit && check_mode
        return failure("Using autocommit is mutually exclusive with check_mode")
      end

      query_list = raw_query

      if gate = PluginHelpers::PostgresqlConnection.psycopg2_gate
        return gate
      end

      @default_db_warning_allowed = true
      outcome = begin
        connect_and_run(query_list, autocommit, check_mode)
      rescue ex : QueryFailure
        return failure(ex.message || "query failed")
      rescue ex : ModuleCrash
        return PluginResult.module_crash(ex.message || "")
      rescue ex : DB::ConnectionRefused
        return PluginHelpers::DbErrors.pg_connection_failed(ex, @params)
      rescue ex : PQ::PQError
        return failure(PluginHelpers::PostgresqlErrors.format(ex))
      end

      case outcome
      when PluginResult
        outcome
      else
        final_outcome = outcome.as(RunOutcome)
        wire_last = PluginHelpers::PostgresqlQueryTypes.encode_client(final_outcome.last_query)
        if refusal = PluginHelpers::StrictUtf8Response.refusal_result(wire_last.to_slice)
          return refusal
        end
        build_success(final_outcome)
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

    private def json_or_nil(value : String?) : JSON::Any
      value ? JSON::Any.new(value) : JSON::Any.new(nil)
    end

    # Real's `if query and not isinstance(query, (str, list))` check,
    # raised before trust_input/autocommit/connect. The wire keeps a
    # literal mapping/number's native type in non_string_param.
    private def validate_query_type(raw_query : QueryList) : PluginResult?
      return nil unless (native = non_string_param("query"))
      raw = native.raw
      return nil if raw.is_a?(String) || raw.is_a?(Array)
      return nil unless python_truthy?(raw)
      failure("query argument must be of type string or list")
    end

    private def python_truthy?(raw) : Bool
      case raw
      when Nil, Bool   then raw == true
      when Int, Float  then raw != 0
      when String      then !raw.empty?
      when Array, Hash then !raw.empty?
      else                  true
      end
    end

    # Represents the real module's query_list: nil for an absent/null
    # query, one entry for a string, or the list's entries as given.
    record QueryList, present : Bool, entries : Array(JSON::Any)?, scalar_type : String? = nil

    private def query_param : QueryList
      unless @params.has_key?("query") && !explicit_null_param?("query")
        return QueryList.new(false, nil, nil)
      end
      if native = non_string_param("query")
        case raw = native.raw
        when Array
          return QueryList.new(true, native.as_a, nil)
        when String
          return QueryList.new(true, [JSON::Any.new(raw)], nil)
        when Nil
          return QueryList.new(false, nil, nil)
        else
          # Non-string scalar: real's `if isinstance(query, str)` is
          # false and query_list becomes that scalar, which later fails
          # the for-loop with "'<type>' object is not iterable".
          return QueryList.new(true, nil, python_type_name(native))
        end
      end
      raw = @params["query"]? || ""
      QueryList.new(true, [JSON::Any.new(raw)], nil)
    end

    record RunOutcome,
      last_query : String,
      query_list : Array(JSON::Any),
      last_result : JSON::Any,
      all_results : Array(JSON::Any),
      rowcount : Int64,
      statusmessage : String,
      changed : Bool,
      execution_times_ms : Array(Float64)

    private class QueryFailure < Exception
    end

    private class ModuleCrash < Exception
    end

    # Resolves the bind form once: positional_args and named_args are
    # mutually exclusive at argspec time; real converts list members to
    # PG array literal strings before the statement loop.
    record Binds, mode : Symbol, positional : Array(JSON::Any)?, named : Hash(String, JSON::Any)?

    private def resolve_binds_for_params : Binds
      positional = parse_list_param("positional_args")
      named = parse_dict_param("named_args")
      if positional && !positional.empty?
        converted = positional.map { |value| convert_arg(value) }
        return Binds.new(:positional, converted, nil)
      end
      if named && !named.empty?
        converted = Hash(String, JSON::Any).new
        named.each { |key, value| converted[key] = convert_arg(value) }
        return Binds.new(:named, nil, converted)
      end
      Binds.new(:none, nil, nil)
    end

    private def convert_arg(value : JSON::Any) : JSON::Any
      if value.as_a?
        JSON::Any.new(PluginHelpers::PostgresqlPython.list_to_pg_array(value))
      else
        value
      end
    end

    private def connect_and_run(query_list : QueryList, autocommit : Bool, check_mode : Bool) : RunOutcome | PluginResult
      login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
      db_name = @params["login_db"]? || @params["db"]?
      db_name = nil if db_name && db_name.empty?
      uri = PluginHelpers::PostgresqlConnection.build_uri(
        host: login[:host],
        port: login[:port],
        user: login[:user] || "postgres",
        password: login[:password],
        unix_socket: login[:unix_socket],
        dbname: db_name || login[:user] || "postgres",
        sslmode: login[:ssl_mode],
        ca_cert: login[:ca_cert],
        ssl_cert: login[:ssl_cert],
        ssl_key: login[:ssl_key],
        connect_params: PluginHelpers::PostgresqlConnection.connect_params(@params),
      )
      binds = resolve_binds_for_params
      PluginHelpers::PostgresqlConnection.open(uri, @params) do |db|
        if cp_error = PluginHelpers::PostgresqlConnection.apply_connect_params(db, @params)
          next failure(cp_error)
        end
        if role_failure = apply_session_role(db)
          next role_failure
        end
        if encoding = @params["encoding"]?
          unless encoding.empty?
            if enc_failure = apply_encoding(db, encoding)
              next enc_failure
            end
          end
        end
        if autocommit
          db.using_connection do |conn|
            run_queries(conn, query_list, binds)
          end || raise ModuleCrash.new("'NoneType' object is not iterable")
        else
          db.transaction do |tx|
            result = run_queries(tx.connection, query_list, binds)
            tx.rollback if check_mode
            result
          end || raise ModuleCrash.new("'NoneType' object is not iterable")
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

    # Real passes `encoding` as psycopg's client_encoding connect param,
    # so the server reports it in SHOW client_encoding. crystal-pg always
    # negotiates UTF8 at startup; SET client_encoding afterwards gives the
    # same session value for ASCII-safe results.
    private def apply_encoding(db : DB::Database, encoding : String) : PluginResult?
      begin
        db.exec "SET client_encoding TO #{PluginHelpers::PostgresqlPython.sql_literal(JSON::Any.new(encoding))}"
      rescue ex : PQ::PQError
        return failure("unable to connect to database: " \
                       "#{PluginHelpers::PostgresqlConnection.server_failure_message(ex, @params)}")
      end
      PluginHelpers::PostgresqlQueryTypes.client_encoding = encoding
      nil
    end

    private def run_queries(
      conn : DB::Connection, query_list : QueryList, binds : Binds,
    ) : RunOutcome
      search_path = parse_search_path_param
      if search_path && !search_path.empty?
        run_set_search_path(conn, search_path)
      end

      verify_query_list_iterable(query_list)

      statements = query_list.entries.not_nil!
      if statements.empty?
        raise ModuleCrash.new("cannot access local variable 'current_query_txt' where it is not associated with a value")
      end

      all_results = [] of JSON::Any
      last_result = JSON::Any.new({} of String => JSON::Any)
      last_query = ""
      rowcount = 0_i64
      statusmessage = ""
      changed = false
      execution_times_ms = [] of Float64
      args_text = args_repr(binds)

      statements.each do |statement_value|
        literal = statement_text(statement_value)
        if literal.nil?
          raise QueryFailure.new(
            "Cannot execute SQL '#{python_str(statement_value)}' #{args_text}: " \
            "argument 1 must be a string or unicode object: got #{python_type_name(statement_value)} instead, " \
            "query list: #{query_list_repr(statements)}"
          )
        end
        started = Time.monotonic
        mogrified = literal
        begin
          mogrified = mogrify(literal, binds)
          rows, affected, statusmessage = execute_statement(conn, mogrified)
          last_query = mogrified
        rescue ex : QueryFailure
          raise QueryFailure.new(
            "Cannot execute SQL '#{literal}' #{args_text}: #{ex.message}, " \
            "query list: #{query_list_repr(statements)}"
          )
        rescue ex : PQ::PQError
          raise QueryFailure.new(
            "Cannot execute SQL '#{literal}' #{args_text}: " \
            "#{PluginHelpers::PostgresqlErrors.format(ex, mogrified)}, query list: #{query_list_repr(statements)}"
          )
        rescue ex : PluginHelpers::PostgresqlQueryTypes::UnsupportedValueError
          raise ModuleCrash.new(ex.message || "")
        end
        execution_times_ms << round_ms(Time.monotonic - started)
        rowcount += affected if affected > 0
        rendered = rows.empty? ? JSON::Any.new({} of String => JSON::Any) : JSON::Any.new(rows.map { |row| JSON::Any.new(row) })
        all_results << rendered
        last_result = rendered
        changed = true if changed_status?(statusmessage)
      end

      RunOutcome.new(last_query, statements, last_result, all_results, rowcount, statusmessage, changed, execution_times_ms)
    end

    private def verify_query_list_iterable(query_list : QueryList) : Nil
      return if query_list.entries
      type_name = query_list.scalar_type || "NoneType"
      raise ModuleCrash.new("'#{type_name}' object is not iterable")
    end

    private def statement_text(value : JSON::Any) : String?
      value.as_s?
    end

    private def python_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when String  then raw
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      else              PluginHelpers::PostgresqlPython.repr(value)
      end
    end

    private def python_type_name(value : JSON::Any) : String
      case value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when Array   then "list"
      when Hash    then "dict"
      else              "str"
      end
    end

    private def round_ms(span : Time::Span) : Float64
      raw = span.total_milliseconds
      (raw * 10_000).round / 10_000
    end

    # psycopg2's mogrify: placeholder parsing plus client-side literal
    # quoting. Parameterless SQL passes through untouched (real's
    # cursor.mogrify(query, None) returns it verbatim).
    private def mogrify(sql : String, binds : Binds) : String
      return sql if binds.mode == :none
      if binds.mode == :positional
        return mogrify_positional(sql, binds.positional || [] of JSON::Any)
      end
      mogrify_named(sql, binds.named || {} of String => JSON::Any)
    end

    private def mogrify_positional(sql : String, args : Array(JSON::Any)) : String
      out = String.build do |io|
        index = 0
        i = 0
        chars = sql.chars
        while i < chars.size
          char = chars[i]
          if char == '%' && i + 1 < chars.size
            nxt = chars[i + 1]
            if nxt == '%'
              io << '%'
              i += 2
              next
            elsif nxt == 's' || nxt == 'b'
              value = args[index]? || raise QueryFailure.new("list index out of range")
              io << PluginHelpers::PostgresqlPython.sql_literal(value)
              index += 1
              i += 2
              next
            end
          end
          io << char
          i += 1
        end
        raise QueryFailure.new("not all arguments converted during string formatting") if index < args.size
      end
      out
    end

    private def mogrify_named(sql : String, args : Hash(String, JSON::Any)) : String
      String.build do |io|
        i = 0
        chars = sql.chars
        while i < chars.size
          char = chars[i]
          if char == '%' && i + 1 < chars.size
            nxt = chars[i + 1]
            if nxt == '%'
              io << '%'
              i += 2
              next
            elsif nxt == '('
              close = chars[i + 2..].index(')')
              if close
                name = String.build { |name_builder| chars[(i + 2)...(i + 2 + close)].each { |character| name_builder << character } }
                at = i + 2 + close + 1
                if at < chars.size && (chars[at] == 's' || chars[at] == 'b')
                  value = args[name]? || raise QueryFailure.new("'#{name}'")
                  io << PluginHelpers::PostgresqlPython.sql_literal(value)
                  i = at + 1
                  next
                end
              end
            end
          end
          io << char
          i += 1
        end
      end
    end

    private def args_repr(binds : Binds) : String
      case binds.mode
      when :positional
        list = binds.positional || [] of JSON::Any
        PluginHelpers::PostgresqlPython.repr(JSON::Any.new(list))
      when :named
        dict = binds.named || {} of String => JSON::Any
        entries = Hash(String, JSON::Any).new
        dict.each { |key, value| entries[key] = value }
        PluginHelpers::PostgresqlPython.repr(JSON::Any.new(entries))
      else
        "None"
      end
    end

    private def query_list_repr(statements : Array(JSON::Any)) : String
      PluginHelpers::PostgresqlPython.repr(JSON::Any.new(statements))
    end

    # Executes one already-mogrified statement. Query-mode for every
    # statement so row-returning DML (INSERT ... RETURNING, EXPLAIN,
    # SHOW) keeps its rows; result_set.rows_affected carries DML counts
    # for rowless statements.
    private def execute_statement(conn : DB::Connection, sql : String) : {Array(Hash(String, JSON::Any)), Int64, String}
      if sql.strip.empty?
        raise QueryFailure.new("can't execute an empty query")
      end
      parts = PluginHelpers::PostgresqlQueryHeuristics.split_statements(sql)
      if parts.empty?
        raise QueryFailure.new("can't execute an empty query")
      end
      last_rows = [] of Hash(String, JSON::Any)
      last_affected = 0_i64
      last_tag = ""
      parts.each_with_index do |entry, index|
        part, offset = entry
        begin
          rows, affected, tag = execute_single_statement(conn, part)
        rescue ex : PQ::PQError
          raise adjust_error_position(ex, offset)
        end
        if index == parts.size - 1
          last_rows = rows
          last_affected = affected
          last_tag = tag
        end
      end
      {last_rows, last_affected, last_tag}
    end

    private def execute_single_statement(conn : DB::Connection, sql : String) : {Array(Hash(String, JSON::Any)), Int64, String}
      keyword = PluginHelpers::PostgresqlQueryHeuristics.leading_keyword(sql).upcase
      rows = [] of Hash(String, JSON::Any)
      wire_sql = PluginHelpers::PostgresqlQueryTypes.encode_client(sql)
      result_set = conn.query(wire_sql)
      affected = begin
        column_count = result_set.column_count
        names = Array(String).new(column_count) { |i| result_set.column_name(i) }
        oids = Array(Int32).new(column_count) { |i| result_set.as(PG::ResultSet).krikri_column_oid(i) }
        result_set.each do
          row = Hash(String, JSON::Any).new
          column_count.times do |i|
            row[names[i]] = PluginHelpers::PostgresqlQueryTypes.to_json_any(result_set.read, oids[i])
          end
          rows << row
        end
        result_set.as(PG::ResultSet).rows_affected
      ensure
        result_set.close
      end
      unless rows.empty?
        affected = rows.size.to_i64
      end
      tag = status_message(sql, keyword, rows.size.to_i64, affected)
      {rows, affected, tag}
    end

    private def adjust_error_position(ex : PQ::PQError, offset : Int32) : PQ::PQError
      return ex if offset == 0
      fields = ex.fields.map do |field|
        if field.name == :position && (position = field.message.to_i?)
          PQ::Frame::ErrorResponse::Field.new(:position, (position + offset).to_s, field.code)
        else
          field
        end
      end
      PQ::PQError.new(fields)
    end

    private def status_message(sql : String, keyword : String, row_count : Int64, affected : Int64) : String
      case keyword
      when "SELECT", "VALUES", "TABLE"
        "SELECT #{row_count}"
      when "SHOW"
        "SHOW"
      when "EXPLAIN"
        "EXPLAIN"
      when "INSERT"
        "INSERT 0 #{affected}"
      when "UPDATE"
        "UPDATE #{affected}"
      when "DELETE"
        "DELETE #{affected}"
      when "WITH"
        row_count > 0 ? "SELECT #{row_count}" : "WITH"
      when "TRUNCATE"
        "TRUNCATE TABLE"
      when "COPY"
        "COPY #{affected}"
      when "COMMENT"
        "COMMENT"
      else
        object = object_word_after_verb(sql)
        object ? "#{keyword} #{object}" : keyword
      end
    end

    # Real's changed rule, applied to the synthesized statusmessage:
    # SELECT/SHOW are never changed; UPDATE/INSERT/DELETE only when the
    # affected count is non-zero; anything else always counts as changed.
    private def changed_status?(statusmessage : String) : Bool
      return false if statusmessage.includes?("SELECT") || statusmessage.includes?("SHOW")
      if statusmessage.matches?(/(UPDATE|INSERT|DELETE)/)
        parts = statusmessage.split(' ')
        if parts.size == 3
          parts[2] != "0"
        elsif parts.size == 2
          parts[1] != "0"
        else
          true
        end
      else
        true
      end
    end

    OBJECT_KIND_WORDS = %w[
      TABLE TABLES VIEW SEQUENCE SCHEMA INDEX DATABASE EXTENSION FUNCTION
      PROCEDURE TYPE DOMAIN ROLE POLICY TRIGGER RULE MATERIALIZED SYSTEM USER
    ]

    private def object_word_after_verb(sql : String) : String?
      words = sql.scan(/[A-Za-z_][A-Za-z_0-9]*/).map { |match| match[0] }.to_a
      return nil if words.size < 2
      tail = words[1..]
      modifiers = [] of String
      tail.each do |word|
        up = word.upcase
        if up == "MATERIALIZED"
          modifiers << up
          next
        end
        break if OBJECT_KIND_WORDS.includes?(up)
        break if up == "OR"
      end
      object = tail.find do |word|
        up = word.upcase
        OBJECT_KIND_WORDS.includes?(up) && up != "MATERIALIZED"
      end
      return nil unless object
      upcased = object.upcase
      upcased = "ROLE" if upcased == "USER"
      "#{modifiers.join(" ")} #{upcased}".strip
    end

    private def run_set_search_path(conn : DB::Connection, schemas : Array(String)) : Nil
      joined = schemas.map { |schema| schema.strip(' ') }.join(",")
      conn.exec("SET search_path TO #{joined}")
    end

    private def parse_search_path_param : Array(String)?
      raw = @params["search_path"]?
      return nil unless raw
      return nil if raw.empty?
      parsed = JSON.parse(raw)
      if list = parsed.as_a?
        return list.map { |item| item.as_s? || item.to_s }
      end
      [parsed.as_s? || raw]
    rescue JSON::ParseException
      [raw || ""]
    end

    private def parse_list_param(key : String) : Array(JSON::Any)?
      raw = @params[key]?
      return nil unless raw && !raw.strip.empty?
      parsed = JSON.parse(raw)
      if list = parsed.as_a?
        return list
      end
      if parsed.as_s?
        return [parsed]
      end
      nil
    rescue JSON::ParseException
      (raw || "").split(',').map { |part| JSON::Any.new(part) }
    end

    private def parse_dict_param(key : String) : Hash(String, JSON::Any)?
      raw = @params[key]?
      return nil unless raw && !raw.strip.empty?
      parsed = JSON.parse(raw)
      if dict = parsed.as_h?
        return dict
      end
      raise ModuleCrash.new("#{key} must be a dictionary")
    rescue JSON::ParseException
      raise ModuleCrash.new("#{key} must be a dictionary")
    end

    private def build_success(outcome : RunOutcome) : PluginResult
      res = PluginResult.new(changed: outcome.changed, failed: false,
        failed_flag: true, key_order: SUCCESS_KEY_ORDER)
      res.extra["query"] = JSON::Any.new(outcome.last_query)
      res.extra["query_list"] = JSON::Any.new(outcome.query_list)
      res.extra["statusmessage"] = JSON::Any.new(outcome.statusmessage)
      res.extra["query_result"] = outcome.last_result
      res.extra["query_all_results"] = JSON::Any.new(outcome.all_results)
      res.extra["rowcount"] = JSON::Any.new(outcome.rowcount)
      res.extra["execution_time_ms"] = JSON::Any.new(outcome.execution_times_ms.map { |elapsed| JSON::Any.new(elapsed) })
      res
    end

    # AnsibleModule setup order (ArgumentSpecValidator.validate,
    # errors[0] priority): mutually_exclusive -> required (none - query
    # and login_db are both optional in the live spec) -> types in spec
    # declaration order -> choices -> unsupported params LAST.
    private def validate_arguments : PluginResult?
      positional = parse_list_param("positional_args")
      named = parse_dict_param("named_args")
      if positional && named
        return failure("parameters are mutually exclusive: positional_args|named_args")
      end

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

      if ssl_mode = @params["ssl_mode"]?
        unless SSL_MODES.includes?(ssl_mode)
          return failure("value of ssl_mode must be one of: #{SSL_MODES.join(", ")}, got: #{ssl_mode}")
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("postgresql_query", unsupported, SPEC)
      end
      nil
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::PostgresqlQueryPlugin.new(config)
plugin.run
