#!/usr/bin/env crystal

require "json"
require "mysql"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/mysql_connection"

module Krikri
  # MySQL query plugin - runs arbitrary SQL statement(s). Compatible
  # (for the subset of parameters implemented here) with Ansible's
  # community.mysql.mysql_query module.
  #
  # See plugins/mysql_db.cr's module comment for the shared architecture
  # note (talks to the server directly over MySQL's own wire protocol via
  # a fork of crystal-lang/crystal-mysql).
  #
  # Supported parameters:
  # - query: a single SQL statement string, or a JSON-encoded array of
  #   statement strings (PlaybookParser JSON-encodes an array `query:`
  #   value for this module specifically - the same treatment `assert:`'s
  #   `that:` already gets - rather than comma-joining it, which would be
  #   ambiguous with a statement that legitimately contains a comma, e.g.
  #   dev-sec mysql_hardening's own `DELETE ... WHERE HOST NOT IN
  #   ('localhost', '127.0.0.1', '::1')`). Each statement runs as its own
  #   independent round trip - no real multi-statement (`stmt1; stmt2;`
  #   in one string) support, matching how every real caller in this
  #   codebase already writes it (one statement per list element).
  # - login_host/login_port/login_user/login_password/login_unix_socket
  # - login_db: initial database selected on connect (Ansible module: `db =
  #   module.params['login_db']`; no separate `db` alias). Without it the
  #   connection starts with no database selected, so an unqualified query
  #   fails with "No database selected".
  # - positional_args:/named_args: bound client-side like pymysql
  #   (see #interpolate).
  # - session_vars: a dict of session variables SET on the task's own
  #   connection before the first statement runs.
  # - single_transaction: run every statement on one connection with
  #   autocommit off, committing at the end and rolling the whole task back
  #   on a failure - mysql_query.py's autocommit=False.
  #
  # Result:
  # - query_result: one array per statement, each holding one Hash per
  #   result row (column name => value). Values are coerced exactly like
  #   real's `json.loads(json.dumps(rows, default=str))` over pymysql's
  #   DictCursor: ints/floats stay JSON numbers (a FLOAT column is
  #   pymysql's `float(text)`, i.e. the column's shortest decimal spelling
  #   read as a double), everything else takes Python's `str()` - a
  #   Decimal keeps its declared scale ("1.50"), a date/datetime/time its
  #   `str()` spelling, and a binary-charset string column its
  #   `repr(bytes)` ("b'\\x00\\xffA'"). Empty array for a statement with no
  #   rows (a write, or a read that matched nothing).
  # - rowcount: one integer per statement - the row count for a read,
  #   rows_affected for a write.
  #
  # changed: for a DML statement (INSERT/UPDATE/DELETE/REPLACE), true only
  # if rows_affected > 0 - matches real community.mysql.mysql_query's own
  # `cursor.rowcount > 0` check (mysql_query.py's DML_QUERY_KEYWORDS loop),
  # not an unconditional true. A DDL statement (CREATE/DROP/ALTER/RENAME/
  # TRUNCATE) or anything else still reports changed unconditionally - the
  # Ansible module's DDL branch does its own already-exists detection that
  # isn't replicated here, so unconditional-true is the safe default for
  # the DDL/unrecognized case. Real bug found benchmarking
  # devsec.hardening.mysql_hardening (round 25 live-reverify): the role's
  # `Ensure that root can only login from localhost` task runs `DELETE
  # FROM mysql.user WHERE ... HOST NOT IN (...)` on every run; on a fresh
  # install this matches 0 rows, and Ansible correctly reports `ok`
  # (idempotent), but this plugin reported `changed` unconditionally.
  #
  # changed: matches real community.mysql.mysql_query's own keyword
  # scan (mysql_query.py's DML_QUERY_KEYWORDS/DML_QUERY_KEYWORDS loop):
  # each statement's leading characters (lstripped, uppercased, first 8
  # chars - len("TRUNCATE")) are scanned for a SUBSTRING match of a DML
  # keyword (INSERT/UPDATE/DELETE/REPLACE), which only marks changed when
  # that statement's rowcount > 0, or a DDL keyword (CREATE/DROP/ALTER/
  # RENAME/TRUNCATE), which marks changed unconditionally. Any other
  # statement (SELECT/SHOW/FLUSH/...) leaves changed at its default
  # false. A DDL statement whose "already exists" server warning fired
  # (IF NOT EXISTS on PyMySQL < 0.10) is the Ansible module's only
  # changed=False carve-out; PyMySQL 1.x never raises it.
  #
  # Result also carries executed_queries (the statements as executed,
  # one per statement - Ansible's cursor._last_executed, which is the
  # client-side-interpolated text whenever arguments were bound).
  #
  # Check mode: the Ansible module declares no supports_check_mode, so
  # Ansible skips the task with "remote module (...) does not support
  # check mode" after argument validation - reproduced.
  class MysqlQueryPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Live-verified 2.19.11 + community.mysql 5.0.2: the module's own
    # exit_json kwargs, in its own order (no `msg` on success).
    private SUCCESS_KEY_ORDER = %w[changed executed_queries query_result rowcount execution_time_ms failed]

    DML_QUERY_KEYWORDS = {"INSERT", "UPDATE", "DELETE", "REPLACE"}
    DDL_QUERY_KEYWORDS = {"CREATE", "DROP", "ALTER", "RENAME", "TRUNCATE"}
    # len("TRUNCATE") - real slices q.lstrip()[0:max_keyword_len].upper()
    KEYWORD_SCAN_LEN = 8

    # The Ansible module's merged argument_spec (mysql_common_argument_spec
    # + mysql_query's own update) in declaration order.
    SPEC = {
      "login_user"         => [] of String,
      "login_password"     => [] of String,
      "login_host"         => [] of String,
      "login_port"         => [] of String,
      "login_unix_socket"  => [] of String,
      "config_file"        => [] of String,
      "connect_timeout"    => [] of String,
      "client_cert"        => ["ssl_cert"],
      "client_key"         => ["ssl_key"],
      "ca_cert"            => ["ssl_ca"],
      "check_hostname"     => [] of String,
      "query"              => [] of String,
      "login_db"           => [] of String,
      "positional_args"    => [] of String,
      "named_args"         => [] of String,
      "single_transaction" => [] of String,
      "session_vars"       => [] of String,
    }

    INT_PARAMS  = {"login_port", "connect_timeout"}
    BOOL_PARAMS = {"check_hostname", "single_transaction"}

    # A statement (or session SET) that failed once the connection was up.
    # Real's own per-statement fail_json text is built at the failure site,
    # so the outer rescue only has to attach the warnings real recorded
    # before it (mysql_connect's connector warn, get_server_implementation's
    # MariaDB one).
    private class StatementFailure < Exception
    end

    # Python's %-formatting TypeError/ValueError, reported as the tail of
    # real's "Cannot execute SQL ..." wrapper.
    private class FormatError < Exception
    end

    # Everything real holds at the connection attempt: the arguments object
    # (module.params' positional_args/named_args after AnsibleModule's own
    # type conversion) and session_vars. An empty list/dict is falsy in
    # mysql_query.py, so it is stored as nil here.
    private record BoundArguments,
      positional : Array(JSON::Any)? = nil,
      named : Hash(String, JSON::Any)? = nil,
      session_vars : Hash(String, JSON::Any)? = nil

    private record StatementResults,
      query_results : Array(JSON::Any),
      rowcounts : Array(JSON::Any),
      executed : Array(JSON::Any),
      times : Array(JSON::Any),
      changed : Bool

    # Everything real runs before it has a statement to parse or bind: the
    # argument-spec checks, the check-mode skip, and mysql_query.py's own
    # query presence/type gates. Returns the query text on success.
    private def preflight_query : String | PluginResult
      if err = validate_arguments
        return err
      end

      if true?(@params["_ansible_check_mode"]?)
        invoked = @params["_module_name"]? || "community.mysql.mysql_query"
        return PluginResult.new(changed: false, failed: false,
          msg: "remote module (#{invoked}) does not support check mode", skipped: true)
      end

      raw_query = @params["query"]?
      unless raw_query
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: query")
      end

      if err = query_type_error(raw_query)
        return err
      end

      raw_query
    end

    def execute : PluginResult
      censor_no_log_values(run_query_task)
    end

    # AnsibleModule.exit_json/fail_json run remove_values over the whole
    # result with every no_log option's value before it leaves the module -
    # here login_password, so a password value appearing in
    # executed_queries, a query_result string or a message is censored
    # (live-verified vs ansible-core 2.21.6: login_password "krikri" turned
    # "krikri_2573_live" into "********_2573_live"). Python truthiness skips
    # an empty password (parameters.py's `if no_log_object:`).
    private def censor_no_log_values(result : PluginResult) : PluginResult
      secret = @params["login_password"]?.presence
      return result unless secret

      result.msg = censor_text(result.msg, secret)
      result.extra.each do |key, value|
        result.extra[key] = censor_json_value(value, secret)
      end
      result
    end

    private def censor_text(text : String, secret : String) : String
      return "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if text == secret
      text.gsub(secret, "********")
    end

    # remove_values' container walk: strings are censored, bools/None/number
    # values pass through untouched, and mapping KEYS are not censored (the
    # 2.21 implementation only rewrites values).
    private def censor_json_value(value : JSON::Any, secret : String) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(censor_text(raw, secret))
      when Array(JSON::Any)
        JSON::Any.new(raw.map { |item| censor_json_value(item, secret) })
      when Hash(String, JSON::Any)
        JSON::Any.new(raw.transform_values { |item| censor_json_value(item, secret) })
      else
        value
      end
    end

    private def run_query_task : PluginResult # ameba:disable Metrics/CyclomaticComplexity
      raw_query = preflight_query
      return raw_query if raw_query.is_a?(PluginResult)

      statements = parse_statements(raw_query)
      bound = prepare_arguments
      return bound if bound.is_a?(PluginResult)
      arguments = bound

      # mysql_query.py fails with mysql_driver_fail_msg when neither PyMySQL
      # nor MySQLdb imports, before the connection attempt.
      if err = PluginHelpers::MysqlConnection.mysql_driver_missing_result(@vars)
        return err
      end

      tls = PluginHelpers::MysqlConnection.tls_options(@params)
      uri = PluginHelpers::MysqlConnection.build_uri(
        host: @params["login_host"]?,
        port: @params["login_port"]?,
        user: @params["login_user"]?,
        password: @params["login_password"]?,
        unix_socket: @params["login_unix_socket"]?,
        config_file: @params["config_file"]? || "~/.my.cnf",
        db: @params["login_db"]?,
        tls: tls,
        connect_timeout: @params["connect_timeout"]?,
      )

      # PyMySQL's Connection.__init__ builds its TLS context - opening
      # ca/cert/key - BEFORE its connect_timeout range check and the socket
      # dial, so a missing file wins over both and reports the bare OSError
      # text in real's connection-failure wrapper (live-verified vs
      # ansible-core 2.21.6 + ansible.mysql 5.2.0). The shard would
      # otherwise dial first and report a refused connection instead.
      if tls_error = PluginHelpers::MysqlConnection.tls_file_error(tls)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars,
            detail_override: tls_error))
      end

      # PyMySQL fails a connect_timeout outside (0, 31536000] from its own
      # __init__ range check, before any socket exists; the shard would
      # otherwise drop such a value and hang for the OS's connect timeout
      # (see MysqlConnection.connect_timeout_out_of_range?).
      if PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(@params)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars,
            detail_override: PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG))
      end

      # mysql_query.py connects with autocommit=autocommit (False when
      # single_transaction is set), so every statement of the task shares
      # one transaction.
      autocommit = !true?(@params["single_transaction"]?)
      server_version = ""

      results = PluginHelpers::MysqlConnection.open(uri) do |database|
        # Real runs every statement through one cursor on one connection;
        # pin one pooled connection so the session SETs, the statements and
        # the final COMMIT/ROLLBACK all land on the same server session.
        database.using_connection do |connection|
          # Upstream's get_server_implementation warns about MariaDB right
          # after the connection, before the first statement runs.
          server_version = connection.query_one("SELECT VERSION()", as: String)
          execute_statements(connection, statements, arguments, autocommit)
        end
      end

      # Ansible's exit_json passes no `msg` at all on success, and leads
      # with `changed` - live-verified 2.19.11 + community.mysql 5.0.2.
      result = PluginResult.new(
        changed: results.changed,
        failed: false,
        executed_queries: results.executed,
        query_result: results.query_results,
        rowcount: results.rowcounts,
        execution_time_ms: results.times,
        failed_flag: true,
        key_order: SUCCESS_KEY_ORDER
      )
      # mysql_query.py's connect failure wrapper (mysql_connect raises =>
      # fail_json) sits downstream of the connector warn inside
      # mysql_connect, so even a refused connection's result carries it.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
      PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version)
    rescue ex : StatementFailure
      # mysql_query.py's per-statement fail_json: both warns real recorded
      # before the statement ran (mysql_connect's connector warn and
      # get_server_implementation's MariaDB notice) ride the failure too.
      result = PluginResult.new(changed: false, failed: true, msg: ex.message || "")
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
      PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version || "")
    rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
      # mysql_query.py's own connection-failure wrapper (no option-file
      # existence branch, unlike mysql_db/mysql_variables), with the driver's
      # exception repr as its tail - a rejected login included, since the
      # query never ran.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
        PluginHelpers::MysqlConnection.connect_failed_result(@params, @vars, ex))
    rescue ex : MySql::Connection::PacketError
      # A statement failing after the connect still carries both warns real
      # recorded before it ran (get_server_implementation's MariaDB notice
      # included), so this failure keeps them too.
      result = PluginHelpers::DbErrors.query_failed(ex, "MySQL")
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
      PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version || "")
    end

    # Runs the task's session SETs and statements on *connection*, then
    # commits when the task is transactional.
    private def execute_statements(
      connection : DB::Connection,
      statements : Array(String),
      arguments : BoundArguments,
      autocommit : Bool,
    ) : StatementResults
      query_results = [] of JSON::Any
      rowcounts = [] of JSON::Any
      executed_queries = [] of JSON::Any
      execution_times = [] of JSON::Any
      changed = false

      # PyMySQL's autocommit=False is session state on the connection real
      # opened; set the same server state on the connection pinned for this
      # task. Nothing is written until the final commit.
      exec_statement(connection, "SET autocommit=0") unless autocommit

      begin
        run_session_vars(connection, arguments.session_vars)

        statements.each do |stmt|
          # pymysql's cursor.execute(q, arguments) interpolates the
          # placeholders client-side; a formatting failure is a Python
          # TypeError/ValueError inside the module's per-query try.
          interpolated =
            begin
              interpolate(stmt, arguments)
            rescue ex : FormatError
              raise StatementFailure.new(statement_failure_message(stmt, arguments, ex.message || ""))
            end

          started = Time.monotonic
          begin
            if read_statement?(stmt)
              rows, count = run_read(connection, interpolated)
              query_results << rows
              rowcounts << JSON::Any.new(count)
              changed = dml_or_ddl_changed?(stmt, changed, count)
            else
              count = exec_statement(connection, interpolated).rows_affected
              query_results << JSON::Any.new([] of JSON::Any)
              rowcounts << JSON::Any.new(count)
              changed = dml_or_ddl_changed?(stmt, changed, count)
            end
          rescue ex : MySql::Connection::PacketError
            # mysql_query.py fails the task with the failing statement, the
            # arguments object and the driver's exception repr.
            raise StatementFailure.new(
              statement_failure_message(stmt, arguments, driver_failure_detail(ex)))
          end
          executed_queries << JSON::Any.new(interpolated)
          # Real times each statement's round trip in milliseconds,
          # rounded to 4 decimal places, and reports the list as
          # `execution_time_ms`.
          execution_times << JSON::Any.new(((Time.monotonic - started).total_seconds * 1000).round(4))
        end

        # mysql_query.py commits once, after the loop, when autocommit is off.
        exec_statement(connection, "COMMIT") unless autocommit
      rescue ex : StatementFailure
        # mysql_query.py's per-query except clause rolls the whole task back
        # before failing (only when the connection is not autocommit).
        unless autocommit
          begin
            exec_statement(connection, "ROLLBACK")
          rescue
            # The connection is already failing; real's rollback error would
            # mask the statement error, which is the one worth reporting.
          end
        end
        raise ex
      end

      StatementResults.new(query_results, rowcounts, executed_queries, execution_times, changed)
    end

    # mysql_query.py's set_session_vars: `SET SESSION <backticked var> = %s`
    # with the value bound, one statement per dict entry in the task's own
    # order. A rejected SET fails the task with real's own message.
    private def run_session_vars(connection : DB::Connection, session_vars : Hash(String, JSON::Any)?) : Nil
      return unless session_vars
      session_vars.each do |var, value|
        quoted = self.class.quote_identifier(var)
        begin
          exec_statement(connection, "SET SESSION #{quoted} = #{self.class.sql_literal(value)}")
        rescue ex : MySql::Connection::PacketError
          raise StatementFailure.new(
            "Failed to execute SET SESSION #{quoted} = #{self.class.python_str(value)}: #{driver_failure_detail(ex)}")
        end
      end
    end

    # mysql_query.py's per-query fail_json msg:
    # "Cannot execute SQL '%s' args [%s]: %s" % (q, arguments, to_native(e))
    # - q is the statement BEFORE interpolation and arguments its Python
    # repr (None when the task bound nothing).
    private def statement_failure_message(stmt : String, arguments : BoundArguments, detail : String) : String
      "Cannot execute SQL '#{stmt}' args [#{bound_arguments_repr(arguments)}]: #{detail}"
    end

    # The `to_native(e)` tail: pymysql's own str(OperationalError) tuple when
    # the errno can be reconstructed from the server message, else the bare
    # message (krikri cannot invent an errno the shard dropped).
    private def driver_failure_detail(ex : MySql::Connection::PacketError) : String
      message = ex.message || ""
      PluginHelpers::DbErrors.pymysql_error(message) || message
    end

    # mysql_query.py's `arguments = positional_args elif named_args else
    # None`, after AnsibleModule's own argument-spec conversion of both
    # options (check_type_list / check_type_dict). An empty list/dict is
    # falsy in Python, so it binds nothing at all.
    private def prepare_arguments : BoundArguments | PluginResult
      positional = convert_list_param("positional_args")
      return positional if positional.is_a?(PluginResult)
      named = convert_dict_param("named_args")
      return named if named.is_a?(PluginResult)
      session_vars = convert_dict_param("session_vars")
      return session_vars if session_vars.is_a?(PluginResult)

      bound_positional = positional.is_a?(Array(JSON::Any)) ? positional : nil
      bound_positional = nil if bound_positional.try(&.empty?)
      bound_named = named.is_a?(Hash(String, JSON::Any)) ? named : nil
      bound_named = nil if bound_named.try(&.empty?)
      bound_session = session_vars.is_a?(Hash(String, JSON::Any)) ? session_vars : nil
      bound_session = nil if bound_session.try(&.empty?)

      BoundArguments.new(positional: bound_positional, named: bound_named, session_vars: bound_session)
    end

    # check_type_list: a list is itself, a string comma-splits (no strip -
    # "1, 2" is ["1", " 2"]), an int/float becomes its one-element str
    # list, and a dict can never convert.
    private def convert_list_param(key : String) : Array(JSON::Any) | PluginResult | Nil
      return nil unless @params.has_key?(key)
      return nil if explicit_null_param?(key)

      if native = non_string_param(key)
        case raw = native.raw
        when Array(JSON::Any)
          return raw
        when Int64, Float64, Bool
          return [JSON::Any.new(self.class.python_str(native))]
        when Nil
          return nil
        else
          kind = python_type_name(native)
          return PluginResult.new(changed: false, failed: true,
            msg: "argument '#{key}' is of type #{kind} and we were unable to convert to list: " \
                 "<class '#{kind}'> cannot be converted to a list")
        end
      end

      text = @params[key]
      if json = parse_wire_container(text)
        return json.as_a if json.as_a?
        kind = python_type_name(json)
        return PluginResult.new(changed: false, failed: true,
          msg: "argument '#{key}' is of type #{kind} and we were unable to convert to list: " \
               "<class '#{kind}'> cannot be converted to a list")
      end
      text.split(",").map { |part| JSON::Any.new(part) }
    end

    # check_type_dict (Ansible's parameters.py conversion): a dict is
    # itself; a string is JSON when it starts with "{", else the
    # comma/space-separated k=v form; anything else cannot convert.
    private def convert_dict_param(key : String) : Hash(String, JSON::Any) | PluginResult | Nil
      return nil unless @params.has_key?(key)
      return nil if explicit_null_param?(key)

      if native = non_string_param(key)
        if hash = native.as_h?
          return hash
        end
        kind = python_type_name(native)
        return PluginResult.new(changed: false, failed: true,
          msg: "argument '#{key}' is of type #{kind} and we were unable to convert to dict: " \
               "<class '#{kind}'> cannot be converted to a dict")
      end

      text = @params[key]
      if json = parse_wire_container(text)
        return json.as_h if json.as_h?
        kind = python_type_name(json)
        return PluginResult.new(changed: false, failed: true,
          msg: "argument '#{key}' is of type #{kind} and we were unable to convert to dict: " \
               "<class '#{kind}'> cannot be converted to a dict")
      end
      if message = check_type_dict_error(text)
        return PluginResult.new(changed: false, failed: true,
          msg: "argument '#{key}' is of type str and we were unable to convert to dict: #{message}")
      end
      parse_key_value_dict(text) || {} of String => JSON::Any
    end

    # The JSON-encoded list/dict wire (PlaybookParser's mysql_query branch
    # for these options), with each member's non-string YAML type decoded
    # back from the member marker. nil for anything that is not one of
    # those encodings.
    private def parse_wire_container(text : String) : JSON::Any?
      stripped = text.strip
      return nil unless stripped.starts_with?('[') || stripped.starts_with?('{')
      parsed = JSON.parse(stripped) rescue nil
      return nil unless parsed
      decode_wire_value(parsed)
    end

    private def decode_wire_value(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Array(JSON::Any)
        JSON::Any.new(raw.map { |item| decode_wire_value(item) })
      when Hash(String, JSON::Any)
        JSON::Any.new(raw.transform_values { |item| decode_wire_value(item) })
      when String
        Krikri.non_string_member_scalar(raw) || value
      else
        value
      end
    end

    # check_type_dict's string branch, message-for-message: a "{...}" string
    # must parse as a dict, a string with "=" goes through the quoted k=v
    # split, and anything else is the bare "could not parse JSON or
    # key=value" rejection.
    private def check_type_dict_error(text : String) : String?
      if text.starts_with?('{')
        return nil if (JSON.parse(text) rescue nil).try(&.as_h?)
        # Python's literal_eval fallback is out of scope (a krikri playbook
        # writes JSON), so the unparseable case reports real's own wording.
        return "unable to evaluate string as dictionary"
      end
      return "dictionary requested, could not parse JSON or key=value" unless text.includes?('=')
      return nil if key_value_fields(text).all? { |field| field.includes?('=') }
      %(unable to evaluate string in the "key=value" format as dictionary)
    end

    # check_type_dict's field splitter: commas and spaces separate fields
    # outside quotes, a backslash escapes the next character, and quotes
    # keep separators inside the field.
    private def key_value_fields(text : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      fields = [] of String
      buffer = String::Builder.new
      in_quote = Char::MAX
      escaped = false
      text.strip.each_char do |char|
        if escaped
          buffer << char
          escaped = false
        elsif char == '\\'
          escaped = true
        elsif in_quote == Char::MAX && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote != Char::MAX && in_quote == char
          in_quote = Char::MAX
        elsif in_quote == Char::MAX && (char == ',' || char == ' ')
          field = buffer.to_s
          fields << field unless field.empty?
          buffer = String::Builder.new
        else
          buffer << char
        end
      end
      field = buffer.to_s
      fields << field unless field.empty?
      fields
    end

    private def parse_key_value_dict(text : String) : Hash(String, JSON::Any)?
      result = {} of String => JSON::Any
      key_value_fields(text).each do |field|
        key, value = field.split('=', 2)
        result[key] = JSON::Any.new(value)
      end
      result
    end

    # pymysql's cursor.execute(query, args) interpolation, exactly:
    # %s (positional_args) or %(name)s (named_args) become escaped
    # literals and %% a literal percent; without args the query goes
    # through untouched, so a bare % stays as written.
    private def interpolate(stmt : String, arguments : BoundArguments) : String
      if positional = arguments.positional
        format_positional(stmt, positional)
      elsif named = arguments.named
        format_named(stmt, named)
      else
        stmt
      end
    end

    private def format_positional(stmt : String, arguments : Array(JSON::Any)) : String
      bytes = stmt.to_slice
      index = 0
      used = 0
      formatted = String.build do |io|
        while index < bytes.size
          byte = bytes[index]
          if byte != PCT_BYTE
            io.write_byte byte
            index += 1
            next
          end

          if index + 1 >= bytes.size
            raise FormatError.new("incomplete format")
          end
          conversion = bytes[index + 1].unsafe_chr
          if conversion == '%'
            io << '%'
            index += 2
            next
          end
          if conversion == '('
            raise FormatError.new("format requires a mapping")
          end

          value = arguments[used]? || raise FormatError.new("not enough arguments for format string")
          used += 1
          io << conversion_text(conversion, value, index + 1)
          index += 2
        end
      end
      if used < arguments.size
        raise FormatError.new("not all arguments converted during string formatting")
      end
      formatted
    end

    private def format_named(stmt : String, arguments : Hash(String, JSON::Any)) : String
      bytes = stmt.to_slice
      index = 0
      formatted = String.build do |io|
        while index < bytes.size
          byte = bytes[index]
          if byte != PCT_BYTE
            io.write_byte byte
            index += 1
            next
          end

          if index + 1 >= bytes.size
            raise FormatError.new("incomplete format")
          end
          conversion = bytes[index + 1].unsafe_chr
          if conversion == '%'
            io << '%'
            index += 2
            next
          end

          unless conversion == '('
            # Python with a mapping and no key formats the whole mapping as
            # the single positional value ("%s" % {'a': 1} is "{'a': 1}").
            io << conversion_text(conversion, JSON::Any.new(arguments), index + 1)
            index += 2
            next
          end

          closing = nil
          cursor = index + 2
          while cursor < bytes.size
            if bytes[cursor] == RPAREN_BYTE
              closing = cursor
              break
            end
            cursor += 1
          end
          raise FormatError.new("incomplete format key") unless closing

          name = String.new(bytes[(index + 2), closing - (index + 2)])
          conversion_at = closing + 1
          raise FormatError.new("incomplete format") if conversion_at >= bytes.size
          conversion = bytes[conversion_at].unsafe_chr
          value = arguments[name]? || raise FormatError.new(PluginHelpers::DbErrors.python_str_repr(name))
          io << conversion_text(conversion, value, conversion_at)
          index = conversion_at + 1
        end
      end
      formatted
    end

    PCT_BYTE    = '%'.ord.to_u8
    RPAREN_BYTE = ')'.ord.to_u8

    # Python's one conversion, for the field shapes a bound SQL value can
    # plausibly use. `at` is the index of the conversion character, which
    # Python's unsupported-format error quotes.
    private def conversion_text(conversion : Char, value : JSON::Any, at : Int32) : String
      case conversion
      when 's'
        self.class.sql_literal(value)
      when 'r', 'a'
        self.class.python_repr(value)
      when 'd', 'i', 'u'
        integer_argument(value, conversion).to_s
      when 'f', 'F', 'e', 'E', 'g', 'G'
        sprintf("%#{conversion}", real_argument(value, conversion))
      when 'x', 'X', 'o'
        number = integer_argument(value, conversion)
        conversion == 'o' ? number.to_s(8) : (conversion == 'X' ? number.to_s(16).upcase : number.to_s(16))
      when 'c'
        character_argument(value)
      else
        raise unsupported_format(conversion, at)
      end
    end

    private def unsupported_format(conversion : Char, at : Int32) : FormatError
      FormatError.new("unsupported format character '#{conversion}' (0x#{conversion.ord.to_s(16)}) at index #{at}")
    end

    private def integer_argument(value : JSON::Any, conversion : Char) : Int64
      case raw = value.raw
      when Int64
        raw
      when Bool
        raw ? 1_i64 : 0_i64
      when Float64
        raw.to_i64
      else
        raise FormatError.new("%#{conversion} format: a real number is required, not #{python_type_name(value)}")
      end
    end

    private def real_argument(value : JSON::Any, conversion : Char) : Float64
      case raw = value.raw
      when Int64
        raw.to_f64
      when Bool
        raw ? 1.0 : 0.0
      when Float64
        raw
      else
        raise FormatError.new("must be real number, not #{python_type_name(value)}")
      end
    end

    private def character_argument(value : JSON::Any) : String
      case raw = value.raw
      when Int64
        raise FormatError.new("%c arg not in range(0x110000)") unless raw >= 0 && raw <= 0x10ffff
        # Char cannot hold a surrogate (Python's str can); such a bound
        # value cannot be rendered, so it reports the out-of-range wording.
        raise FormatError.new("%c arg not in range(0x110000)") if raw >= 0xd800 && raw <= 0xdfff
        raw.to_u32.unsafe_chr.to_s
      when String
        raise FormatError.new("%c requires int or char") unless raw.size == 1
        raw
      else
        raise FormatError.new("%c requires int or char")
      end
    end

    # pymysql's escape_item: what one bound value becomes in the SQL text.
    def self.sql_literal(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "NULL"
      when Bool    then raw ? "1" : "0"
      when Int64   then raw.to_s
      when Float64 then escape_float(raw)
      when String  then escape_str(raw)
      when Array(JSON::Any)
        "(" + raw.map { |item| sql_literal(item) }.join(",") + ")"
      else
        escape_str(python_repr(value))
      end
    end

    # pymysql's escape_float: Python's repr() plus an "e0" when the repr has
    # no exponent (so 1.5 binds as 1.5e0), and a rejection of the non-finite
    # values MySQL cannot take.
    def self.escape_float(value : Float64) : String
      raise FormatError.new("inf can not be used with MySQL") if value.infinite? == 1
      raise FormatError.new("-inf can not be used with MySQL") if value.infinite? == -1
      raise FormatError.new("nan can not be used with MySQL") if value.nan?
      text = python_float_repr(value)
      text.includes?('e') ? text : "#{text}e0"
    end

    # Python's repr(float): shortest round-tripping digits, fixed notation
    # for exponents in [-4, 16), otherwise `d.ddde±XX` with a two-digit
    # exponent. Crystal's own Float64#to_s switches to exponent form at 1e15
    # and pads exponents differently, so the two disagree on shapes like
    # 1e15 ("1000000000000000.0" vs "1.0e+15").
    def self.python_float_repr(value : Float64) : String
      text = value.to_s
      exponent_at = text.index('e')
      return text unless exponent_at

      exponent = text[(exponent_at + 1)..].to_i
      if exponent >= -4 && exponent < 16
        return sprintf("%.*f", exponent < 0 ? -exponent : 0, value)
      end
      mantissa = text[0...exponent_at]
      mantissa = mantissa[0...-2] if mantissa.ends_with?(".0")
      sign = exponent < 0 ? '-' : '+'
      "#{mantissa}e#{sign}#{exponent.abs.to_s.rjust(2, '0')}"
    end

    # pymysql's escape_str / escape_string.
    def self.escape_str(text : String) : String
      "'#{escape_string(text)}'"
    end

    SQL_ESCAPES = {
      "\0"   => "\\0",
      "\\"   => "\\\\",
      "\n"   => "\\n",
      "\r"   => "\\r",
      "\x1a" => "\\Z",
      "\""   => "\\\"",
      "'"    => "\\'",
    }

    def self.escape_string(text : String) : String
      text.gsub(/[\\'\0\n\r\x1a"]/) { |found| SQL_ESCAPES[found]? || found }
    end

    # database.mysql_quote_identifier(var, 'vars'): each dot-separated
    # fragment is backticked, an already-backticked fragment is kept
    # verbatim, and a backtick inside a fragment is doubled (MySQL's own
    # escape, not a backslash). A name with more than one dot, or an empty
    # one, raises the module's uncaught SQLParseError - a module crash this
    # path does not reproduce.
    def self.quote_identifier(name : String) : String
      identifier_fragments(name).join('.')
    end

    private def self.identifier_fragments(identifier : String) : Array(String)
      return ["``"] if identifier.empty?

      if identifier.starts_with?('`')
        index = 1
        while index < identifier.size
          if identifier[index] == '`'
            if index + 1 < identifier.size && identifier[index + 1] == '`'
              index += 2
              next
            end
            rest_at = index + 1
            if rest_at == identifier.size
              return [identifier]
            elsif identifier[rest_at] == '.'
              return [identifier[0..index]] + identifier_fragments(identifier[(rest_at + 1)..])
            else
              break
            end
          end
          index += 1
        end
      end

      if dot = identifier.index('.')
        return [quote_identifier_fragment(identifier)] if dot == 0 || dot == identifier.size - 1
        [quote_identifier_fragment(identifier[0...dot])] + identifier_fragments(identifier[(dot + 1)..])
      else
        [quote_identifier_fragment(identifier)]
      end
    end

    private def self.quote_identifier_fragment(fragment : String) : String
      "`#{fragment.gsub('`', "``")}`"
    end

    # Python's str(), for the "%s" the session-SET failure message prints
    # its value with.
    def self.python_str(value : JSON::Any) : String
      case raw = value.raw
      when Nil    then "None"
      when Bool   then raw ? "True" : "False"
      when String then raw
      else             python_repr(value)
      end
    end

    # Python's repr() of a JSON value - the `args [...]` slot of real's
    # per-query failure message and the members of a container.
    def self.python_repr(value : JSON::Any) : String
      case raw = value.raw
      when Nil     then "None"
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then python_float_repr(raw)
      when String  then PluginHelpers::DbErrors.python_str_repr(raw)
      when Array(JSON::Any)
        "[" + raw.map { |item| python_repr(item) }.join(", ") + "]"
      when Hash(String, JSON::Any)
        "{" + raw.map { |key, item| "#{PluginHelpers::DbErrors.python_str_repr(key)}: #{python_repr(item)}" }.join(", ") + "}"
      else "None"
      end
    end

    private def bound_arguments_repr(arguments : BoundArguments) : String
      if positional = arguments.positional
        self.class.python_repr(JSON::Any.new(positional))
      elsif named = arguments.named
        self.class.python_repr(JSON::Any.new(named))
      else
        "None"
      end
    end

    private def validate_arguments : PluginResult?
      positional = @params["positional_args"]?
      named = @params["named_args"]?
      if positional && named
        return PluginResult.new(changed: false, failed: true,
          msg: "parameters are mutually exclusive: positional_args|named_args")
      end

      unless @params["query"]?
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: query")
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

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error("community.mysql.mysql_query", unsupported, SPEC)
      end

      nil
    end

    READ_PREFIXES = {"SELECT", "SHOW", "DESC", "DESCRIBE", "EXPLAIN"}

    private def read_statement?(stmt : String) : Bool
      upcased = strip_leading_sql_comments(stmt).strip.upcase
      READ_PREFIXES.any? { |prefix| upcased.starts_with?(prefix) }
    end

    # A leading SQL comment hides the statement's first keyword from a plain
    # prefix test ("/* pick one */ SELECT 1"); pymysql does not care, so the
    # comment is skipped before classifying.
    private def strip_leading_sql_comments(stmt : String) : String
      rest = stmt.lstrip
      loop do
        if rest.starts_with?("/*")
          close = rest.index("*/")
          return rest unless close
          rest = rest[(close + 2)..].lstrip
        elsif rest.starts_with?("--") || rest.starts_with?('#')
          newline = rest.index('\n')
          return "" unless newline
          rest = rest[(newline + 1)..].lstrip
        else
          return rest
        end
      end
    end

    # pymysql's cursor.execute sends the statement through MySQL's TEXT
    # protocol (COM_QUERY). The shard's DB#exec builds a PREPARED statement,
    # which the server refuses for commands it cannot prepare ("USE q2573"
    # is "This command is not supported in the prepared statement protocol
    # yet" where real runs it), so the write path uses the shard's
    # unprepared statement - the same text round trip real makes.
    private def exec_statement(connection : DB::Connection, sql : String) : DB::ExecResult
      connection.as(MySql::Connection).build_unprepared_statement(sql).exec
    end

    # A row-returning statement is read through the shard's result-set path
    # and everything else through exec, as before. Column metadata comes
    # along so each value can be coerced the way real's
    # json.dumps(default=str) over pymysql's DictCursor coerces it.
    private def run_read(db : DB::Connection, stmt : String) : {JSON::Any, Int64}
      rows = [] of JSON::Any
      db.query(stmt) do |result_set|
        columns = result_columns(result_set)
        result_set.each do
          row = Hash(String, JSON::Any).new
          if columns
            columns.each do |column|
              row[column.name] = format_column_value(result_set.read, column)
            end
          else
            (0...result_set.column_count).each do |index|
              row[result_set.column_name(index)] = basic_value(result_set.read)
            end
          end
          rows << JSON::Any.new(row)
        end
      end
      {JSON::Any.new(rows), rows.size.to_i64}
    end

    private def result_columns(result_set : DB::ResultSet) : Array(MySql::ColumnSpec)?
      if result_set.is_a?(MySql::ResultSet)
        result_set.columns
      elsif result_set.is_a?(MySql::TextResultSet)
        result_set.columns
      end
    end

    # One result value as real's json.dumps(json.loads(...), default=str)
    # renders it. pymysql hands the module Python objects; a Decimal is
    # str()'d back to its declared scale, a date/datetime/time to its own
    # str(), and any binary-charset column to repr(bytes).
    private def format_column_value(value, column : MySql::ColumnSpec) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
      case raw = value
      when Nil
        JSON::Any.new(nil)
      when Bool
        JSON::Any.new(raw)
      when Int8
        column_unsigned?(column) ? JSON::Any.new(raw.to_u8!.to_i64) : JSON::Any.new(raw.to_i64)
      when Int16
        column_unsigned?(column) ? JSON::Any.new(raw.to_u16!.to_i64) : JSON::Any.new(raw.to_i64)
      when Int32
        column_unsigned?(column) ? JSON::Any.new(raw.to_u32!.to_i64) : JSON::Any.new(raw.to_i64)
      when Int64
        JSON::Any.new(raw)
      when Float32
        # pymysql parses a FLOAT column's text with Python's float(), i.e.
        # the column's shortest decimal spelling as a double - re-deriving
        # that from the shard's Float32 keeps 0.1 looking like 0.1 instead
        # of its exact binary value.
        JSON::Any.new(raw.to_s.to_f64)
      when Float64
        decimal_column?(column) ? JSON::Any.new(python_decimal(raw, column.decimal)) : JSON::Any.new(raw)
      when Time
        JSON::Any.new(column.column_type_code == DATE_TYPE ? raw.to_s("%F") : python_datetime(raw))
      when Time::Span
        JSON::Any.new(python_timedelta(raw))
      when Bytes
        JSON::Any.new(python_bytes_repr(raw))
      when String
        # Character set 63 is MySQL's "binary" id: pymysql hands those back
        # as bytes, and str(bytes) is its repr.
        column.character_set == 63 ? JSON::Any.new(python_bytes_repr(raw.to_slice)) : JSON::Any.new(raw)
      else
        JSON::Any.new(raw.to_s)
      end
    end

    DATE_TYPE     = 0x0a_u8
    NEW_DECIMAL   = 0xf6_u8
    OLD_DECIMAL   = 0x00_u8
    UNSIGNED_FLAG =  32_u16

    private def decimal_column?(column : MySql::ColumnSpec) : Bool
      column.column_type_code == NEW_DECIMAL || column.column_type_code == OLD_DECIMAL
    end

    # str(Decimal): the exact decimal text pymysql's Decimal carries. The
    # shard hands over a Float64, so the column's declared scale is the only
    # way back to the text ("1.50", not 1.5) - exact for the scales a
    # DECIMAL column is practically declared with.
    private def python_decimal(value : Float64, scale : UInt8) : String
      sprintf("%.*f", scale.to_i32, value)
    end

    # A shard value without column metadata (an untyped result set): the
    # pre-metadata coercion, kept so no row value is ever lost.
    private def basic_value(value) : JSON::Any
      case raw = value
      when Nil          then JSON::Any.new(nil)
      when Bool         then JSON::Any.new(raw)
      when Int8         then JSON::Any.new(raw.to_i64)
      when Int16        then JSON::Any.new(raw.to_i64)
      when Int32, Int64 then JSON::Any.new(raw.to_i64)
      when Float32      then JSON::Any.new(raw.to_f)
      when Float64      then JSON::Any.new(raw)
      when Time         then JSON::Any.new(python_datetime(raw))
      when Time::Span   then JSON::Any.new(python_timedelta(raw))
      when Bytes        then JSON::Any.new(python_bytes_repr(raw))
      else                   JSON::Any.new(raw.to_s)
      end
    end

    private def column_unsigned?(column : MySql::ColumnSpec) : Bool
      column.flags.bits_set?(UNSIGNED_FLAG)
    end

    # Python's str(datetime)/str(date) rendering: a naive wall clock, with
    # microseconds only when non-zero.
    private def python_datetime(value : Time) : String
      base = value.to_s("%F %T")
      micros = value.nanosecond // 1000
      micros == 0 ? base : "#{base}.#{micros.to_s.rjust(6, '0')}"
    end

    # Python's str(timedelta), which is how pymysql hands a MySQL TIME
    # column to the module: days only when non-zero, hours unpadded, and a
    # negative interval normalized into a negative day plus a positive
    # remainder (-3:04:05 is "-1 day, 20:55:55").
    private def python_timedelta(value : Time::Span) : String
      total = value.total_microseconds.to_i64
      days = total // MICROS_PER_DAY
      remainder = total - days * MICROS_PER_DAY
      micros = remainder % MICROS_PER_SECOND
      seconds = remainder // MICROS_PER_SECOND
      hours = seconds // 3600
      minutes = (seconds % 3600) // 60
      secs = seconds % 60

      String.build do |io|
        if days != 0
          io << days << (days.abs == 1 ? " day, " : " days, ")
        end
        io << hours << ':' << minutes.to_s.rjust(2, '0') << ':' << secs.to_s.rjust(2, '0')
        io << '.' << micros.to_s.rjust(6, '0') unless micros == 0
      end
    end

    MICROS_PER_SECOND =      1_000_000_i64
    MICROS_PER_DAY    = 86_400_000_000_i64

    # Python's repr(bytes): b'...', non-printable/high bytes as \xNN, and
    # the double-quote form when the data holds a single quote but no
    # double quote.
    private def python_bytes_repr(bytes : Bytes) : String
      quote = bytes.includes?(SINGLE_QUOTE) && !bytes.includes?(DOUBLE_QUOTE) ? '"' : '\''
      String.build do |io|
        io << 'b' << quote
        bytes.each do |byte|
          case byte
          when BACKSLASH
            io << "\\\\"
          when 0x09
            io << "\\t"
          when 0x0a
            io << "\\n"
          when 0x0d
            io << "\\r"
          else
            if byte == quote.ord
              io << '\\' << quote
            elsif byte >= 0x20 && byte < 0x7f
              io.write_byte byte
            else
              io << "\\x" << byte.to_s(16).rjust(2, '0')
            end
          end
        end
        io << quote
      end
    end

    SINGLE_QUOTE = 0x27_u8
    DOUBLE_QUOTE = 0x22_u8
    BACKSLASH    = 0x5c_u8

    # mysql_query.py's own type gate (its main() checks both shapes before
    # the driver import gate and long before the connection attempt): the
    # whole `query:` must be a string or list, and every list member a
    # string. A native non-string literal (`query: 4`) or a whole-span
    # template that resolved to one must be reported here - stringifying
    # it onto the param wire and sending it to the server instead produced
    # a MySQL syntax error where real ansible fails argument validation
    # (live-verified ansible-core 2.21.6 + ansible.mysql 5.2.0).
    private def query_type_error(raw : String) : PluginResult?
      candidates : Array(JSON::Any)
      if native = non_string_param("query")
        return query_value_type_error(native) unless native.raw.is_a?(Array)
        candidates = native.as_a
      elsif parsed = (Array(String).from_json(raw.strip) rescue nil)
        # PlaybookParser JSON-encodes a literal `query:` list, keeping a
        # non-string member's type on the wire under the member marker.
        candidates = parsed.map do |member|
          Krikri.non_string_member_scalar(member) || JSON::Any.new(member)
        end
      elsif members = non_string_member_list("query")
        candidates = members
      else
        return nil
      end

      candidates.each do |member|
        next if member.raw.is_a?(String)
        return PluginResult.new(changed: false, failed: true,
          msg: "the elements in query list must be strings, passed '#{self.class.python_str(member)}' " \
               "<class '#{python_type_name(member)}'>")
      end
      nil
    end

    private def query_value_type_error(native : JSON::Any) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "the query option value must be a string or list, passed <class '#{python_type_name(native)}'>")
    end

    # The Python type() repr real's messages embed.
    private def python_type_name(value : JSON::Any) : String
      case value.raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      else              "dict"
      end
    end

    private def parse_statements(raw : String) : Array(String)
      stripped = raw.strip
      if stripped.starts_with?('[')
        parsed = (Array(String).from_json(stripped) rescue nil)
        return parsed if parsed
      end
      [raw]
    end

    # Ansible module's per-statement changed scan: the lstripped, uppercased
    # first KEYWORD_SCAN_LEN characters checked for keyword SUBSTRINGS -
    # DML only counts when that statement's rowcount > 0, DDL always
    # counts.
    private def dml_or_ddl_changed?(stmt : String, changed_so_far : Bool, count : Int64) : Bool
      return changed_so_far if changed_so_far
      prefix = stmt.strip.upcase[0, KEYWORD_SCAN_LEN]
      if DML_QUERY_KEYWORDS.any? { |keyword| prefix.includes?(keyword) }
        return count > 0
      end
      DDL_QUERY_KEYWORDS.any? { |keyword| prefix.includes?(keyword) }
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MysqlQueryPlugin.new(config)
plugin.run
