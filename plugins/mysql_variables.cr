#!/usr/bin/env crystal
# community.mysql.mysql_variables - queries / sets MySQL or MariaDB
# global server variables over the MySQL wire protocol (same shared
# connection path as the other community.mysql plugins - see
# plugins/mysql_db.cr's module comment). Behavior matched to community.mysql's
# mysql_variables module (round 310090: Oefenweb.percona_server reads
# `datadir` and sets `innodb_fast_shutdown` through it; previously
# unavailable -> rc=4 "unavailable modules").
#
# Semantics matching the Ansible module:
# - variable is required=True in Ansible's argument_spec, so a missing
#   variable fails at module setup with "missing required arguments:
#   variable" (the module body's own "Cannot run without variable to
#   operate with" check is unreachable dead code in the Ansible module -
#   not reproduced); unknown variable ->
#   "Variable not available \"X\"".
# - no value -> pure read: exits with the variable's current value as
#   msg, changed=false.
# - value given -> typedvalue conversion (numeric strings become
#   numbers), 0/1/on/off normalized to ON/OFF when the server currently
#   reports ON/OFF, compared against the current value, and only a
#   difference issues SET GLOBAL (mode: global/persist/persist_only).
# - returns queries=[executed SET ...] on change, msg
#   "Variable change succeeded prev_value=X".
# - the Ansible module declares no supports_check_mode, so Ansible
#   skips the task with "remote module (...) does not support check
#   mode" after argument validation - reproduced.
require "json"
require "mysql"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/ansible_arg_validation"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/mysql_connection"
require "../src/krikri/plugin_helpers/mysql_variables"

module Krikri
  class MysqlVariablesPlugin < BasePlugin
    include PluginHelpers::AnsibleArgValidation

    # Ansible 2.19.11's exit_json for a variable change leads with msg
    # (live-verified: msg, changed, queries, failed); its "already set"
    # no-op is msg, changed, failed. Key order live-verified against
    # ansible-playbook 2.19.11 with community.mysql 5.0.2 (via
    # ansible.mysql), `{{ r | to_json }}` on a MySQL 8.4 server.
    private SUCCESS_KEY_ORDER = %w[msg changed queries failed]

    # Read-only form (no `value:`) never passes changed to exit_json, so
    # the controller backfills BOTH failed and changed after the module
    # dict - msg, failed, changed. `failed_flag` makes krikri's own
    # `failed: false` land in that same slot rather than being backfilled
    # by the executor after `changed`.
    private READ_KEY_ORDER = %w[msg failed changed]

    # The module declares no check-mode support, so the controller
    # short-circuits with skipped, msg, failed, changed.
    private SKIP_KEY_ORDER = %w[skipped msg failed changed]

    # The module's fail_json calls that pass changed=False explicitly
    # (the unknown-variable body check, the setvariable failure and
    # check_mysqld_auto's version check) put changed first, unlike the
    # arg-spec and connection failures, which are plain fail_json and
    # keep the default failed, msg, changed, exception order.
    private CHANGED_FALSE_KEY_ORDER = %w[changed failed msg exception]

    # The Ansible module's merged argument_spec (mysql_common_argument_spec
    # + mysql_variables' own update) in declaration order.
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
      "variable"          => [] of String,
      "value"             => [] of String,
      "mode"              => [] of String,
    }

    INT_PARAMS  = {"login_port", "connect_timeout"}
    BOOL_PARAMS = {"check_hostname"}

    def execute : PluginResult
      if err = validate_arguments
        return err
      end

      check_mode = true?(@params["_ansible_check_mode"]?)
      if check_mode
        return PluginResult.new(changed: false, failed: false,
          msg: "remote module (#{invoked_module_name}) does not support check mode", skipped: true,
          failed_flag: true, key_order: SKIP_KEY_ORDER)
      end

      variable = @params["variable"]

      unless PluginHelpers::MysqlVariables.valid_name?(variable)
        return PluginResult.new(changed: false, failed: true,
          msg: "invalid variable name \"#{variable}\"")
      end

      value = @params["value"]?
      mode = @params["mode"]? || "global"

      # mysql_variables.py fails with mysql_driver_fail_msg when neither
      # PyMySQL nor MySQLdb imports, after its variable-name checks and
      # before the connection attempt.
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
        tls: tls,
        connect_timeout: @params["connect_timeout"]?,
      )

      server_version = ""
      # PyMySQL's Connection.__init__ builds its TLS context - opening
      # ca/cert/key - BEFORE its connect_timeout range check and the
      # socket dial, so a missing file wins over both (live-verified: a
      # missing ca plus connect_timeout: 0 reports the OSError text, not
      # the range message) and the shard would otherwise dial first and
      # report a refused connection instead.
      if tls_error = PluginHelpers::MysqlConnection.tls_file_error(tls)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars, check_option_file: true,
            detail_override: tls_error))
      end

      # PyMySQL fails a connect_timeout outside (0, 31536000] from its own
      # __init__ range check, before any socket exists; the shard would
      # otherwise drop such a value and hang for the OS's connect timeout
      # (see MysqlConnection.connect_timeout_out_of_range?).
      if PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(@params)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars, check_option_file: true,
            detail_override: PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG))
      end

      result = PluginHelpers::MysqlConnection.open(uri) do |connection|
        # Upstream's get_server_implementation warns about MariaDB right
        # after the connection, before the variable is even read.
        server_version = connection.query_one("SELECT VERSION()", as: String)
        # `next` (not return): none of the post-connect outcomes may
        # skip the connector-warning attach below - upstream fails
        # "Variable not available" AFTER mysql_connect too, with the warn
        # riding it.
        current = read_variable(connection, variable)
        next PluginResult.new(changed: false, failed: true,
          msg: "Variable not available \"#{variable}\"", key_order: CHANGED_FALSE_KEY_ORDER) unless current

        # Upstream exits the read-only form BEFORE touching
        # mysqld-auto.cnf, so persist modes with no value still just read.
        next PluginResult.new(changed: false, failed: false, msg: current, failed_flag: true, key_order: READ_KEY_ORDER) unless value

        # Persist modes consult performance_schema.persisted_variables
        # first (mysql_variables.py's check_mysqld_auto), and a server
        # without that table (MariaDB, MySQL < 8.0) fails the task right
        # there - before any SET PERSIST_ONLY the server would reject.
        persisted : String? = nil
        if mode == "persist" || mode == "persist_only"
          check = persisted_value(connection, variable)
          if check[:missing_table]
            next PluginResult.new(changed: false, failed: true,
              msg: "Server version must be 8.0 or greater.", key_order: CHANGED_FALSE_KEY_ORDER)
          end
          persisted = check[:value]
          # persist_only judges against the persisted value and reports it
          # as prev_value; with nothing persisted upstream sets
          # mysqlvar_val = False, which typedvalue() turns into int 0.
          current = persisted if mode == "persist_only" && persisted
        end

        typed_wanted = PluginHelpers::MysqlVariables.typed_value(value)
        typed_current : String | BigInt | Float64 = mode == "persist_only" && persisted.nil? ? BigInt.new(0) : PluginHelpers::MysqlVariables.typed_value(current)
        # Upstream only rewrites the wanted value when the actual one is
        # the server's ON/OFF spelling and the wanted one is not.
        if on_off?(typed_current) && !on_off?(typed_wanted)
          typed_wanted = PluginHelpers::MysqlVariables.convert_bool(typed_wanted)
        end
        typed_persisted = persisted.try { |raw| PluginHelpers::MysqlVariables.typed_value(raw) }

        if PluginHelpers::MysqlVariables.values_equal?(typed_wanted, typed_current) && (mode == "global" || mode == "persist")
          if mode == "persist" && typed_persisted && PluginHelpers::MysqlVariables.values_equal?(typed_wanted, typed_persisted)
            # Upstream's own missing space between "globally" and "and".
            next PluginResult.new(changed: false, failed: false,
              msg: "Variable is already set to requested value globallyand stored into mysqld-auto.cnf file.",
              key_order: SUCCESS_KEY_ORDER)
          elsif mode == "global"
            next PluginResult.new(changed: false, failed: false,
              msg: "Variable is already set to requested value.", key_order: SUCCESS_KEY_ORDER)
          end
        end

        # persist_only's no-op compares against the persisted value only,
        # never the runtime one.
        if mode == "persist_only" && typed_persisted && PluginHelpers::MysqlVariables.values_equal?(typed_wanted, typed_persisted)
          next PluginResult.new(changed: false, failed: false,
            msg: "Variable is already stored into mysqld-auto.cnf with requested value.",
            key_order: SUCCESS_KEY_ORDER)
        end

        # PyMySQL rejects a non-finite float while escaping the
        # parameter; upstream's setvariable catches it and fails with
        # str(e) verbatim, with no errno tuple.
        if non_finite = PluginHelpers::MysqlVariables.non_finite_error(typed_wanted)
          next PluginResult.new(changed: false, failed: true,
            msg: non_finite, key_order: CHANGED_FALSE_KEY_ORDER)
        end

        statement = PluginHelpers::MysqlVariables.set_statement(variable, typed_wanted, mode)
        connection.exec(statement)
        PluginResult.new(changed: true, failed: false,
          msg: "Variable change succeeded prev_value=#{PluginHelpers::MysqlVariables.python_str(typed_current)}",
          queries: [PluginHelpers::MysqlVariables.executed_query(variable, typed_wanted, mode)],
          key_order: SUCCESS_KEY_ORDER)
      end
      # mysql_variables.py's "Variable not available" fail_json comes after
      # mysql_connect (whose connector warn is what issue #351 tracks), so
      # every post-connect outcome here carries it, failures included.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
      PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version)
    rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
      # mysql_variables.py branches on os.path.exists(config_file) in its
      # except clause, so a task with no option file to point at gets the
      # "unable to find ..." wording instead of the credentials one.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
        PluginHelpers::MysqlConnection.connect_failed_result(@params, @vars, ex, check_option_file: true))
    rescue ex : MySql::Connection::PacketError
      # A SET GLOBAL failing after the connect still carries both warns real
      # recorded before it ran (get_server_implementation's MariaDB notice
      # included), so this failure keeps them too. setvariable puts
      # str(OperationalError) in msg - PyMySQL's (errno, "message") tuple -
      # where the generic statement shape real uses elsewhere is not what
      # this module prints.
      result = set_failure_result(ex.message || "")
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
      PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version || "")
    end

    private def set_failure_result(message : String) : PluginResult
      detail = PluginHelpers::DbErrors.pymysql_error(message) || "MySQL error: #{message}"
      PluginResult.new(changed: false, failed: true, msg: detail, key_order: CHANGED_FALSE_KEY_ORDER)
    end

    # Real ansible names the FQCN the task spelled in module-level errors,
    # and ansible-core 2.21 ships this plugin as
    # ansible.mysql.mysql_variables (community.mysql is a redirect-only
    # shell), so a fixed community.mysql name would diverge there.
    private def invoked_module_name : String
      @params["_module_name"]? || "community.mysql.mysql_variables"
    end

    # AnsibleModule setup order for this spec (no mutually-exclusive
    # constraints): required args, then the spec's types in declaration
    # order, then the mode choices (all arg_spec.py errors, of which the
    # module surfaces errors[0] in that collection order), then
    # unsupported params LAST (UnsupportedError is appended after
    # everything else by ArgumentSpecValidator.validate). The
    # variable-name regex check is the module BODY's first real check
    # and only runs once setup passed.
    private def validate_arguments : PluginResult?
      unless @params["variable"]?
        return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: variable")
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

      if mode = @params["mode"]?
        unless ["global", "persist", "persist_only"].includes?(mode)
          return PluginResult.new(changed: false, failed: true,
            msg: "value of mode must be one of: global, persist, persist_only, got: #{mode}")
        end
      end

      unsupported = unsupported_param_keys(@params, SPEC)
      unless unsupported.empty?
        return unsupported_params_error(invoked_module_name, unsupported, SPEC)
      end

      nil
    end

    # mysql_variables.py's check_mysqld_auto: the variable's value from
    # performance_schema.persisted_variables. A server without that table
    # (MariaDB, MySQL < 8.0) is what the module's own "Server version must
    # be 8.0 or greater." failure exists for; every other error keeps
    # upstream's own crash path (an unbound result), so it propagates.
    private def persisted_value(connection : DB::Database, variable : String) : NamedTuple(missing_table: Bool, value: String?)
      value = connection.query_one?(
        "SELECT VARIABLE_VALUE FROM performance_schema.persisted_variables WHERE VARIABLE_NAME = ?",
        variable) do |row|
        row.read(String?)
      end
      {missing_table: false, value: value}
    rescue ex : MySql::Connection::PacketError
      if (message = ex.message) && message.includes?("Table 'performance_schema.persisted_variables' doesn't exist")
        {missing_table: true, value: nil}
      else
        raise ex
      end
    end

    # Upstream's `value_actual in ('ON', 'OFF')`: only the server's own
    # string spelling matches, never a number.
    private def on_off?(value : String | BigInt | Float64) : Bool
      value.is_a?(String) && (value == "ON" || value == "OFF")
    end

    private def read_variable(connection : DB::Database, variable : String) : String?
      # SHOW VARIABLES returns two columns (Variable_name, Value) - the
      # value is the SECOND one. Reading column 0 with `as: String` echoed
      # the variable's own name back as its value (ad-hoc CLI sweep vs
      # ansible, 2026-09-13: msg was "max_connections" instead of "151").
      value = connection.query_one?("SHOW VARIABLES WHERE Variable_name = ?", variable) do |row|
        row.read(String)
        row.read(String?)
      end
      value.is_a?(String) ? value : nil
    rescue
      nil
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::MysqlVariablesPlugin.new(config)
plugin.run
