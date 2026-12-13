#!/usr/bin/env crystal

require "json"
require "mysql"
require "base64"
require "compress/gzip"
require "xz"
require "bz2"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/mysql_connection"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # MySQL database plugin - creates/removes a database.
  # Compatible with Ansible's community.mysql.mysql_db module.
  #
  # Talks to the server directly over MySQL's own wire protocol (Ansible's own community.mysql collection does the same, via PyMySQL)
  # using a fork of the official crystal-lang/crystal-mysql driver - see
  # https://github.com/weirdbricks/crystal-mysql for the caching_sha2_password
  # (MySQL 8+) and SSL fixes this plugin depends on; upstream, as of
  # 0.17.0, can't connect to a stock MySQL 8+ server at all.
  #
  # Supported parameters:
  # - name: database name (required)
  # - state: present (default) / absent
  # - encoding: charset name for CREATE DATABASE (e.g. "utf8mb4")
  # - collation: collation name for CREATE DATABASE
  # - login_host (default "localhost"), login_port (default 3306),
  #   login_user, login_password, login_unix_socket (takes precedence
  #   over login_host/login_port when given)
  # - state: dump / import: shells out to `mysqldump`/`mysql` (Ansible's own module does the same - dump/restore need the actual
  #   client binaries, there's no wire-protocol equivalent of "give me a
  #   full logical SQL dump"). `target:` is required for both.
  #   Ansible pipes dump/import through `gzip`/`bzip2`/`xz`/`zstd` shell
  #   binaries for a compressed `target:`; this plugin instead reads/
  #   writes `.gz`/`.xz`/`.bz2` natively via `Compress::Gzip`
  #   (stdlib)/`Compress::XZ`/`Compress::BZ2`, matching this codebase's
  #   general preference for native codecs over shelling out where one's
  #   already available (`archive.cr` already depends on all three for
  #   the same reason) - `.zst` shells out to the `zstd` CLI binary
  #   instead (no Crystal zstd binding vendored here), which is actually
  #   what Ansible's own module does for `.zst` too
  #   (`module.get_bin_path('zstd', True)`, piped through a subprocess -
  #   verified against its actual source), so this one codec isn't a step
  #   down from Ansible's own behavior the way it would be for the
  #   other three. Command shape (`mysqldump
  #   --user=U --password='PW' --host=H --port=P dbname --quick` /
  #   `mysql --user=U --password='PW' --host=H --port=P --one-database
  #   dbname < target`, including the `--quick`/`--one-database` flags
  #   defaulting on) and the always-`changed: true`-on-success behavior
  #   (dump/import are not idempotency-checked at all, unlike
  #   present/absent above) verified against a `ansible-playbook`
  #   run with `community.mysql.mysql_db` against a real MariaDB 11
  #   server, not assumed from the docs.
  # - state: dump/import only: `config_file:` (a `my.cnf`-format options
  #   file, passed as `--defaults-extra-file=` - Ansible's own
  #   mysqldump/mysql invocation demands this be the very first flag, so
  #   it's built first here too, not just appended anywhere) /
  #   `restrict_config_file:` (bool - `--defaults-file=` instead, meaning
  #   *only* `config_file:` is read, no other implicit option files).
  #   When `login_password:` is given alongside `config_file:`,
  #   `config_file:` is not passed as its own defaults flag but pulled
  #   into the staged temp defaults file via `!include` so the password
  #   still never lands on argv - see #stages_defaults_file?.
  #   `name: all` (Ansible has no separate `all_databases:` boolean
  #   param at all despite this plugin's own prior doc comment claiming
  #   otherwise - verified against its actual `argument_spec` - it's
  #   triggered by passing the literal db name `all`) uses
  #   `--all-databases` for dump and skips `--one-database <name>`
  #   entirely for import, matching Ansible's own `db_dump`/
  #   `db_import`.
  # - state: dump only: `single_transaction:`/`skip_lock_tables:`/
  #   `hex_blob:` (bools), `ignore_tables:` (comma-separated
  #   `database_name.table_name` entries, one `--ignore-table=` per
  #   entry), `master_data:` (0 (default, omitted)/1/2 -
  #   `--master-data=N`; Ansible switches to `--source-data=N` for
  #   MySQL, not MariaDB, servers at 8.2.0+, a version/implementation
  #   check this plugin doesn't replicate - `--master-data=` is accepted
  #   by every server this project targets, a documented simplification),
  #   `dump_extra_args:` (a raw string appended as-is, same "no
  #   validation, passed straight through" treatment as `mysqldump`
  #   itself gives it).
  # - chdir: change the working directory once the driver gate and the
  #   empty-name exit have passed, so dump/import resolve relative paths
  #   against it; a directory that cannot be entered fails the task with
  #   Python's os.chdir OSError text (mysql_db.py does this before the
  #   state/target checks and before mysql_connect)
  # - check_mode
  #
  # Not implemented: encoding:/collation: validation against the
  # server's actually supported charsets - an invalid value is passed
  # straight through and surfaces as whatever error the server itself
  # returns; dump/import's own `--default-character-set=`.
  class MysqlDbPlugin < BasePlugin
    # Ansible 2.19.11's exit_json for present/absent (live-verified with
    # community.mysql 5.0.2, `{{ r | to_json }}`, MySQL 8.4):
    # changed, db, db_list, executed_commands, failed - with no `msg` key
    # at all on those paths. `executed_commands` is absent in check mode
    # (Ansible returns a different exit_json before ever touching the
    # executed_commands list). Dump/import lead with msg instead.
    private SUCCESS_KEY_ORDER = %w[changed db db_list executed_commands msg failed]

    private CHECK_KEY_ORDER = %w[changed db db_list failed]

    def execute : PluginResult
      if err = pre_dispatch_error
        return err
      end

      raw_name = @params["name"]? || @params["db"]?

      state = @params["state"]? || "present"
      check_mode = true?(@params["_ansible_check_mode"]?)

      # Ansible's `name:` is `type='list', elements='str'` - a YAML
      # scalar and a list both work, and a multi-name run reports BOTH
      # shapes (`db` is the names joined by a space, `db_list` the list
      # itself). An empty name exits early, changed: false, with the raw
      # value and an empty db_list.
      db_list = normalize_db_list(raw_name)
      if db_list.empty?
        return PluginResult.new(changed: false, failed: false, db: JSON::Any.new([] of JSON::Any),
          db_list: JSON::Any.new([] of JSON::Any), failed_flag: true, key_order: SUCCESS_KEY_ORDER)
      end

      if err = pre_state_failure(db_list)
        return err
      end

      db_name = db_list.join(" ")
      json_db = JSON::Any.new(db_name)
      json_db_list = json_strings(db_list)

      if dump_or_import?(state)
        # The dump/import CLI takes the space-joined (and stripped)
        # database name, exactly like real's `' '.join(db)` - the raw
        # task text (`name: foo,bar` or `name: " foo "`) never reaches
        # mysqldump/mysql.
        return run_dump_or_import(state, db_name, db_name, db_list, json_db, json_db_list)
      end

      uri = connection_uri

      PluginHelpers::MysqlConnection.open(uri) do |dbcon|
        server_version = dbcon.query_one("SELECT VERSION()", as: String)
        existing = dbcon.query_all("SHOW DATABASES", as: String)

        result = case state
                 when "present"
                   ensure_present(dbcon, db_list, db_name, existing, json_db, json_db_list, check_mode)
                 when "absent"
                   ensure_absent(dbcon, db_list, db_name, existing, json_db, json_db_list, check_mode)
                 else
                   PluginResult.new(changed: false, failed: true, msg: "state must be 'present' or 'absent', got '#{state}'")
                 end
        # Upstream warn order matters when both apply (a MariaDB server on
        # a MySQLdb host): the connector warn fires inside mysql_connect and
        # the MariaDB one right after it, so this result's warnings list
        # keeps that order.
        PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result)
        PluginHelpers::MysqlConnection.add_mariadb_warning(result, server_version)
      end
    rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
      # The connector warn fires inside mysql_connect, before the driver's
      # own connect raises, so a failed connection's fail_json carries it in
      # real too. mysql_db.py also branches on os.path.exists(config_file),
      # naming the missing option file instead of the credentials.
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
        PluginHelpers::MysqlConnection.connect_failed_result(@params, @vars, ex, check_option_file: true))
    rescue ex : MySql::Connection::PacketError
      PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(PluginHelpers::DbErrors.query_failed(ex, "MySQL"))
    end

    # mysql_db.py's body opens with the driver gate (mysql_driver_fail_msg
    # when neither PyMySQL nor MySQLdb imports) before even the empty-name
    # handling, so a target without either driver fails here no matter what
    # the task asked for - including check mode and dump/import. The
    # missing-name failure follows the gate: Ansible's `name:` param has
    # `aliases: [db]` - same bug class fixed for
    # postgresql_db/postgresql_user in round 43 (robertdebock.postgres): a
    # real playbook writing `db: mydb` (the alias) got "missing required
    # argument: name" no matter what `db:` was set to.
    private def pre_dispatch_error : PluginResult?
      if err = PluginHelpers::MysqlConnection.mysql_driver_missing_result(@vars)
        return err
      end

      unless @params["name"]? || @params["db"]?
        return PluginResult.new(changed: false, failed: true, msg: "missing required argument: name")
      end

      # PyMySQL fails a connect_timeout outside (0, 31536000] from its own
      # __init__ range check, before any socket exists; the shard would
      # otherwise drop such a value and hang for the OS's connect timeout
      # (see MysqlConnection.connect_timeout_out_of_range?). Real connects
      # before its state branches, so this also covers dump/import.
      if PluginHelpers::MysqlConnection.connect_timeout_out_of_range?(@params)
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connection_failed_result(@params, @vars, check_option_file: true,
            detail_override: PluginHelpers::MysqlConnection::CONNECT_TIMEOUT_RANGE_MSG))
      end

      nil
    end

    private def dump_or_import?(state : String) : Bool
      state == "dump" || state == "import"
    end

    private def ensure_present(
      db : DB::Database, db_list : Array(String), db_name : String, existing : Array(String),
      json_db : JSON::Any, json_db_list : JSON::Any, check_mode : Bool,
    ) : PluginResult
      missing = db_list.reject { |each| existing.includes?(each) }
      return PluginResult.new(changed: !missing.empty?, failed: false, db: json_db, db_list: json_db_list,
        failed_flag: true, key_order: CHECK_KEY_ORDER) if check_mode

      if missing.empty?
        return PluginResult.new(changed: false, failed: false, db: json_db, db_list: json_db_list,
          executed_commands: json_strings(Array(String).new), failed_flag: true, key_order: SUCCESS_KEY_ORDER)
      end

      encoding = @params["encoding"]?
      collation = @params["collation"]?
      # Ansible binds encoding/collation as query parameters, which
      # reach the server as single-quoted string literals - MySQL accepts
      # both a bare identifier and a string literal for CHARACTER SET/
      # COLLATE, so quote_str here matches real behavior AND makes
      # arbitrary text (a "utf8mb4" with a hyphen, a collation carrying an
      # embedded quote) injection-safe without any character allow-list.
      clause = String.build do |str|
        str << " CHARACTER SET " << quote_str(encoding) if encoding
        str << " COLLATE " << quote_str(collation) if collation
      end

      executed = missing.map do |each|
        # Ansible reports the statement as its driver *mogrified* it,
        # i.e. the CREATE DATABASE line with the parameters interpolated -
        # exactly the text this plugin sends.
        statement = "CREATE DATABASE #{quote_ident(each)}#{clause}"
        db.exec statement
        statement
      end

      PluginResult.new(changed: true, failed: false, db: json_db, db_list: json_db_list,
        executed_commands: json_strings(executed), failed_flag: true, key_order: SUCCESS_KEY_ORDER)
    end

    private def ensure_absent(
      db : DB::Database, db_list : Array(String), db_name : String, existing : Array(String),
      json_db : JSON::Any, json_db_list : JSON::Any, check_mode : Bool,
    ) : PluginResult
      present = db_list.select { |each| existing.includes?(each) }
      return PluginResult.new(changed: !present.empty?, failed: false, db: json_db, db_list: json_db_list,
        failed_flag: true, key_order: CHECK_KEY_ORDER) if check_mode

      if present.empty?
        return PluginResult.new(changed: false, failed: false, db: json_db, db_list: json_db_list,
          executed_commands: json_strings(Array(String).new), failed_flag: true, key_order: SUCCESS_KEY_ORDER)
      end

      executed = present.map do |each|
        statement = "DROP DATABASE #{quote_ident(each)}"
        db.exec statement
        statement
      end

      PluginResult.new(changed: true, failed: false, db: json_db, db_list: json_db_list,
        executed_commands: json_strings(executed), failed_flag: true, key_order: SUCCESS_KEY_ORDER)
    end

    # Ansible's `name:` is a list; krikri's param channel hands a YAML
    # list over as its JSON encoding (the same convention mysql_query's
    # own `query:` parsing follows), so decode that shape here.
    # Ansible's `name:` accepts a scalar or a list; either way it
    # arrives here as a list of names.
    private def normalize_db_list(raw) : Array(String)
      names = if raw.is_a?(Array)
                raw.as_a.map(&.to_s)
              elsif parsed = parse_name_list(raw.to_s)
                parsed
              else
                # The untemplated comma-joined list wire (`name: [foo, bar]`
                # reaches the plugin as "foo,bar"): Ansible's list type
                # splits a scalar on commas at argspec conversion, so a
                # one-element DB name cannot ride this wire - a literal
                # comma only ever arrives as its JSON form above.
                raw.to_s.split(',').reject(&.empty?)
              end
      # mysql_db.py strips every name right after the empty-name exit
      # (658) - `" foo "` looks up, creates and reports `foo`.
      names.map(&.strip)
    end

    private def parse_name_list(raw : String) : Array(String)?
      stripped = raw.strip
      return nil unless stripped.starts_with?('[')
      Array(String).from_json(stripped) rescue nil
    end

    private def json_strings(list : Array(String)) : JSON::Any
      JSON::Any.new(list.map { |item| JSON::Any.new(item) })
    end

    # The connection every state opens: real's mysql_connect takes the same
    # task params (no initial database), and connect_timeout bounds the
    # socket connect (issue #1961).
    private def connection_uri : String
      PluginHelpers::MysqlConnection.build_uri(
        host: @params["login_host"]?,
        port: @params["login_port"]?,
        user: @params["login_user"]?,
        password: @params["login_password"]?,
        unix_socket: @params["login_unix_socket"]?,
        config_file: @params["config_file"]? || "~/.my.cnf",
        tls: PluginHelpers::MysqlConnection.tls_options(@params),
        connect_timeout: @params["connect_timeout"]?,
      )
    end

    private def run_dump_or_import(state : String, name : String, db_name : String, db_list : Array(String), json_db : JSON::Any, json_db_list : JSON::Any) : PluginResult
      # state_target_failure already refused a missing target with
      # real's wording before the connect; this only satisfies the type.
      target = @params["target"]? || ""

      # mysql_db.py checks the argument-spec-normalized list, not the
      # raw name text: `name: [all]` is the all-databases form too.
      all_databases = db_list == ["all"]

      # mysql_db.py's mysql_connect runs before EVERY state branch, so a
      # dump/import task (its check-mode exit included) fails at
      # connect_timeout against an unreachable or unauthorized server
      # exactly like present/absent. Without this the mysqldump/mysql CLI's
      # own OS-level connect timeout governs the task, which is far longer
      # than the task's connect_timeout (issue #1976). Real queries the
      # server right after connecting (get_server_implementation), so the
      # version read is part of the same check - and the same connection
      # then runs real's database-existence walk (issue #1983), whose
      # outcome the state branches consume: dump refuses a missing
      # database before anything else, import creates it first.
      missing = [] of String
      created = [] of String
      server_version : String? = nil
      begin
        PluginHelpers::MysqlConnection.open(connection_uri) do |dbcon|
          server_version = dbcon.query_one("SELECT VERSION()", as: String)
          missing = all_databases ? missing : walk_missing_databases(dbcon, db_list)

          if state == "dump" && !missing.empty?
            # Real fails the dump before its check-mode exit, so even
            # --check refuses a missing database (mysql_db.py's dump
            # branch). The name list rides Python %r, like mysql_user's
            # pymysql tuple form.
            return wrap_dump_import_warning(
              PluginResult.new(changed: false, failed: true,
                msg: "Cannot dump database(s) #{python_repr(missing.join(", "))} - not found"),
              server_version)
          end

          check_mode = true?(@params["_ansible_check_mode"]?)
          if check_mode
            # Real connects before the check-mode exit (mysql_db.py's
            # mysql_connect precedes the state branches), so the
            # check-mode result carries the connector warning there.
            # Its dump/import exit_json reports changed plus the db
            # shapes and nothing else - the msg this result used to
            # invent ("Would dump database ...") has no real
            # counterpart.
            return wrap_dump_import_warning(
              PluginResult.new(changed: true, failed: false, db: json_db, db_list: json_db_list,
                failed_flag: true, key_order: CHECK_KEY_ORDER),
              server_version)
          end

          created.concat(create_missing_databases(dbcon, missing)) if state == "import"
        end
      rescue ex : DB::ConnectionRefused | PluginHelpers::MysqlConnection::ConnectFailure
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::MysqlConnection.connect_failed_result(@params, @vars, ex, check_option_file: true))
      rescue ex : MySql::Connection::PacketError
        return PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(
          PluginHelpers::DbErrors.query_failed(ex, "MySQL"))
      rescue ex
        # A CREATE DATABASE the server refuses is real's own
        # "error creating database: %s" fail_json (the import branch's
        # db_create wrapper), not a connection failure.
        return wrap_dump_import_warning(
          PluginResult.new(changed: false, failed: true, msg: "error creating database: #{ex.message}"),
          server_version)
      end

      result = state == "dump" ? run_dump(name, target, db_name, db_list, json_db, json_db_list) : run_import(name, target, db_name, db_list, json_db, json_db_list)
      # Real's import exit_json always carries executed_commands (the
      # CLI command string and the CREATE statements when the create
      # ran); the CLI command string itself stays the native-codec
      # divergence noted in run_import, so an empty list stands for it.
      result.extra["executed_commands"] = json_strings(created) if state == "import"
      # dump/import shell out to the mysql/mysqldump CLI instead of a
      # plugin-side DB connect; real's mysql_connect still precedes
      # db_dump/db_import, so the warning rides those results too (the
      # rc!=0 fail_json's and "target does not exist" failure included).
      wrap_dump_import_warning(result, server_version)
    end

    # Real checks each requested database with a parameterized
    # information_schema.SCHEMATA query; SHOW DATABASES answers the same
    # question with the same privilege visibility, in one round trip,
    # and is what this plugin's present/absent walk already reads. One
    # known spelling gap: SCHEMA_NAME's comparison collation is
    # case-insensitive, so real matches `mydb` against a stored `MYDB`
    # where this byte-exact list read would not - only reachable with
    # mixed-case names on a case-sensitive system.
    private def walk_missing_databases(dbcon : DB::Database, db_list : Array(String)) : Array(String)
      existing = dbcon.query_all("SHOW DATABASES", as: String)
      db_list.reject { |each| existing.includes?(each) }
    end

    # Real creates every missing database before importing into it, on
    # the same connection, with the module's own encoding/collation
    # params - and reports the statements in the import result's
    # executed_commands.
    private def create_missing_databases(dbcon : DB::Database, missing : Array(String)) : Array(String)
      return [] of String if missing.empty?
      clause = String.build do |str|
        encoding = @params["encoding"]?
        collation = @params["collation"]?
        # Bound as query parameters in real, reaching the server as
        # single-quoted string literals - quote_str matches that (see
        # ensure_present's comment).
        str << " CHARACTER SET " << quote_str(encoding) if encoding
        str << " COLLATE " << quote_str(collation) if collation
      end
      missing.map do |each|
        statement = "CREATE DATABASE #{quote_ident(each)}#{clause}"
        dbcon.exec statement
        statement
      end
    end

    # get_server_implementation runs for EVERY state right after the
    # connect (mysql_db.py:738), so its MariaDB warn rides every
    # dump/import result the version read preceded - the walk failures,
    # the check-mode exits and the CLI results alike.
    private def wrap_dump_import_warning(result : PluginResult, server_version : String?) : PluginResult
      PluginHelpers::MysqlConnection.add_mariadb_warning(
        PluginHelpers::MysqlConnection.add_mysqldb_connector_warning(result),
        server_version || "")
    end

    # Python's repr of a str, for the %r the dump refusal carries: the
    # quote switches to double when the text holds a single quote and no
    # double quote, backslashes double, control characters \xNN-escape.
    private def python_repr(raw : String) : String
      quote = raw.includes?("'") && !raw.includes?("\"") ? "\"" : "'"
      escaped = String.build do |io|
        raw.each_char do |char|
          case char
          when '\\'     then io << "\\\\"
          when '\n'     then io << "\\n"
          when '\r'     then io << "\\r"
          when '\t'     then io << "\\t"
          when quote[0] then io << '\\' << char
          else
            if char.ord < 0x20 || char.ord == 0x7f
              io << "\\x" << char.ord.to_s(16).rjust(2, '0')
            else
              io << char
            end
          end
        end
      end
      "#{quote}#{escaped}#{quote}"
    end

    private def run_dump(name : String, target : String, db_name : String, db_list : Array(String), json_db : JSON::Any, json_db_list : JSON::Any) : PluginResult
      all_databases = name == "all"

      cmd = String.build do |cmd_str|
        cmd_str << "mysqldump " << config_file_flag << login_flags << " "
        cmd_str << (all_databases ? "--all-databases" : quote(name))
        cmd_str << " --skip-lock-tables" if true?(@params["skip_lock_tables"]?)
        cmd_str << " --single-transaction=true" if true?(@params["single_transaction"]?)
        cmd_str << " --quick"
        ignore_tables.each { |table| cmd_str << " --ignore-table=" << quote(table) }
        cmd_str << " --hex-blob" if true?(@params["hex_blob"]?)
        if master_data = @params["master_data"]?
          cmd_str << " --master-data=" << master_data unless master_data == "0"
        end
        cmd_str << " " << @params["dump_extra_args"] if @params["dump_extra_args"]?
      end

      result = remote_exec(mysql_client_wrapper(cmd))
      return PluginResult.new(changed: false, failed: true, msg: result[:stderr]) unless result[:exit_code] == 0

      write_target(target, result[:stdout])
      # dump/import lead with msg in Ansible's own exit_json (and carry the
      # shell command it ran in executed_commands, which this plugin's
      # native-codec path does not build as a single string).
      PluginResult.new(changed: true, failed: false, msg: "", db: json_db, db_list: json_db_list,
        key_order: SUCCESS_KEY_ORDER)
    rescue ex
      PluginResult.new(changed: false, failed: true, msg: "Failed to write dump to #{target}: #{ex.message}")
    end

    private def run_import(name : String, target : String, db_name : String, db_list : Array(String), json_db : JSON::Any, json_db_list : JSON::Any) : PluginResult
      return PluginResult.new(changed: false, failed: true, msg: "target #{target} does not exist") unless remote_file_exists?(target)

      sql_path = read_target_as_sql_file(target)
      cmd = String.build do |cmd_str|
        cmd_str << "mysql " << config_file_flag << login_flags
        cmd_str << " --one-database " << quote(name) unless name == "all"
      end
      cmd += " < #{quote(sql_path)}"
      result = remote_exec(mysql_client_wrapper(cmd))
      File.delete?(sql_path) if sql_path != target

      return PluginResult.new(changed: false, failed: true, msg: result[:stderr]) unless result[:exit_code] == 0
      # dump/import lead with msg in Ansible's own exit_json (and carry the
      # shell command it ran in executed_commands, which this plugin's
      # native-codec path does not build as a single string).
      PluginResult.new(changed: true, failed: false, msg: "", db: json_db, db_list: json_db_list,
        key_order: SUCCESS_KEY_ORDER)
    rescue ex
      PluginResult.new(changed: false, failed: true, msg: "Failed to import #{target}: #{ex.message}")
    end

    # mysqldump/mysql demand --defaults-extra-file/--defaults-file be the
    # very first option - built and prepended separately from
    # login_flags for that reason, not folded into it.
    private def config_file_flag : String
      # When staging is active the temp defaults file STANDS IN for
      # config_file (it !include's it - see stages_defaults_file?), so
      # the single defaults flag on argv is the staged one, emitted by
      # login_flags; config_file itself is never a flag in that case.
      return "" if stages_defaults_file?
      config_file = @params["config_file"]?
      return "" unless config_file

      flag = true?(@params["restrict_config_file"]?) ? "--defaults-file=" : "--defaults-extra-file="
      "#{flag}#{quote(config_file)} "
    end

    # When a login_password was given, stage the credentials into a
    # temporary 0600 defaults file instead of `--password=` on the
    # command line: the cleartext would otherwise sit in the tool's
    # argv, readable from the target's /proc/<pid>/cmdline by any local
    # user for the dump/import's duration. Same pattern as
    # postgresql_db.cr's .pgpass staging - the password is base64-framed
    # in the command string so it never appears in argv at all, and the
    # file is 0600 and always removed, preserving the tool's exit code.
    #
    # This now stages even when the user also passed config_file: (it
    # used to keep the --password= argv form there, putting the password
    # in the target's `ps`). Both files cannot simply ride on argv - the
    # client honors only the FIRST --defaults-extra-file (a second one
    # is rejected outright: `unknown variable 'defaults-extra-file=...'`)
    # - and MYSQL_PWD=... for the client command is no substitute: a
    # probed real mariadb 11.8 client (password argument captured at
    # mysql_real_connect) uses an option-file password INSTEAD of
    # MYSQL_PWD, so config_file's password would beat login_password,
    # the opposite of Ansible's precedence, where the argv --password=
    # always wins over every option file (MySQL also marks MYSQL_PWD
    # deprecated). So one merged staged file it is: it !include's
    # config_file FIRST and declares its own [client] password AFTER
    # the include - option files are processed in order and the LAST
    # occurrence wins (verified the same way against the real client,
    # both include orders) - which gives login_password precedence over
    # config_file's password exactly like Ansible's argv flag, while the
    # password itself lives only in the 0600 file. `!include` is
    # documented by both mysql (Oracle) and mariadb. With
    # restrict_config_file: the staged file is passed as --defaults-file=
    # (see login_flags) so the usual implicit option files stay excluded,
    # mirroring what --defaults-file=config_file would have read.
    private def stages_defaults_file? : Bool
      pw = @params["login_password"]?
      !pw.nil? && !pw.empty?
    end

    private def defaults_file_prefix : String
      return "" unless stages_defaults_file?
      content = ""
      # config_file FIRST, our [client] block after it - the order is
      # what makes login_password win, see stages_defaults_file?.
      content += "!include #{@params["config_file"]}\n" if @params["config_file"]?
      content += "[client]\n"
      content += "user=#{@params["login_user"]}\n" if @params["login_user"]?
      content += "password=#{@params["login_password"]}\n"
      encoded = Base64.strict_encode(content)
      "__krikri_mydefaults=$(mktemp); printf %s #{quote(encoded)} | base64 -d > \"$__krikri_mydefaults\"; chmod 600 \"$__krikri_mydefaults\"; "
    end

    private def defaults_file_cleanup : String
      return "" unless stages_defaults_file?
      "; __krikri_rc=$?; rm -f \"$__krikri_mydefaults\"; exit $__krikri_rc"
    end

    private def mysql_client_wrapper(cmd : String) : String
      "#{defaults_file_prefix}#{cmd}#{defaults_file_cleanup}"
    end

    private def ignore_tables : Array(String)
      ignore_tables_list
    end

    private def login_flags : String
      String.build do |flags|
        # user/password ride the staged defaults file (see
        # stages_defaults_file?) whenever it's in play - never argv,
        # even when config_file: was given too (the staged file then
        # !include's it instead of it getting its own flag). The single
        # defaults flag is emitted here as the first option
        # (mysqldump/mysql demand a defaults flag come before
        # everything else, see config_file_flag above); when staging is
        # active config_file_flag is empty by construction, so this
        # really is the first option on the tool's argv. The path is
        # the $__krikri_mydefaults shell variable set by
        # defaults_file_prefix in the same /bin/bash -c string.
        if stages_defaults_file?
          # --defaults-file= only when restrict_config_file: pinned a
          # config_file: too - then the staged file must read JUST
          # itself plus its !include, with the implicit option files
          # still excluded (what --defaults-file=config_file would
          # have read). Otherwise keep --defaults-extra-file= so the
          # implicit files stay in play, as they are whenever
          # config_file: is absent.
          restrict = true?(@params["restrict_config_file"]?) && @params["config_file"]? != nil
          flag = restrict ? "--defaults-file=" : "--defaults-extra-file="
          flags << flag << "\"$__krikri_mydefaults\" "
        else
          flags << "--user=" << quote(@params["login_user"]) << " " if @params["login_user"]?
          flags << "--password=" << quote(@params["login_password"]) << " " if @params["login_password"]?
        end
        if socket = @params["login_unix_socket"]?
          flags << "--socket=" << quote(socket) << " "
        else
          flags << "--host=" << quote(@params["login_host"]? || "localhost") << " "
          flags << "--port=" << (@params["login_port"]? || "3306") << " "
        end
      end.strip
    end

    # Shell-quotes a value for interpolation into a remote_exec command
    # (same helper as postgresql_db.cr's) - login values and the db name
    # all flow into a /bin/bash -c command line, so an embedded quote has
    # to be escaped, not just wrapped.
    private def quote(s : String) : String
      "'" + s.gsub("'", "'\\''") + "'"
    end

    # Writes dump content to target, compressing natively (no `gzip`/
    # `bzip2`/`xz` subprocess) when target ends in .gz/.bz2/.xz - same
    # codecs (and the same "native over shelling out" preference)
    # archive.cr already depends on. .zst shells out to the `zstd` CLI
    # binary instead - no Crystal zstd binding is vendored in this
    # codebase, but Ansible's own module does exactly the same
    # thing for `.zst` (`module.get_bin_path('zstd', True)`, piped
    # through a subprocess - verified against its actual source, unlike
    # gzip/bzip2/xz, which Ansible *also* shells out to but this
    # codebase deliberately went native for since bindings already
    # existed), so this is arguably more faithful to Ansible's own
    # implementation than the other three, not less.
    private def write_target(target : String, content : String) : Nil
      return write_zst(target, content) if target.ends_with?(".zst")

      File.open(target, "w") do |file|
        case
        when target.ends_with?(".gz")
          Compress::Gzip::Writer.open(file, &.print(content))
        when target.ends_with?(".bz2")
          Compress::BZ2::Writer.open(file, &.print(content))
        when target.ends_with?(".xz")
          Compress::XZ::Writer.open(file, &.print(content))
        else
          file.print(content)
        end
      end
    end

    private def write_zst(target : String, content : String) : Nil
      status = Process.run("zstd", ["-q", "-f", "-o", target, "-"], input: IO::Memory.new(content))
      raise "zstd compression failed (exit #{status.exit_code}) - is the zstd binary installed?" unless status.success?
    end

    # Returns a path to plain SQL content ready for `mysql ... < path`:
    # target itself when it's already plain, or a decompressed temp copy
    # when target ends in .gz/.bz2/.xz/.zst (native readers for the first
    # three, `zstd -dc` subprocess for the last - see write_target above)
    # - the caller deletes the temp copy afterward.
    private def read_target_as_sql_file(target : String) : String
      return read_zst_as_sql_file(target) if target.ends_with?(".zst")
      return target unless target.ends_with?(".gz") || target.ends_with?(".bz2") || target.ends_with?(".xz")

      tmp_path = "#{target}.#{Process.pid}.sql"
      content = File.open(target) do |file|
        if target.ends_with?(".gz")
          Compress::Gzip::Reader.open(file, &.gets_to_end)
        elsif target.ends_with?(".bz2")
          Compress::BZ2::Reader.open(file, &.gets_to_end)
        else
          Compress::XZ::Reader.open(file, &.gets_to_end)
        end
      end
      File.write(tmp_path, content)
      tmp_path
    end

    private def read_zst_as_sql_file(target : String) : String
      tmp_path = "#{target}.#{Process.pid}.sql"
      status = File.open(tmp_path, "w") do |outfile|
        Process.run("zstd", ["-q", "-d", "-c", target], output: outfile)
      end
      raise "zstd decompression failed (exit #{status.exit_code}) - is the zstd binary installed?" unless status.success?
      tmp_path
    end

    # The two main() checks real runs after the empty-name exit and before the
    # state/target branches - hence before the check-mode branch and the
    # connect, so either failure applies to dump/import and check mode too -
    # in its own order: the login_port range check (mysql_db.py:665-667),
    # then os.chdir(chdir:). The port is still validated when
    # login_unix_socket: is what actually gets used; real's int() has no
    # width, so a value past Int64 is out of range as well (issue #1975;
    # mysql_user has no such check - there PyMySQL's own connect is what
    # fails).
    private def pre_state_failure(db_list : Array(String)) : PluginResult?
      if err = login_port_range_error
        return err
      end
      # mysql_db.py:679-681 walks `ignore_tables` for an exactly-empty
      # element before the chdir and every state branch - a whitespace
      # element passes this check and rides the dump command verbatim.
      if ignore_tables_list.any?(&.empty?)
        return PluginResult.new(changed: false, failed: true,
          msg: "Name of ignored table cannot be empty")
      end
      if err = chdir_failure
        return err
      end
      # mysql_db.py:701's gate sits between the chdir handling and
      # mysql_connect, so it fails before any server is contacted (no
      # connector warning rides it).
      if db_list.size > 1 && (@params["state"]? || "present") == "import"
        return PluginResult.new(changed: false, failed: true,
          msg: "Multiple databases are not supported with state=import")
      end
      # mysql_db.py:708-715: the state/target and `all` gates sit after
      # the chdir and the multiple-import gate, before mysql_connect -
      # a missing target or an `all` outside dump/import fails without
      # ever contacting the server (no connector warning rides either).
      if err = state_target_failure(db_list)
        return err
      end
      nil
    end

    private def state_target_failure(db_list : Array(String)) : PluginResult?
      state = @params["state"]? || "present"
      if state == "dump" || state == "import"
        unless @params["target"]?
          return PluginResult.new(changed: false, failed: true,
            msg: "with state=#{state} target is required")
        end
      elsif db_list == ["all"]
        return PluginResult.new(changed: false, failed: true,
          msg: "name is not allowed to equal 'all' unless state equals import, or dump.")
      end
      nil
    end

    # `ignore_tables:` is type=list, elements=str: a YAML list rides the
    # comma-joined wire (a templated list arrives as its JSON text), and
    # a scalar comma-splits at argspec conversion like `name:`. Members
    # are kept verbatim - real never strips them, and its empty check is
    # the exact `== ""`.
    private def ignore_tables_list : Array(String)
      raw = @params["ignore_tables"]?
      return [] of String unless raw
      if parsed = parse_name_list(raw)
        parsed
      else
        raw.split(',')
      end
    end

    # mysql_db.py:665-667's range check. `login_port:` reaches the module as
    # an int (the argument spec's type conversion is decimal-based, so it
    # reads underscores and integral decimals too), so this only ever sees
    # integer text: a non-integer spelling is rejected by the argument-spec
    # validator before the plugin starts.
    private def login_port_range_error : PluginResult?
      raw = @params["login_port"]? || return nil
      port = PluginHelpers::MysqlConnection.python_int(raw) || return nil
      return nil if port >= 0 && port <= 65535
      PluginResult.new(changed: false, failed: true,
        msg: "login_port must be a valid unix port number (0-65535)")
    end

    # `chdir:` is type='path', so check_type_path stringifies the raw
    # value (chdir: 21 -> "21", chdir: true -> "True") and expands
    # vars/tilde before os.chdir. The falsy test in mysql_db.py runs on
    # that ALREADY-CONVERTED string, so `chdir: 0`/`chdir: false` still
    # chdir (to "0"/"False"); only an empty value (or None) skips it.
    # The failed chdir's fail_json message embeds the OSError text as
    # Python prints it.
    private def chdir_failure : PluginResult?
      raw = if native = non_string_param("chdir")
              Krikri.python_str_scalar(native)
            else
              @params["chdir"]? || ""
            end
      path = expand_tilde(expand_dollar_vars(raw))
      return nil if path.empty?

      begin
        Dir.cd(path)
        nil
      rescue ex : File::Error
        errno = ex.os_error
        detail = errno ? "[Errno #{errno.value}] #{errno.message}: '#{path}'" : ex.message
        PluginResult.new(changed: false, failed: true,
          msg: "Cannot change the current directory to #{path}: #{detail}")
      end
    end

    private def quote_ident(s : String) : String
      PluginHelpers::SqlQuoting.mysql_quote_ident(s)
    end

    private def quote_str(s : String) : String
      PluginHelpers::SqlQuoting.quote_str(s)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::MysqlDbPlugin.new(config)
plugin.run
