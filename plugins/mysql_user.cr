#!/usr/bin/env crystal

require "digest/sha256"
require "json"
require "mysql"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/mysql_connection"
require "../src/krikri/plugin_helpers/mysql_privileges"
require "../src/krikri/plugin_helpers/mysql_salted_hash"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # MySQL user plugin - creates/removes a user and manages its
  # privileges. Compatible with Ansible's community.mysql.mysql_user
  # module.
  #
  # See plugins/mysql_db.cr's module comment for the shared architecture
  # note (talks to the server directly over MySQL's own wire protocol via
  # a fork of crystal-lang/crystal-mysql).
  #
  # Supported parameters:
  # - name: username (required)
  # - password: only applied when creating a new user, or when an
  #   existing user's password is updated (update_password: always,
  #   the default - see below)
  # - host: the 'host' part of user@host (default "localhost", matching
  #   Ansible's own default - not "%")
  # - state: present (default) / absent
  # - priv: "db.table:PRIV1,PRIV2" (multiple grants separated by "/"),
  #   same format Ansible's mysql_user uses - see
  #   src/krikri/plugin_helpers/mysql_privileges.cr. Diffed against
  #   the account's actual SHOW GRANTS output; a mismatch REVOKEs
  #   everything and re-GRANTs the desired set from scratch rather than
  #   computing a minimal add/remove delta - simpler, and idempotent
  #   either way, just not the smallest possible set of statements.
  # - update_password: "always" (default, matching Ansible),
  #   "on_create", or "on_new_username" (reuses the plugin/auth string of
  #   the only existing account row with that username, warning when they
  #   differ - user_add's own branch). "always" compares the account's
  #   current password hash
  #   (mysql.user.authentication_string) against the mysql_native_password
  #   hash of the given password (computed by the server, the way real
  #   does) before deciding whether an ALTER is even needed - matching
  #   Ansible's own idempotent behavior (round 18; was previously an
  #   unconditional ALTER + changed: true on every run).
  # - plugin/plugin_hash_string/plugin_auth_string: non-password
  #   authentication, matching Ansible's own mysql_user module
  #   (verified against community.mysql's the Ansible module). Auth
  #   clause precedence (highest first): password, then
  #   plugin+plugin_hash_string (`IDENTIFIED WITH <p> AS <hash>`), then
  #   plugin+plugin_auth_string (`IDENTIFIED WITH <p> BY <auth>`, with
  #   MariaDB's pam->USING and ed25519->USING PASSWORD() special cases),
  #   then bare plugin (`IDENTIFIED WITH <p>`). weaponized for creating
  #   unix_socket/auth_socket accounts (the common MariaDB/Debian root
  #   pattern): `plugin: unix_socket` -> `CREATE USER ... IDENTIFIED WITH
  #   unix_socket`. The update path diffs current plugin+authentication_
  #   string against the desired and only ALTERs on a real change.
  # - encrypted: the password value already IS a mysql_native_password
  #   hash; stored verbatim (`IDENTIFIED ... AS <hash>`, `IDENTIFIED BY
  #   PASSWORD` on MariaDB/MySQL<8) and compared as-is on update, with
  #   real's is_hash check and MySQL 9.7+ refusals.
  # - login_host/login_port/login_user/login_password/login_unix_socket
  # - check_mode
  # - host_all: operate on every existing host row for name: instead of
  #   a single host: - see #ensure_present_all_hosts/#ensure_absent_
  #   all_hosts. priv: is not applied in this mode (dev-sec mysql_
  #   hardening's own two host_all: callers - root's password and
  #   removing anonymous users - never combine it with priv: either).
  #
  # Not implemented (live-only gaps recorded in
  # test/fixtures/divergence/live/cases.txt, issue #2575): subtract_privs:
  # (append_privs: is - add-only diffing, see #apply_priv_if_needed),
  # attributes:, tls_requires:, resource_limits:, locked:,
  # password_expire:/password_expire_interval:'s effect (the bound itself is
  # validated), session_vars:, sql_log_bin: (false), force_context:,
  # check_implicit_admin:.
  class MysqlUserPlugin < BasePlugin
    # Carries the fail_json msg Ansible's module would produce for a server
    # rejection of a password/plugin/privilege statement, out of the deep
    # statement helpers to #execute's rescue.
    private class ModuleFailError < Exception; end

    # Ansible 2.19.11 + community.mysql 5.0.2 (live-verified, `{{ r |
    # to_json }}`, MySQL 8.4): the module's own exit_json kwargs, in its
    # own order - changed, user, msg, password_changed, attributes,
    # failed. `user` is the `name:` param echoed verbatim (a bare name
    # with no `host:`, exactly as written), `password_changed` is null
    # only on the check-mode create (where nothing was attempted) and
    # `attributes` is null unless `attributes:` was given.
    private SUCCESS_KEY_ORDER = %w[changed user msg password_changed attributes failed]

    # What Ansible reports for whether the account's password was (re)set -
    # tracked through the run and attached to the result in #with_shape.
    @password_changed : JSON::Any? = JSON::Any.new(false)

    # `salt:` - carried as an ivar instead of another parameter threaded
    # through the whole ensure_present/create-or-update chain (those
    # helpers already carry five auth params each). Real reads it in
    # exactly two places: the auth-string idempotency comparison and the
    # CREATE/ALTER statement shape (see #salted_auth_hash).
    @salt : String? = nil

    # `encrypted:` - like @salt, an ivar because the create/update auth
    # clause helpers sit below several parameters already. mysql_user.py
    # treats the password value as a mysql_native_password hash when set.
    @encrypted : Bool = false

    # The update_password: on_new_username warning, recorded when more than
    # one differing auth row exists (see #reuse_existing_username_auth).
    # Carried to #add_connection_warnings, which appends it after the
    # connector/MariaDB warns in real's own order.
    @on_new_username_warning : String? = nil

    # SELECT VERSION() as read right after the connect, and whether this
    # run takes a path that asks upstream's get_user_implementation (see
    # #mariadb_warning_version).
    @server_version : String? = nil
    @server_implementation_checked : Bool = false

    def execute : PluginResult
      # Ansible's `name:` param has NO `user:` alias (verified against the
      # installed ansible.mysql 5.2.0 module source, which
      # community.mysql's plugin_routing redirects to: Ansible rejects
      # `user:` with "Unsupported parameters for (mysql_user) module:
      # user"). That rejection happens in Ansible's argument-spec check,
      # which krikri runs controller-side before this plugin is ever
      # reached; keep the plugin itself reading the canonical name only.
      if err = missing_required_arguments_error
        return err
      end

      params = read_params

      if err = argument_spec_error(params)
        return err
      end

      # mysql_user.py main()'s own pre-connection order, after the module
      # body's host/priv handling: the priv type check, then the driver
      # import gate, then the password_expire_interval bound, then salt.
      # The three checks this engine used to run here instead (password vs
      # plugin, hash vs auth string, plugin required with either) exist in
      # no version of ansible.mysql/community.mysql 5.2.0 - real connects
      # and lets user_add/user_mod's own precedence decide, so they were
      # rejecting task shapes real accepts (issue #2575).
      if err = priv_type_error
        return err
      end

      # mysql_user.py fails with mysql_driver_fail_msg when neither PyMySQL
      # nor MySQLdb imports, before any connection attempt.
      if err = PluginHelpers::MysqlConnection.mysql_driver_missing_result(@vars)
        return err
      end

      if err = password_expire_interval_error
        return err
      end

      @salt = @params["salt"]?
      if err = validate_salt
        return err
      end

      uri = PluginHelpers::MysqlConnection.build_uri(
        host: @params["login_host"]?,
        port: @params["login_port"]?,
        user: @params["login_user"]?,
        password: @params["login_password"]?,
        unix_socket: @params["login_unix_socket"]?,
        config_file: @params["config_file"]? || "~/.my.cnf",
        tls: PluginHelpers::MysqlConnection.tls_options(@params),
        connect_timeout: @params["connect_timeout"]?,
      )

      result = with_shape(
        run_with_db(uri, params.name, params.host, params.state, params.password,
          params.update_password, params.priv, params.append_privs, params.plugin,
          params.plugin_hash_string, params.plugin_auth_string, params.check_mode, params.host_all),
        params.name
      )
      # mysql_user.py's account work happens after mysql_connect, so the
      # connector warn inside it has been recorded even on a failed
      # statement path: everything that leaves from here on carries it.
      add_connection_warnings(result)
    rescue ex : ModuleFailError
      add_connection_warnings(PluginResult.new(changed: false, failed: true, msg: ex.message || ""))
    rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
      # community.mysql's own connection-failure wrapper, with the driver's
      # own exception repr as its tail (see connection_failed_result).
      add_connection_warnings(PluginHelpers::MysqlConnection.connect_failed_result(@params, @vars, ex))
    rescue ex : MySql::Connection::PacketError
      add_connection_warnings(PluginHelpers::DbErrors.query_failed(ex, "MySQL"))
    end

    # mysql_connect's connector warn is recorded first, then the MariaDB
    # one get_user_implementation raises - the pair in that order is what
    # a result from real carries (see MysqlConnection.add_mariadb_warning).
    private def add_connection_warnings(result : PluginResult) : PluginResult
      result = PluginHelpers::MysqlConnection.add_mariadb_warning(
        PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result),
        mariadb_warning_version)
      if warning = @on_new_username_warning
        PluginHelpers::MysqlConnection.append_warning(result, warning)
      end
      result
    end

    # Non-empty only where upstream runs user_add/user_mod (the two
    # callers of get_user_implementation in module_utils/user.py), so the
    # version probe's own warn lands on exactly the results real warns on.
    private def mariadb_warning_version : String
      return "" unless @server_implementation_checked
      @server_version || ""
    end

    private record ParsedParams, name : String, host : String, state : String, password : String?,
      priv : String?, append_privs : Bool, update_password : String, check_mode : Bool,
      host_all : Bool, plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?

    # AnsibleModule's own required-arguments failure is plural
    # "arguments" even for a single missing param (same wording the
    # dpkg_selections fix aligned to) - live-verified against
    # community.mysql.mysql_user via the podman-diff
    # mysql_user_edge_cases W8 harness case.
    private def missing_required_arguments_error : PluginResult?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: name") unless @params["name"]?
      nil
    end

    private def read_params : ParsedParams
      # Python's truthiness gates every password branch in the real
      # module (`if bool(password):` in user_mod/user_add): an EMPTY
      # string password is "not provided" - no IDENTIFIED clause on
      # create, no hash compare on update (claranet.mariadb's
      # `password: "{{ mariadb_admin_password }}"` with the role default
      # '' reported changed where real reported ok, issue #455). Both an
      # empty string and an explicit null normalize to nil.
      password = @params["password"]?
      password = nil if password.try(&.empty?)
      @encrypted = true?(@params["encrypted"]?)
      ParsedParams.new(
        @params["name"],
        @params["host"]? || "localhost",
        @params["state"]? || "present",
        password,
        normalized_priv,
        true?(@params["append_privs"]?),
        @params["update_password"]? || "always",
        true?(@params["_ansible_check_mode"]?),
        true?(@params["host_all"]?),
        @params["plugin"]?,
        @params["plugin_hash_string"]?,
        @params["plugin_auth_string"]?,
      )
    end

    # mysql_user.py converts a dict `priv:` with `'%s:%s' % (key, val)` and
    # '/'.join BEFORE the driver gate; the plugin wire keeps the container's
    # native JSON, so reproduce the conversion here (a string priv passes
    # through untouched).
    private def normalized_priv : String?
      if native = non_string_param("priv")
        if hash = native.as_h?
          return hash.map { |key, value| "#{key}:#{python_str(value)}" }.join('/')
        end
      end
      @params["priv"]?
    end

    # Python's str() of one YAML value, what `'%s' % value` renders for a
    # dict priv's keys and values.
    private def python_str(value : JSON::Any) : String
      case raw = value.raw
      when String  then raw
      when Bool    then raw ? "True" : "False"
      when Int64   then raw.to_s
      when Float64 then raw.to_s
      when Nil     then "None"
      else              value.to_json
      end
    end

    # mysql_user.py main(): `if priv and not isinstance(priv, (str, dict)):
    # module.fail_json(msg="priv parameter must be str or dict but %s was
    # passed" % type(priv))`, ahead of the driver gate and any connection.
    # A list of plain strings only survives the strings-only wire as its
    # comma join, so the parser marks list/dict priv values as native (see
    # playbook_parser's mysql_user branch). Falsy values (`0`, `false`, an
    # empty list) pass real's check too and fail later inside
    # privileges_unpack, so they are left alone here.
    private def priv_type_error : PluginResult?
      if digits = Krikri.bigint_digits(@params["priv"]?)
        return priv_type_failure("int") unless digits == "0"
      end
      native = non_string_param("priv") || return nil
      return nil unless python_param_truthy?("priv")
      return nil if native.as_h?
      type_name = case native.raw
                  when Array   then "list"
                  when Int64   then "int"
                  when Float64 then "float"
                  when Bool    then "bool"
                  when Nil     then "NoneType"
                  else              "str"
                  end
      priv_type_failure(type_name)
    end

    private def priv_type_failure(type_name : String) : PluginResult
      PluginResult.new(changed: false, failed: true,
        msg: "priv parameter must be str or dict but <class '#{type_name}'> was passed")
    end

    # Real community.mysql's argument-spec choices check fails the
    # task BEFORE any connection attempt; this engine accepted any
    # unknown state as if it were present and CREATED the account
    # (W7: state: present-nowhere reported changed=true "User added")
    # where Ansible fails with the standard choices message
    # (live-verified, same harness case).
    private def argument_spec_error(params : ParsedParams) : PluginResult?
      unless ["present", "absent"].includes?(params.state)
        return PluginResult.new(changed: false, failed: true,
          msg: "value of state must be one of: absent, present, got: #{params.state}")
      end
      nil
    end

    # Re-emits a result with Ansible's registered keys attached. Only the
    # SUCCESS paths carry them; a fail_json keeps the plain failure shape
    # Ansible's own fail_json produces.
    private def with_shape(result : PluginResult, name : String) : PluginResult
      return result if result.failed?

      PluginResult.new(
        changed: result.changed?,
        failed: false,
        msg: result.msg,
        user: name,
        password_changed: @password_changed,
        attributes: desired_attributes,
        failed_flag: true,
        key_order: SUCCESS_KEY_ORDER
      )
    end

    # Ansible reports the attributes the SERVER ended up storing, which is
    # only ever something when `attributes:` was given; null otherwise.
    private def desired_attributes : JSON::Any
      attributes = @params["attributes"]?
      return JSON::Any.new(nil) unless attributes
      (JSON.parse(attributes) rescue JSON::Any.new(attributes))
    end

    # mysql_user.py main(), after the driver gate: a negative
    # `password_expire_interval:` is rejected before the connection attempt
    # (`if password_expire_interval and password_expire_interval < 1`; a
    # parsed 0 is falsy and skips it), with a message whose
    # continuation-line indentation survives in the string.
    # AnsibleModule.fail_json's remove_values then censors any provided
    # no_log value inside it - `password_expire: interval` masks its own
    # value in the option name (live-verified, issue #2575).
    PASSWORD_EXPIRE_INTERVAL_MSG = "password_expire_interval value                              should be positive number"

    private def password_expire_interval_error : PluginResult?
      raw = @params["password_expire_interval"]?
      return nil unless raw && !raw.empty?
      seconds = PluginHelpers::MysqlConnection.python_int(raw) || return nil
      # Python's `if password_expire_interval and ...`: a parsed 0 is falsy
      # and skips the bound entirely.
      return nil if seconds == 0
      return nil unless seconds < 1
      PluginResult.new(changed: false, failed: true,
        msg: censor_no_log_values(PASSWORD_EXPIRE_INTERVAL_MSG))
    end

    # The no_log values AnsibleModule.fail_json's remove_values would strip
    # from a module-side message: mysql_user's no_log options, strings and
    # numbers only (bools and nulls are skipped, empty strings too).
    private def censor_no_log_values(msg : String) : String
      secrets = [] of String
      {"password", "login_password", "password_expire", "password_expire_interval"}.each do |key|
        raw = @params[key]?
        next unless raw && !raw.empty?
        next if non_string_param(key).try(&.as_bool?)
        secrets << (Krikri.bigint_digits(raw) || raw)
      end
      return msg if secrets.empty?

      # remove_values handles longer strings first so a secret that is a
      # subset of another is never partially replaced.
      secrets.uniq.sort_by! { |secret| -secret.bytesize }
      secrets.each do |secret|
        return "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER" if msg == secret
        msg = msg.gsub(secret, "********")
      end
      msg
    end

    # ansible.mysql 5.2.0's salt validation, in its own order (module
    # main(), before any connection attempt): salt is a 20-character
    # prefix that makes the generated caching_sha2/sha256 storage hash
    # DETERMINISTIC - the whole reason an idempotent warm run reports
    # ok: instead of re-issuing the ALTER on every run (found via
    # wiggels.snipeit's own "Create snipeit user" task, round 1500042:
    # without salt support the auth comparison never matched the
    # server's random-salt hash, so every warm run said changed where
    # ansible-playbook said ok).
    private def validate_salt : PluginResult?
      salt = @salt
      # Python's `if salt:` - an EMPTY string is not a salt (real skips all
      # three checks for it); Crystal strings are always truthy.
      return nil unless salt && !salt.empty?
      unless @params["plugin_auth_string"]?
        return PluginResult.new(changed: false, failed: true, msg: "salt requires plugin_auth_string")
      end
      if salt.size != 20
        return PluginResult.new(changed: false, failed: true, msg: "salt must be 20 characters long")
      end
      unless ["caching_sha2_password", "sha256_password"].includes?(@params["plugin"]?)
        return PluginResult.new(changed: false, failed: true, msg: "salt requires caching_sha2_password or sha256_password plugin")
      end
      nil
    end

    private def run_with_db(uri : String, name : String, host : String, state : String, password : String?,
                            update_password : String, priv : String?, append_privs : Bool, plugin : String?,
                            plugin_hash_string : String?, plugin_auth_string : String?,
                            check_mode : Bool, host_all : Bool) : PluginResult
      # PyMySQL fails a connect_timeout outside (0, 31536000] from its own
      # __init__ range check, before any socket exists; the shard would
      # otherwise drop such a value and hang for the OS's connect timeout
      # (see MysqlConnection.connect_timeout_out_of_range?).
      if PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(@params)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars,
            detail_override: PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG))
      end

      PluginHelpers::MysqlConnection.open(uri) do |connection|
        # module_utils/user.py's get_user_implementation reads SELECT
        # VERSION() to pick the MariaDB or MySQL implementation, and that
        # read is also what module.warn()s about MariaDB on the server.
        @server_version = connection.query_one("SELECT VERSION()", as: String)

        if host_all
          run_host_all(connection, name, state, password, update_password,
            plugin, plugin_hash_string, plugin_auth_string, check_mode)
        else
          run_single_host(connection, name, host, state, password, update_password, priv, append_privs,
            plugin, plugin_hash_string, plugin_auth_string, check_mode)
        end
      end
    end

    private def run_host_all(connection : DB::Database, name : String, state : String,
                             password : String?, update_password : String,
                             plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?,
                             check_mode : Bool) : PluginResult
      existing_hosts = user_hosts(connection, name)
      # user_mod asks for the implementation for every existing host row;
      # the no-rows branch is user_add's, which in check mode returns its
      # "User added" answer BEFORE that ask (so no warn), and real's
      # module fail_jsons on that branch rather than warning.
      @server_implementation_checked = state == "present" && !existing_hosts.empty?
      if state == "absent"
        ensure_absent_all_hosts(connection, name, existing_hosts, check_mode)
      else
        ensure_present_all_hosts(connection, name, existing_hosts, password, update_password,
          plugin, plugin_hash_string, plugin_auth_string, check_mode)
      end
    end

    private def run_single_host(connection : DB::Database, name : String, host : String,
                                state : String, password : String?, update_password : String,
                                priv : String?, append_privs : Bool, plugin : String?, plugin_hash_string : String?,
                                plugin_auth_string : String?, check_mode : Bool) : PluginResult
      exists = user_exists?(connection, name, host)
      # user_mod (an existing account) asks for the implementation before
      # its check-mode handling, user_add (a create) after it: a check
      # mode create is the one present path where real stays silent.
      @server_implementation_checked = state == "present" && (exists || !check_mode)

      if state == "absent"
        ensure_absent(connection, name, host, exists, check_mode)
      else
        ensure_present(connection, name, host, exists, password, update_password, priv, append_privs,
          plugin, plugin_hash_string, plugin_auth_string, check_mode)
      end
    end

    private def ensure_present(
      db : DB::Database, name : String, host : String, exists : Bool,
      password : String?, update_password : String, priv : String?, append_privs : Bool,
      plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?, check_mode : Bool,
    ) : PluginResult
      early, changed, created, auth_msg = create_or_update_account(db, name, host, exists, password,
        update_password, plugin, plugin_hash_string, plugin_auth_string, check_mode)
      return early if early

      early, changed, priv_msg = apply_priv_if_needed(db, name, host, exists, changed, priv, append_privs, check_mode)
      return early if early

      # Ansible branches the success msg on create-vs-modify (its own
      # user_add sets msg to "User added" when the account genuinely didn't
      # exist), not on `changed` - a brand-new create is not an "update".
      # On an update its user_mod starts from "User unchanged": the
      # password branch reports "Password updated (new style)" (check mode:
      # "Password updated"), the plugin/auth branch leaves the default even
      # when it ALTERed, and a privilege change overwrites with the wording
      # from its privilege loops (MysqlPrivileges.priv_change_msg).
      msg = if created
              "User added"
            else
              priv_msg || auth_msg || "User unchanged"
            end
      PluginResult.new(changed: changed, failed: false, msg: msg)
    end

    # Creates the account if it doesn't exist yet, or updates its
    # password if it does (and update_password: is "always"). Returns
    # {early_result, changed, created, auth_msg} - early_result is non-nil
    # only for a check-mode short-circuit, which the caller returns
    # immediately; auth_msg is the msg real's password branch leaves behind
    # (nil for the plugin/auth branch, whose ALTER real performs without
    # touching msg - live-verified MySQL 8.0: changed=true, msg stays
    # "User unchanged").
    private def create_or_update_account(
      db : DB::Database, name : String, host : String, exists : Bool,
      password : String?, update_password : String,
      plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?, check_mode : Bool,
    ) : {PluginResult?, Bool, Bool, String?}
      unless exists
        if check_mode
          @password_changed = JSON::Any.new(nil)
          return {PluginResult.new(changed: true, failed: false, msg: "User added"), false, true, nil}
        end

        # update_password: on_new_username's create branch (mysql_user.py's
        # user_add): an existing account with the same username on other
        # hosts has its plugin/authentication_string reused instead of this
        # task's own credentials.
        reused_auth : Tuple(String, String)? = nil
        if update_password == "on_new_username"
          reused_auth = reuse_existing_username_auth(db, name)
          if reused_auth
            password = nil
            plugin = reused_auth[0]
            plugin_hash_string = reused_auth[1]
          end
        end

        clause = build_auth_clause(db, password, plugin, plugin_hash_string, plugin_auth_string)
        exec_auth_statement db, "CREATE USER #{quote_str(name)}@#{quote_str(host)}#{clause}"
        @password_changed = JSON::Any.new(reused_auth.nil?)
        return {nil, true, true, nil}
      end

      return {nil, false, false, nil} unless update_password == "always"
      return {nil, false, false, nil} unless password || plugin

      if password
        plugin_or_password_update(db, name, host, password, check_mode)
      else
        # Non-password auth: diff the account's current plugin (and, when a
        # hash/auth string was given, its authentication_string) against the
        # desired value, ALTERing only on a real change - matching
        # Ansible's own plugin idempotency. Bare `plugin: unix_socket`/`auth_socket`
        # (the auth_socket account pattern) compares the plugin column only.
        pl = plugin || return {nil, false, false, nil}
        return {nil, false, false, nil} if plugin_matches?(db, name, host, pl, plugin_hash_string, plugin_auth_string)

        if check_mode
          # Real's user_mod sets password_changed=True in the branch before
          # its check-mode gate, so a check-mode plugin/password change
          # still reports it (live-verified, issue #2575).
          @password_changed = JSON::Any.new(true)
          return {nil, true, false, nil}
        end

        clause = build_auth_clause(db, nil, plugin, plugin_hash_string, plugin_auth_string)
        exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)}#{clause}"
        @password_changed = JSON::Any.new(true)
        {nil, true, false, nil}
      end
    end

    private def plugin_or_password_update(
      db : DB::Database, name : String, host : String, password : String, check_mode : Bool,
    ) : {PluginResult?, Bool, Bool, String?}
      # Real bug found benchmarking robertdebock.mysql's own "Create
      # users" task (round 18): update_password: always (the default,
      # matching Ansible - the role leaves it unset) previously
      # reissued ALTER USER ... IDENTIFIED BY unconditionally on every
      # run, reporting changed: true even when the password was already
      # exactly what was requested - a genuine idempotency divergence
      # from ansible-playbook, which compares the account's current
      # password hash (mysql.user.authentication_string, the
      # mysql_native_password/MariaDB format) against what the given
      # password WOULD hash to (`SELECT CONCAT('*', UCASE(SHA1(UNHEX(
      # SHA1(...)))))) - the same hash Ansible then hands to
      # `ALTER USER ... IDENTIFIED WITH mysql_native_password AS ...`
      # on the update path - before deciding whether an ALTER is even
      # needed.
      # mysql_user.py user_mod's password branch. On a server without
      # mysql_native_password (MySQL 9.7+) the hash cannot be compared, so
      # real always re-issues ALTER USER ... IDENTIFIED BY <plaintext> - and
      # an `encrypted:` value (a hash it cannot store) is refused outright.
      unless server_supports_mysql_native_password?
        return password_update_without_native_support(db, name, host, password, check_mode)
      end

      # With encrypted:, the password IS the storage hash and must look like
      # one; real checks before comparing it with the account's current one.
      if @encrypted && !native_hash_string?(password)
        raise ModuleFailError.new(INVALID_ENCRYPTED_HASH_MSG)
      end
      hash = @encrypted ? password : native_password_hash(db, password)
      if password_already_matches?(db, name, host, hash)
        return {nil, false, false, nil}
      end

      if use_old_user_mgmt?
        # MySQL < 5.7 / MariaDB < 10.2: real issues SET PASSWORD and words
        # the change "(old style)".
        auth_msg = check_mode ? "Password updated" : "Password updated (old style)"
        if check_mode
          @password_changed = JSON::Any.new(true)
          return {PluginResult.new(changed: true, failed: false, msg: auth_msg), false, false, nil}
        end
        exec_auth_statement db, "SET PASSWORD FOR #{quote_str(name)}@#{quote_str(host)} = #{quote_str(hash)}"
        @password_changed = JSON::Any.new(true)
        return {nil, true, false, auth_msg}
      end

      # Real's wording for the ALTER it actually issues on a current
      # server (old_user_mgmt false): "Password updated (new style)";
      # in check mode nothing is issued and the branch's earlier
      # "Password updated" stands (live-verified, MySQL 8.0).
      auth_msg = check_mode ? "Password updated" : "Password updated (new style)"

      if check_mode
        @password_changed = JSON::Any.new(true)
        return {PluginResult.new(changed: true, failed: false, msg: auth_msg), false, false, nil}
      end

      exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)} IDENTIFIED WITH mysql_native_password AS #{quote_str(hash)}"
      @password_changed = JSON::Any.new(true)
      {nil, true, false, auth_msg}
    end

    # user_mod's MySQL 9.7+ password branch, where mysql_native_password (and
    # SHA1()) no longer exist so there is no hash to compare: plaintext
    # passwords are re-issued through IDENTIFIED BY on every run, and an
    # `encrypted:` hash is refused.
    private def password_update_without_native_support(
      db : DB::Database, name : String, host : String, password : String, check_mode : Bool,
    ) : {PluginResult?, Bool, Bool, String?}
      raise ModuleFailError.new(ENCRYPTED_UNSUPPORTED_UPDATE_MSG) if @encrypted
      auth_msg = "Password updated"
      if check_mode
        @password_changed = JSON::Any.new(true)
        return {PluginResult.new(changed: true, failed: false, msg: auth_msg), false, false, nil}
      end
      exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)} IDENTIFIED BY #{quote_str(password)}"
      @password_changed = JSON::Any.new(true)
      {nil, true, false, auth_msg}
    end

    # Builds the CREATE/ALTER USER auth clause, matching Ansible's
    # mysql_user module precedence:
    # password first, then plugin+hash (`IDENTIFIED WITH p AS hash`), then
    # plugin+auth_string (`IDENTIFIED WITH p BY auth`, with MariaDB pam ->
    # USING and ed25519 -> USING PASSWORD() special cases), then bare
    # plugin (`IDENTIFIED WITH p`). The plugin name is interpolated as a
    # single-quoted string literal (quote_str), matching how Ansible
    # reaches the server with it (a bound query parameter) - MySQL accepts
    # a quoted string where the auth plugin name goes, and a raw
    # interpolation would let `plugin:` carry arbitrary SQL.
    #
    # A password with no `plugin:` is Ansible's DEFAULT-PLUGIN path: it does
    # NOT let the server pick its default - real hashes the password
    # itself (`SELECT CONCAT('*', UCASE(SHA1(UNHEX(SHA1(...)))))`) and
    # issues `IDENTIFIED WITH mysql_native_password AS '<hash>'`
    # (the Ansible module's user_add/user_mod), so the account lands on
    # mysql_native_password even where the server default is
    # caching_sha2_password, and a server where that plugin is not loaded
    # (MySQL 8.4+ disabled it by default; it is gone from 9.7 on) rejects
    # the statement with error 1524 - the failure real surfaces, and the
    # detection the module effectively relies on (it version-gates the
    # same statement at 9.7; the server's own rejection is what actually
    # decides here). The hash round trip is the only statement real
    # issues first, so krikri does the same on every server the plugin
    # still lands a mysql_native_password account on; the 9.7+ gates below
    # mirror user_add's own version branch.
    private def build_auth_clause(
      db : DB::Database, password : String?, plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?,
    ) : String
      if password
        password_auth_clause(db, password)
      elsif plugin && plugin_hash_string
        " IDENTIFIED WITH #{quote_str(plugin)} AS #{quote_str(plugin_hash_string)}"
      elsif plugin && plugin_auth_string
        if plugin == "pam"
          " IDENTIFIED WITH #{quote_str(plugin)} USING #{quote_str(plugin_auth_string)}"
        elsif plugin == "ed25519"
          " IDENTIFIED WITH #{quote_str(plugin)} USING PASSWORD(#{quote_str(plugin_auth_string)})"
        elsif (hex = salted_auth_hash(plugin, plugin_auth_string))
          # With a salt, real never hands the server the plaintext: it
          # pre-computes the deterministic storage hash and stores it
          # verbatim with `AS 0x<HEX>` (user.py's salt branch - CREATE
          # and ALTER share the shape), so the account's
          # authentication_string is reproducible on the next run.
          " IDENTIFIED WITH #{quote_str(plugin)} AS 0x#{hex}"
        else
          " IDENTIFIED WITH #{quote_str(plugin)} BY #{quote_str(plugin_auth_string)}"
        end
      elsif plugin
        " IDENTIFIED WITH #{quote_str(plugin)}"
      else
        ""
      end
    end

    # user_add's password branch of the CREATE clause: `IDENTIFIED BY
    # PASSWORD` for an `encrypted:` hash where the client lib accepts it
    # (MariaDB, MySQL before 8), the named plugin on modern MySQL, a hard
    # failure once mysql_native_password is gone (MySQL 9.7+), and plaintext
    # through IDENTIFIED BY on old servers / 9.7+ (the server hashes it).
    private def password_auth_clause(db : DB::Database, password : String) : String
      if @encrypted
        if supports_identified_by_password?
          " IDENTIFIED BY PASSWORD #{quote_str(password)}"
        elsif server_supports_mysql_native_password?
          " IDENTIFIED WITH mysql_native_password AS #{quote_str(password)}"
        else
          raise ModuleFailError.new(ENCRYPTED_UNSUPPORTED_CREATE_MSG)
        end
      elsif use_old_user_mgmt? || !server_supports_mysql_native_password?
        " IDENTIFIED BY #{quote_str(password)}"
      else
        " IDENTIFIED WITH mysql_native_password AS #{quote_str(native_password_hash(db, password))}"
      end
    end

    # user_add's update_password: on_new_username reuse, real's
    # get_existing_authentication: the account's plugin/authentication_string
    # pairs across every host. Exactly one pair is reused; several differing
    # ones fall back to the task's own credentials with upstream's warning.
    # The password/auth columns are LONGTEXT to this driver, hence HEX().
    private def reuse_existing_username_auth(db : DB::Database, name : String) : Tuple(String, String)?
      pairs =
        if mariadb_server?
          db.query_all(
            "SELECT IFNULL(CONCAT(plugin, ''), ''), IFNULL(HEX(auth), '') FROM (" \
            "SELECT plugin, password AS auth FROM mysql.user WHERE user = ? " \
            "UNION SELECT plugin, authentication_string AS auth FROM mysql.user WHERE user = ?" \
            ") x GROUP BY plugin, auth",
            name, name, as: {String, String})
        else
          db.query_all(
            "SELECT IFNULL(CONCAT(plugin, ''), ''), IFNULL(HEX(authentication_string), '') " \
            "FROM mysql.user WHERE user = ? GROUP BY plugin, authentication_string",
            name, as: {String, String})
        end

      return nil if pairs.empty?
      if pairs.size == 1
        return {pairs[0][0], String.new(pairs[0][1].hexbytes)}
      end

      @on_new_username_warning = "An account with the username #{name} has a different " \
                                 "password than the others existing accounts. Thus on_new_username can't decide which password to " \
                                 "reuse so it will use your provided password instead. If no password is provided, the account " \
                                 "will have an empty password!"
      nil
    end

    # ansible.mysql's implementations/*/user.py LooseVersion gates, decided
    # from SELECT VERSION() ("8.4.0", "11.4.2-MariaDB-..."). Only the two
    # leading numeric components matter for these thresholds.
    private def version_at_least?(major : Int32, minor : Int32) : Bool
      version = @server_version || return true
      parts = version.split('.')
      return true if parts.size < 2
      actual_major = parts[0].to_i? || return true
      actual_minor = parts[1].split(/[^0-9]/).first?.try(&.to_i?) || return true
      actual_major > major || (actual_major == major && actual_minor >= minor)
    end

    # get_server_implementation branches on 'mariadb' in VERSION(), the same
    # test #mariadb_warning_version makes.
    private def mariadb_server? : Bool
      (@server_version || "").downcase.includes?("mariadb")
    end

    # implementations/mysql/user.py gates mysql_native_password removal at
    # 9.7; MariaDB still has it.
    private def server_supports_mysql_native_password? : Bool
      return true if mariadb_server?
      !version_at_least?(9, 7)
    end

    private def use_old_user_mgmt? : Bool
      return !version_at_least?(10, 2) if mariadb_server?
      !version_at_least?(5, 7)
    end

    private def supports_identified_by_password? : Bool
      return true if mariadb_server?
      !version_at_least?(8, 0)
    end

    # Python's is_hash() (module_utils/user.py): exactly 41 characters, a
    # leading '*', and every remaining character a hex digit.
    private def native_hash_string?(password : String) : Bool
      password.size == 41 && password.starts_with?('*') && password[1..].matches?(/\A[0-9a-fA-F]{40}\z/)
    end

    # user_add's own fail_json texts for `encrypted:` on a server whose
    # mysql_native_password is gone (MySQL 9.7+).
    ENCRYPTED_UNSUPPORTED_CREATE_MSG = "The 'encrypted' option is not supported on MySQL 9.7.0+ " \
                                       "because the mysql_native_password plugin has been removed. " \
                                       "Use a plaintext password instead."
    ENCRYPTED_UNSUPPORTED_UPDATE_MSG = "The 'encrypted' option is not supported by your database server " \
                                       "version because the mysql_native_password plugin has been removed. " \
                                       "Use a plaintext password instead."
    INVALID_ENCRYPTED_HASH_MSG = "encrypted was specified however it does not appear to be a valid hash expecting: *SHA1(SHA1(your_password))"

    # The salted storage-hash form to compare against (and to issue with
    # `AS 0x...`), or nil when no salt was given / the plugin isn't one
    # of the two salt supports (validation already failed those) - real's
    # user.py guards the same way. The hash itself lives in
    # PluginHelpers::MysqlSaltedHash (pinned against ansible.mysql's own
    # Python implementation).
    private def salted_auth_hash(plugin : String, plugin_auth_string : String) : String?
      salt = @salt
      return nil unless salt
      return nil unless ["caching_sha2_password", "sha256_password"].includes?(plugin)
      PluginHelpers::MysqlSaltedHash.hash_hex(plugin_auth_string, salt)
    end

    # True when the account's current plugin (and authentication_string,
    # when a hash/auth string was desired) already matches what was asked,
    # so no ALTER is needed.
    private def plugin_matches?(
      db : DB::Database, name : String, host : String, plugin : String,
      plugin_hash_string : String?, plugin_auth_string : String?,
    ) : Bool
      # Does the comparison entirely server-side (a boolean 0/1), rather
      # than pulling the raw column back through the driver as a value -
      # mysql.user's plugin/authentication_string columns are types this
      # vendored driver has no `read` for (the same "not supported read"
      # limitation password_already_matches? documents for the LONGTEXT
      # authentication_string). The comparison result itself must be read
      # as Int64, though: MySQL reports a LONGLONG column type for any
      # `=` expression, the vendored driver has no read(Int32) at all, and
      # an `as: Int32` cast raises ColumnTypeMismatchError - which the
      # rescue below used to swallow as "doesn't match", making every
      # warm run re-issue the ALTER (wiggels.snipeit, round 1700000).
      matches = db.query_all(
        "SELECT plugin = ? FROM mysql.user WHERE User = ? AND Host = ?",
        plugin, name, host, as: Int64
      ).first?
      return false unless matches == 1

      # Bare plugin (auth_socket/unix_socket pattern): a matching plugin
      # column is sufficient - no auth string to verify.
      return true unless plugin_hash_string || plugin_auth_string

      # With a hash/auth string, verify the account's authentication_string
      # matches server-side as well. With a salt, the stored value is the
      # pre-computed deterministic hash (user.py's own order:
      # plugin_hash_string, then salt, then the raw auth string), not the
      # plaintext the task asked for - comparing the plaintext against a
      # server-hashed authentication_string never matched, so every warm
      # run re-issued the ALTER (wiggels.snipeit, round 1500042).
      want = if plugin_hash_string
               plugin_hash_string
             elsif (salt_val = @salt) && plugin_auth_string
               PluginHelpers::MysqlSaltedHash.hash(plugin_auth_string, salt_val)
             else
               plugin_auth_string
             end
      auth_matches = db.query_all(
        "SELECT authentication_string = ? FROM mysql.user WHERE User = ? AND Host = ?",
        want, name, host, as: Int64
      ).first?
      auth_matches == 1
    rescue
      false
    end

    # What the given plaintext password hashes to under
    # mysql_native_password, computed by the server itself the way real
    # computes it before every password-based CREATE/ALTER USER
    # (the Ansible module: `SELECT CONCAT('*',
    # UCASE(SHA1(UNHEX(SHA1(...)))))`).
    private def native_password_hash(db : DB::Database, password : String) : String
      db.query_one("SELECT CONCAT('*', UCASE(SHA1(UNHEX(SHA1(?)))))", password, as: String)
    rescue ex : MySql::Connection::PacketError
      raise mysql_auth_statement_error(ex)
    end

    # Runs a CREATE/ALTER USER auth statement, surfacing a server
    # rejection in the shape Ansible's module fails with: its
    # `except mysql_driver.Error as e: module.fail_json(msg=to_native(e))`
    # passes pymysql's own str(Exception) through, which is the
    # `(errno, "message")` tuple form.
    private def exec_auth_statement(db : DB::Database, sql : String) : Nil
      db.exec sql
    rescue ex : MySql::Connection::PacketError
      raise mysql_auth_statement_error(ex)
    end

    # pymysql's str(Exception) shape for a server error, reconstructed by
    # DbErrors from the server's own message text (the vendored driver
    # drops the errno). nil keeps the generic DbErrors shape rather than
    # inventing an errno.
    private def pymysql_error(ex : MySql::Connection::PacketError) : String?
      PluginHelpers::DbErrors.pymysql_error(ex.message || "")
    end

    # Python's repr of a str in its single-quote form - what repr() of a
    # (user, host) params tuple renders ("('u6', 'localhost')").
    private def python_str_repr_single(s : String) : String
      "'#{s.gsub("\\", "\\\\").gsub('\'', "\\'")}'"
    end

    # Wraps a driver PacketError in Ansible's failure shape when the errno
    # is recoverable, re-raises it unchanged otherwise (the generic
    # DbErrors shape stays for everything this path cannot pin).
    #
    # That is exactly how a server without mysql_native_password loaded
    # (MySQL 8.4+ ships it disabled by default) rejects the
    # IDENTIFIED WITH mysql_native_password statement above, so the errno
    # is reconstructed rather than version-sniffed.
    private def mysql_auth_statement_error(ex : MySql::Connection::PacketError) : Exception
      if msg = pymysql_error(ex)
        ModuleFailError.new(msg)
      else
        ex
      end
    end

    # True when the account's current authentication_string already
    # equals the given mysql_native_password hash, so no ALTER is needed.
    private def password_already_matches?(db : DB::Database, name : String, host : String, hash : String) : Bool
      # Does the comparison entirely server-side rather than pulling
      # mysql.user.authentication_string back through the driver as a
      # value - that column is LONGTEXT on the wire, a MySQL protocol
      # type this vendored driver's type table has no `read` for at all
      # (`MySql::Type::LongBlob` has no override, only the base
      # `raise "not supported read"`). The comparison is wrapped in
      # COUNT(*) so the result's wire type doesn't depend on the
      # server: MySQL reports a bare `authentication_string = ?`
      # boolean as LONGLONG (readable as Int64) but MariaDB reports
      # the very same expression as Int32, and the driver has no
      # read(Int32) - the `as: Int64` cast raised
      # ColumnTypeMismatchError that the rescue below swallowed as
      # "doesn't match", so on MariaDB every warm run re-issued the
      # ALTER (fiaasco.mariadb's warm idempotency, round 2400001;
      # COUNT(*) is LONGLONG on both servers). A NULL authentication
      # string simply matches no row (count 0), matching Ansible's
      # current_pass_hash != encrypted_password on an unset password.
      matches = db.query_one(
        "SELECT COUNT(*) FROM mysql.user WHERE User = ? AND Host = ? AND authentication_string = ?",
        name, host, hash, as: Int64
      )
      matches > 0
    rescue
      false
    end

    # Applies priv: (if given) when the account's current grants differ
    # from it. The change plan is computed by
    # PluginHelpers::MysqlPrivileges.plan_changes (pure logic, mirroring
    # real community.mysql's privilege diffing); an empty plan means the
    # account already matches and nothing is reported changed - notably
    # the baseline "*.*:USAGE" spec, whose desired entry equals the
    # identity USAGE row every account carries. The success msg comes from
    # MysqlPrivileges.priv_change_msg (real's own privilege-loop wording).
    # Returns {early_result, changed, priv_msg} the same way
    # #create_or_update_account does - changed carries forward the value
    # the caller already had if nothing here needed to change, and
    # priv_msg is the privilege wording for the caller's msg composition.
    private def apply_priv_if_needed(
      db : DB::Database, name : String, host : String, exists : Bool, changed : Bool, priv : String?,
      append_privs : Bool, check_mode : Bool,
    ) : {PluginResult?, Bool, String?}
      return {nil, changed, nil} unless priv

      desired = PluginHelpers::MysqlPrivileges.desired_grants(priv)
      current = exists ? current_grants(db, name, host) : Hash(String, Set(String)).new
      ops = PluginHelpers::MysqlPrivileges.plan_changes(desired, current, append_privs, name)
      return {nil, changed, nil} if ops.empty?

      msg = PluginHelpers::MysqlPrivileges.priv_change_msg(desired, current, append_privs, name) ||
            "User unchanged"

      return {PluginResult.new(changed: true, failed: false, msg: msg), changed, nil} if check_mode

      execute_grant_plan(db, name, host, ops)
      # Real books the privilege branch of an update by comparing the
      # account's grants from before the privilege loop against a fresh
      # SHOW GRANTS after it (its own `changed = changed or (curr_priv !=
      # after_priv)` tail in user_mod), NOT by whether statements were
      # planned: a planned GRANT the server treats as a no-op still
      # executes and still books changed=false, keeping the "Privileges
      # updated: granted [...]" msg the intersect loop set before
      # executing. Round 4310000's residual leaf: append_privs: true
      # re-adding *.*:USAGE on an account that already holds other global
      # privileges - MySQL only surfaces the baseline USAGE row when
      # nothing else is granted on *.*, so the spec's desired USAGE is
      # always "missing" from such an account's parsed grants and the
      # GRANT is planned every time, yet grants it nothing. Mirrors real
      # by re-reading and comparing (the create path never runs this
      # comparison - real's user_add unconditionally reports changed).
      if exists
        after = current_grants(db, name, host)
        changed = true unless after == current
      end
      {nil, changed, msg}
    end

    private def ensure_absent(db : DB::Database, name : String, host : String, exists : Bool, check_mode : Bool) : PluginResult
      return PluginResult.new(changed: false, failed: false, msg: "User doesn't exist") unless exists
      return PluginResult.new(changed: true, failed: false, msg: "User deleted") if check_mode

      db.exec "DROP USER #{quote_str(name)}@#{quote_str(host)}"
      PluginResult.new(changed: true, failed: false, msg: "User deleted")
    end

    private def user_exists?(db : DB::Database, name : String, host : String) : Bool
      db.query_all("SELECT User FROM mysql.user WHERE User = ? AND Host = ?", name, host, as: String).size > 0
    end

    private def user_hosts(db : DB::Database, name : String) : Array(String)
      db.query_all("SELECT Host FROM mysql.user WHERE User = ?", name, as: String)
    end

    # `host_all: true` (dev-sec mysql_hardening's own "Ensure that the
    # root password is present" / "Ensure that anonymous users are
    # absent" tasks) operates on every existing host row for *name*
    # instead of a single `host:`. mysql_user.py fails outright when no row
    # exists (`host_all parameter cannot be used when adding a user`) - it
    # never invents an account, even one.
    private def ensure_present_all_hosts( # ameba:disable Metrics/CyclomaticComplexity
db : DB::Database, name : String, existing_hosts : Array(String),
                                         password : String?, update_password : String,
                                         plugin : String?, plugin_hash_string : String?, plugin_auth_string : String?, check_mode : Bool) : PluginResult
      if existing_hosts.empty?
        return PluginResult.new(changed: false, failed: true,
          msg: "host_all parameter cannot be used when adding a user")
      end

      changed = false
      auth_msg = nil
      # Real validates an `encrypted:` hash per host inside its password
      # branch; doing it once before the loop fails the same first host.
      if password && @encrypted && server_supports_mysql_native_password? && !native_hash_string?(password)
        raise ModuleFailError.new(INVALID_ENCRYPTED_HASH_MSG)
      end
      hash = password ? (@encrypted ? password : native_password_hash(db, password)) : nil
      existing_hosts.each do |host|
        next unless needs_auth_update?(db, name, host, password, hash, update_password, plugin, plugin_hash_string, plugin_auth_string)
        # Real's user_mod loops the account's hostnames and its password
        # branch leaves "Password updated (new style)" behind on each
        # ALTER it issues (check mode: "Password updated"); the
        # plugin/auth branch leaves the "User unchanged" default even
        # when it ALTERs - so only a password change contributes wording
        # here, and the last changed host's wording wins. password_changed
        # is set before the check-mode gate, so a check-mode change
        # reports it too.
        if check_mode
          auth_msg = "Password updated" if password
          @password_changed = JSON::Any.new(true)
          return PluginResult.new(changed: true, failed: false, msg: auth_msg || "User unchanged")
        end

        if password
          auth_msg = apply_password_change(db, name, host, password)
        else
          clause = build_auth_clause(db, nil, plugin, plugin_hash_string, plugin_auth_string)
          exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)}#{clause}"
          @password_changed = JSON::Any.new(true)
        end
        changed = true
      end

      PluginResult.new(changed: changed, failed: false, msg: auth_msg || "User unchanged")
    end

    # One account's password change, user_mod's shared branch (the single
    # host and host_all loops run the same code in real). Returns the msg
    # that branch leaves behind.
    private def apply_password_change(db : DB::Database, name : String, host : String, password : String) : String
      unless server_supports_mysql_native_password?
        if @encrypted
          raise ModuleFailError.new(ENCRYPTED_UNSUPPORTED_UPDATE_MSG)
        end
        exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)} IDENTIFIED BY #{quote_str(password)}"
        @password_changed = JSON::Any.new(true)
        return "Password updated"
      end

      if @encrypted && !native_hash_string?(password)
        raise ModuleFailError.new(INVALID_ENCRYPTED_HASH_MSG)
      end
      hash = @encrypted ? password : native_password_hash(db, password)

      if use_old_user_mgmt?
        exec_auth_statement db, "SET PASSWORD FOR #{quote_str(name)}@#{quote_str(host)} = #{quote_str(hash)}"
        @password_changed = JSON::Any.new(true)
        return "Password updated (old style)"
      end

      exec_auth_statement db, "ALTER USER #{quote_str(name)}@#{quote_str(host)} IDENTIFIED WITH mysql_native_password AS #{quote_str(hash)}"
      @password_changed = JSON::Any.new(true)
      "Password updated (new style)"
    end

    private def needs_auth_update?(db : DB::Database, name : String, host : String,
                                   password : String?, hash : String?, update_password : String, plugin : String?,
                                   plugin_hash_string : String?, plugin_auth_string : String?) : Bool
      return false unless update_password == "always" && (password || plugin)

      # Diff the existing hash (or plugin column, for non-password auth)
      # per host before deciding to ALTER, matching the per-host path's
      # idempotency (see the long comment in ensure_present_all_hosts's
      # original loop for the round-24 devsec.mysql_hardening bug). Without
      # mysql_native_password (MySQL 9.7+) real never compares - its branch
      # always re-issues the ALTER.
      if password
        return true unless server_supports_mysql_native_password?
        return false unless hash
        !password_already_matches?(db, name, host, hash)
      else
        pl = plugin || return false
        !plugin_matches?(db, name, host, pl, plugin_hash_string, plugin_auth_string)
      end
    end

    private def ensure_absent_all_hosts(db : DB::Database, name : String, existing_hosts : Array(String), check_mode : Bool) : PluginResult
      return PluginResult.new(changed: false, failed: false, msg: "User doesn't exist") if existing_hosts.empty?
      return PluginResult.new(changed: true, failed: false, msg: "User deleted") if check_mode

      existing_hosts.each { |host| db.exec "DROP USER #{quote_str(name)}@#{quote_str(host)}" }
      PluginResult.new(changed: true, failed: false, msg: "User deleted")
    end

    private def current_grants(db : DB::Database, name : String, host : String) : Hash(String, Set(String))
      rows = db.query_all("SHOW GRANTS FOR #{quote_str(name)}@#{quote_str(host)}", as: String)
      PluginHelpers::MysqlPrivileges.current_grants(rows)
    end

    private def execute_grant_plan(db : DB::Database, name : String, host : String,
                                   ops : Array(PluginHelpers::MysqlPrivileges::Op)) : Nil
      account = "#{quote_str(name)}@#{quote_str(host)}"
      ops.each do |op|
        target = quote_target(op.target)
        case op.kind
        when :revoke_all
          # Not `REVOKE ALL PRIVILEGES, GRANT OPTION ON ...` - MariaDB
          # rejects that combined form outside the global *..* scope
          # (error 1064), so the option is a separate :revoke_grant_option
          # op planned only when the account holds it.
          exec_revoke_statement db, "REVOKE ALL PRIVILEGES ON #{target} FROM #{account}"
        when :revoke_grant_option
          exec_revoke_statement db, "REVOKE GRANT OPTION ON #{target} FROM #{account}"
        when :revoke
          exec_revoke_statement db, "REVOKE #{op.privileges.join(", ")} ON #{target} FROM #{account}"
        when :grant
          list, clause = PluginHelpers::MysqlPrivileges.grant_parts(op.privileges)
          exec_grant_statement db, "GRANT #{list} ON #{target} TO #{account}#{clause}",
            list, target, name, host
        end
      end
    end

    # Runs one REVOKE, surfacing a server rejection the way real's module
    # does: privileges_revoke has no wrapper of its own, so the raw
    # pymysql error string reaches fail_json ("(errno, \"message\")").
    private def exec_revoke_statement(db : DB::Database, sql : String) : Nil
      db.exec sql
    rescue ex : MySql::Connection::PacketError
      if msg = pymysql_error(ex)
        raise ModuleFailError.new(msg)
      end
      raise ex
    end

    # Runs one GRANT, surfacing a server rejection through real's
    # privileges_grant wrapper (user.py): "Error granting privileges,
    # invalid priv string: <privs> , params: <params>, query: <query> ,
    # exception: <pymysql error>." - where privs is the comma-joined list
    # WITHOUT spaces that real interpolates, params is the Python tuple
    # repr of (user, host), and query is real's raw statement with %s
    # placeholders for the account. Only ProgrammingError,
    # OperationalError and InternalError hit the wrapper; anything else
    # re-raises raw.
    private def exec_grant_statement(db : DB::Database, sql : String, priv_list : String,
                                     target : String, name : String, host : String) : Nil
      db.exec sql
    rescue ex : MySql::Connection::PacketError
      if py = pymysql_error(ex)
        priv_string = priv_list.gsub(", ", ",")
        params = "(#{python_str_repr_single(name)}, #{python_str_repr_single(host)})"
        query = "GRANT #{priv_string} ON #{target} TO %s@%s"
        raise ModuleFailError.new("Error granting privileges, invalid priv string: #{priv_string} , " \
                                  "params: #{params}, query: #{query} , exception: #{py}.")
      end
      raise ex
    end

    private def quote_str(s : String) : String
      PluginHelpers::SqlQuoting.quote_str(s)
    end

    private def quote_ident(s : String) : String
      PluginHelpers::SqlQuoting.mysql_quote_ident(s)
    end

    # "db.table" -> "`db`.`table`"; "*" components (db.* / *.*) are left
    # bare since MySQL's GRANT syntax doesn't accept a quoted wildcard.
    private def quote_target(target : String) : String
      db_part, _, table_part = target.partition('.')
      quoted_db = db_part == "*" ? "*" : quote_ident(db_part)
      quoted_table = table_part == "*" ? "*" : quote_ident(table_part)
      "#{quoted_db}.#{quoted_table}"
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MysqlUserPlugin.new(config)
plugin.run
