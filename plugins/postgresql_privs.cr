#!/usr/bin/env crystal

require "json"
require "pg"
require "../src/krikri/base_plugin"
require "../src/krikri/plugin_helpers/db_errors"
require "../src/krikri/plugin_helpers/postgresql_connection"
require "../src/krikri/plugin_helpers/postgresql_deprecations"
require "../src/krikri/plugin_helpers/postgresql_acl"
require "../src/krikri/plugin_helpers/sql_quoting"

module Krikri
  # PostgreSQL privileges plugin - grants/revokes GRANT/REVOKE-style
  # privileges on database objects. Compatible (for the object types
  # implemented - see below) with Ansible's
  # community.postgresql.postgresql_privs module.
  #
  # See plugins/postgresql_db.cr's module comment for the shared
  # architecture note (talks to the server directly over PostgreSQL's own
  # wire protocol via will/crystal-pg). Ansible splits this from role
  # management (postgresql_user, implemented separately in this codebase)
  # - this plugin follows the same split.
  #
  # Supported parameters:
  # - type: `table` (default) / `sequence` / `schema` / `database` /
  #   `language` / `tablespace` / `type` / `foreign_data_wrapper` /
  #   `foreign_server` / `parameter` (PostgreSQL 15+ only - `pg_parameter_acl`
  #   doesn't exist before that; privs: `SET`/`ALTER_SYSTEM`, the latter
  #   mapped to the real two-word SQL privilege `ALTER SYSTEM` when
  #   building the GRANT/REVOKE statement, matching Ansible's own
  #   privilege-name spelling and its own `'_'` -> `' '` substitution) /
  #   `group` (role membership - `GRANT role TO role`, not an ACL grant
  #   at all, so `privs:` isn't accepted for it at all, matching
  #   Ansible's own validation; idempotency and `grant_option:` here mean
  #   membership presence/`WITH ADMIN OPTION` respectively, checked
  #   directly against `pg_auth_members` rather than any ACL array -
  #   group membership isn't stored as one) / `function` / `procedure`
  #   (privs: `EXECUTE`; PostgreSQL 11+ for procedures, which is when
  #   `pg_proc.prokind` distinguishing them was added - see the `objs:`
  #   notes below for how signatures are written) / `default_privs`
  #   (ALTER DEFAULT PRIVILEGES - the privileges objects will receive
  #   *when created in future*, stored in `pg_default_acl` rather than on
  #   any existing object; see its own notes below).
  # - objs: comma-separated list of object names `type` applies to
  #   (required for `table`/`sequence`/`schema`/`language`/`tablespace`/
  #   `type`; for `database`, defaults to the connected database itself
  #   when omitted, matching Ansible's own behavior - GRANT ON
  #   DATABASE almost always targets "whichever database this connection
  #   is for"). The literal value `ALL_IN_SCHEMA` is supported for
  #   `table`/`sequence`/`function`/`procedure` - expands to every such
  #   object currently in `schema:`, queried fresh each run (verified
  #   against Ansible's own `relkind in ('r', 'v', 'm', 'p', 'f')`
  #   filter for tables, and its own `prokind` filter for routines).
  #
  #   For `function`/`procedure`, each obj must be a *signature*, not a
  #   bare name - `f(int)`, not `f` - because PostgreSQL allows
  #   overloading and a bare name cannot identify one. Anything without
  #   parentheses is rejected with Ansible's own message
  #   ("Illegal function / procedure signature"). Since `objs:` is
  #   itself comma-separated, argument types are separated with **colons**
  #   rather than commas: `objs: "f(int:text)"` means `f(int, text)`.
  #   That is Ansible's own encoding, applied the same way (after
  #   the comma split, not before). Type names are resolved by
  #   PostgreSQL, so aliases work exactly as they do in psql - `int` and
  #   `integer` name the same function.
  #   For `default_privs`, `objs:` means something different again: an
  #   object *class*, not an object name - `TABLES`, `SEQUENCES`,
  #   `FUNCTIONS`, `TYPES` or `SCHEMAS`. `ALL_DEFAULT` expands to the
  #   first four (deliberately not `SCHEMAS`, matching Ansible,
  #   which pops it from that set). `state: absent` revokes across
  #   TABLES/FUNCTIONS/SEQUENCES/TYPES regardless of what `objs:` said,
  #   again matching Ansible's own build_absent, which ignores objs
  #   entirely for this type.
  #
  #   Note `objs: SCHEMAS` cannot be combined with `schema:`: PostgreSQL
  #   rejects "IN SCHEMA ... ON SCHEMAS" outright ("cannot use IN SCHEMA
  #   clause when using GRANT/REVOKE ON SCHEMAS"). Since `schema:`
  #   defaults to "public", SCHEMAS is effectively unusable here -
  #   Ansible has exactly the same limitation and fails with the same
  #   server error, verified side by side.
  # - target_roles: comma-separated roles whose future objects the
  #   default privileges apply to (the `FOR ROLE` clause). Only valid
  #   with `type: default_privs`; for every other type Ansible warns
  #   that it will be ignored and ignores it, which is what this plugin
  #   does too. When omitted, ALTER DEFAULT PRIVILEGES applies to the
  #   role executing it, which is what `pg_default_acl.defaclrole`
  #   records and therefore what idempotency is checked against.
  # - privs: comma-separated list of privilege names, or `ALL`/
  #   `ALL PRIVILEGES` (expands per `type` - see
  #   `PluginHelpers::PostgresqlAcl.all_privs`). For `default_privs` the
  #   list is passed to PostgreSQL verbatim (so `ALL` stays `ALL` in the
  #   emitted SQL, as Ansible does); it is expanded to letters only
  #   for the idempotency check, per object class, since `ALL` means
  #   different privileges for TABLES than for SEQUENCES. The names are
  #   validated against Ansible's own global `VALID_PRIVS` set only
  #   after connecting (real builds its `Connection` first), so a bogus
  #   name on an unreachable server reports the connection failure.
  # - roles: comma-separated list of role names to grant/revoke for, or
  #   `PUBLIC`
  # - state: `present` (default, GRANT) / `absent` (REVOKE)
  # - grant_option: when given, also grants/revokes `WITH GRANT OPTION`
  #   for exactly the privileges in `privs:` (Ansible's own
  #   documented way to revoke just the grant option while keeping the
  #   privilege itself: `state: present` + `grant_option: false`) - when
  #   omitted, grant option is left untouched either way.
  # - schema: schema containing `objs` for `table:`/`sequence:`/`type:`
  #   (default `"public"`, matching Ansible's own default) -
  #   `language:`/`tablespace:` aren't schema-qualified at all in real
  #   PostgreSQL (cluster-wide objects), matching Ansible's own
  #   `obj_ids` construction. Supplying it for any object type that does
  #   not live in a schema is an error, matching Ansible's own
  #   `Argument "schema" is not allowed for type "X".`.
  # - session_role: `SET ROLE "role"` immediately after connecting,
  #   before anything else - the specified role must already be one
  #   `login_user:` is a member of (a plain PostgreSQL server-side error
  #   otherwise, surfaced via this plugin's existing `PQError` rescue,
  #   not a custom message the way Ansible's own
  #   `"Could not switch to role %s"` is - a minor scope cut, not a
  #   behavior difference in what actually happens).
  # - fail_on_role: bool, default `true` - when a role in `roles:`
  #   doesn't exist (checked via `pg_roles`, `PUBLIC` always considered
  #   to exist), `true` fails the whole task immediately (matching
  #   Ansible's own default); `false` skips just that role and continues
  #   with whichever others do exist, same as Ansible's own
  #   `module.warn(...)` + continue behavior. If none of the requested
  #   roles exist, `changed: false` with no error, matching
  #   Ansible's own "nothing to do" exit.
  # - login_host (default "localhost"), login_port (default 5432),
  #   login_user (default "postgres"), login_password,
  #   login_unix_socket, login_db (database to connect to - default
  #   "postgres", and also the target for `type: database` when `objs:`
  #   is omitted, per above)
  # - check_mode
  #
  # Idempotency is computed from the object's own real ACL array
  # (`relacl`/`nspacl`/`datacl`, cast to `::text` and parsed by
  # `PostgresqlAcl` - the same representation `\dp`/`\dn+`/`\l+` render),
  # not from a `has_*_privilege()` check - the latter would also return
  # true for a privilege a role only has *indirectly* (via PUBLIC or
  # group membership), which would wrongly skip a real, missing direct
  # GRANT. A missing/NULL ACL column (no explicit grants recorded on the
  # object yet) parses to "nothing granted", a documented simplification
  # (see `PostgresqlAcl.parse`) matching this codebase's general
  # tolerance for not chasing every inherited-privilege edge case exactly
  # (`postgresql_user.cr` already doesn't compare inherited role
  # membership either).
  #
  # `default_privs` idempotency deliberately differs in *mechanism* from
  # Ansible while matching it in result: Ansible executes its
  # statements unconditionally and reports `changed` by diffing
  # `pg_default_acl` before and after, which cannot support check_mode
  # (it would have to make the change to find out). Here the current
  # `defaclacl` is read and compared against the desired state first, so
  # `--check` works and no statement runs when nothing needs changing.
  # `state: present` remains declarative either way - it emits the same
  # REVOKE ALL + GRANT pair Ansible does, so afterwards the grantee
  # holds exactly `privs:`, not the union with whatever was there before.
  #
  # Not implemented: `trust_input:` (this plugin always
  # quotes identifiers itself instead - and for routines defers to
  # PostgreSQL's own `regprocedure` parsing, see #resolve_routine), the
  # granular `ssl_*` params (not supported by any plugin in this
  # codebase - `login_*` only).
  #
  # One deliberate difference from Ansible: `login_db:` is optional
  # here (defaults to "postgres"), where Ansible's module lists it
  # as required and fails with "missing required arguments: login_db".
  # Longstanding behavior of this plugin, not introduced with routines.
  class PostgresqlPrivsPlugin < BasePlugin
    TYPES_WITH_SCHEMA   = {"table", "sequence", "type"}
    PROKINDS            = {"function" => 'f', "procedure" => 'p'}
    ALL_IN_SCHEMA_TYPES = {"table", "sequence", "function", "procedure"}
    # Routines live in pg_proc and are identified by *signature*, not by
    # a bare name - see #resolve_routine.
    ROUTINE_TYPES = {"function", "procedure"}

    # type: default_privs - the object *classes* ALTER DEFAULT PRIVILEGES
    # accepts, mapped to {pg_default_acl.defaclobjtype, the object type
    # whose privilege letters they share}. Reusing the existing letter
    # tables is exact, not an approximation: a default privilege for
    # TABLES is recorded with the same letters an actual table ACL uses.
    DEFAULT_OBJ_CLASSES = {
      "TABLES"    => {'r', "table"},
      "SEQUENCES" => {'S', "sequence"},
      "FUNCTIONS" => {'f', "function"},
      "TYPES"     => {'T', "type"},
      "SCHEMAS"   => {'n', "schema"},
    }

    # objs: ALL_DEFAULT expands to these four - deliberately *not*
    # SCHEMAS, matching Ansible, which pops it from the set.
    ALL_DEFAULT_CLASSES = ["TABLES", "SEQUENCES", "FUNCTIONS", "TYPES"]

    # state: absent for default_privs revokes on this fixed list
    # regardless of what objs: said - Ansible's own build_absent
    # ignores objs entirely for this type. SCHEMAS is absent here too.
    ABSENT_DEFAULT_CLASSES = ["TABLES", "FUNCTIONS", "SEQUENCES", "TYPES"]

    # Every parameter #execute needs, once parsed and validated -
    # bundling them lets #resolve_params! raise on the first problem it
    # finds and #execute stay a single begin/rescue instead of a chain of
    # `if error ... return` guards (ameba's cyclomatic-complexity budget).
    # objs/roles_raw are only partly resolved here: `all_in_schema:`
    # objs (queried live) and role existence (checked against
    # `pg_roles`) both need an open DB connection, so that final
    # resolution happens in #execute after connecting, not here.
    record ResolvedParams,
      type : String, state : String, privs : Array(String), privs_raw : Array(String),
      roles_raw : Array(String),
      objs : Array(String), all_in_schema : Bool, schema : String?, login_db : String,
      check_mode : Bool, grant_option : Bool?, session_role : String?, fail_on_role : Bool,
      target_roles : Array(String), warnings : Array(String)

    # Ansible's exit_json(changed=..., queries=executed_queries):
    # `failed: false` is backfilled by the controller after the module's
    # own kwargs, and there is no msg. The `warnings` module.warn()
    # collected ride between queries and failed whenever any fired.
    # Live-verified against ansible-core 2.21.6 + community.postgresql 4.2.0.
    SUCCESS_KEY_ORDER          = %w[changed queries failed]
    SUCCESS_WARNINGS_KEY_ORDER = %w[changed queries warnings failed]

    private def privs_result(changed : Bool, queries : Array(String), warnings : Array(String) = [] of String) : PluginResult
      result = PluginResult.new(changed: changed, failed: false, failed_flag: true,
        queries: queries.map { |query| JSON::Any.new(query) },
        key_order: warnings.empty? ? SUCCESS_KEY_ORDER : SUCCESS_WARNINGS_KEY_ORDER)
      unless warnings.empty?
        result.extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) })
      end
      result
    end

    # community.postgresql's shared connection spec still ACCEPTS its
    # deprecated aliases, and Ansible warns about each one the task uses
    # (both on stderr and in the registered result's trailing
    # `deprecations` list) - see PluginHelpers::PostgresqlDeprecations.
    def finalize_result(result : PluginResult) : PluginResult
      result = attach_alias_warnings(result)
      PluginHelpers::PostgresqlDeprecations.finalize(result, @params, db_alias: true)
    end

    # Ansible's AnsibleModule warns once per (option, alias) pair a task
    # sets together, before the module body runs, so the warning rides
    # every exit including argument failures. Only the aliases this
    # module's own spec declares are reproduced; the shared connection
    # aliases (login/host/port/unix_socket/db) warn through
    # PostgresqlDeprecations instead. Live-verified against
    # ansible-core 2.21.6 + community.postgresql 4.2.0.
    ALIAS_PAIRS = [
      {"login_db", "db"}, {"login_db", "database"},
      {"privs", "priv"}, {"objs", "obj"}, {"roles", "role"},
      {"grant_option", "admin_option"},
    ]

    private def attach_alias_warnings(result : PluginResult) : PluginResult
      texts = ALIAS_PAIRS.select { |option, alias_name| @params.has_key?(option) && @params.has_key?(alias_name) }
        .map { |option, alias_name| "Both option #{option} and its alias #{alias_name} are set." }
      return result if texts.empty?

      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      present = existing.map { |entry| entry.as_s? }
      fresh = texts.reject { |text| present.includes?(text) }
      return result if fresh.empty?
      merged = fresh.map { |text| JSON::Any.new(text) } + existing.to_a
      result.extra["warnings"] = JSON::Any.new(merged)
      result
    end

    def execute : PluginResult
      begin
        p = resolve_params!
      rescue ex
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "invalid parameters")
      end

      # Real's main() runs ensure_required_libs() before connecting, so a
      # target without psycopg2 fails the task with Ansible's
      # missing_required_lib wording instead of krikri's own connect error
      # (crystal-pg needs no psycopg2, issue #467).
      if gate = PluginHelpers::PostgresqlConnection.psycopg2_gate
        return gate
      end

      login = PluginHelpers::PostgresqlConnection.resolve_login_params(@params)
      uri = PluginHelpers::PostgresqlConnection.build_uri(
        host: login[:host],
        port: login[:port],
        user: login[:user] || "postgres",
        password: login[:password],
        unix_socket: login[:unix_socket],
        dbname: p.login_db,
        sslmode: login[:ssl_mode],
        ca_cert: login[:ca_cert],
        ssl_cert: login[:ssl_cert],
        ssl_key: login[:ssl_key],
      )

      PluginHelpers::PostgresqlConnection.open(uri, @params) do |database|
        if failure = pre_grant_failure(database, p)
          next PluginResult.new(changed: false, failed: true, msg: failure)
        end
        run_grants(database, p)
      end
    rescue ex : CannotExecuteSql
      PluginResult.new(changed: false, failed: true, msg: ex.message || "cannot execute SQL")
    rescue ex : DB::ConnectionRefused
      PluginHelpers::DbErrors.pg_connection_failed(ex, @params)
    rescue ex : PQ::PQError
      PluginHelpers::DbErrors.query_failed(ex, "PostgreSQL")
    end

    # session_role switching and the post-connection privilege check,
    # in real's order: SET ROLE failures carry its "Could not switch
    # role" wording, and privs are only looked at once connected.
    private def pre_grant_failure(database : DB::Database, p : ResolvedParams) : String?
      if session_role = p.session_role
        begin
          database.exec %(SET ROLE "#{session_role.gsub('"', "\"\"")}")
        rescue error : PQ::PQError
          return "Could not switch role: #{error.message}"
        end
      end
      invalid_privs_msg(p, database)
    end

    # Resolves objs/roles against the live DB (needed for
    # all_in_schema:/role-existence, see ResolvedParams' own doc comment)
    # and applies the grants - split out of #execute to keep its own
    # branch count down (ameba's cyclomatic-complexity budget).
    private def run_grants(database : DB::Database, p : ResolvedParams) : PluginResult
      # Real's single connection runs the whole task in one
      # transaction: check_mode (and no-change runs) roll back,
      # a real change commits. A pooled crystal-pg connection is
      # handed out per statement, so pin one for the duration.
      outcome = privs_result(false, [] of String)
      database.transaction do |tx|
        conn = tx.connection
        result_inner = run_grants_inner(conn, p)
        outcome = result_inner
        if p.check_mode || !result_inner.changed?
          tx.rollback
        else
          tx.commit
        end
      end
      outcome
    end

    private def run_grants_inner(database : DB::Connection, p : ResolvedParams) : PluginResult
      warnings = p.warnings.dup

      # Real resolves ALL_IN_SCHEMA membership before it checks any
      # role, and an Error raised there (e.g. a nonexistent schema)
      # fails the task before the role check ever runs.
      raw_objs = begin
        p.all_in_schema ? all_objs_in_schema(database, p.type, p.schema) : p.objs
      rescue ex
        return failed_result(ex.message || "could not resolve objects", p, warnings)
      end

      roles = begin
        resolve_roles!(database, p.roles_raw, p.fail_on_role, warnings)
      rescue ex
        return failed_result(ex.message || "invalid role", p, warnings)
      end
      if roles.empty?
        warnings << "No valid roles provided, nothing to do"
        return privs_result(false, [] of String, warnings)
      end
      return privs_result(false, [] of String, warnings) if raw_objs.empty?

      if target_roles_misused?(p)
        warnings << TARGET_ROLES_WARNING
      end

      queries = built_queries(p, raw_objs, roles)
      changed = apply_built_queries(database, p, raw_objs, roles, queries)
      privs_result(changed, queries, warnings)
    end

    private def failed_result(msg : String, p : ResolvedParams, warnings : Array(String)) : PluginResult
      _ = p
      result = PluginResult.new(changed: false, failed: true, msg: msg)
      result.msg = msg
      unless warnings.empty?
        result.extra["warnings"] = JSON::Any.new(warnings.map { |text| JSON::Any.new(text) })
      end
      result
    end

    private def target_roles_misused?(p : ResolvedParams) : Bool
      !p.target_roles.empty? && p.type != "default_privs"
    end

    # Executes the very statements #built_queries reports, comparing
    # the ACL status before and after - exactly how real decides
    # `changed` (it never parses the ACLs). A statement the server
    # rejects fails with real's own "Cannot execute SQL '<query>':
    # <server error>" wording, the built query named verbatim.
    private def apply_built_queries(
      database : DB::Connection, p : ResolvedParams,
      raw_objs : Array(String), roles : Array(String), queries : Array(String),
    ) : Bool
      built = queries.first
      before = status_snapshot(database, p, raw_objs)
      begin
        built.split("\n").each { |statement| database.exec(statement) }
      rescue ex : PQ::PQError
        raise CannotExecuteSql.new(built, ex.message || "")
      end
      after = status_snapshot(database, p, raw_objs)
      before.map { |v| v || "" }.sort! != after.map { |v| v || "" }.sort!
    end

    # Carries the server's rejection of a built GRANT/REVOKE up to
    # #execute's PQError rescue in real's own wording.
    private class CannotExecuteSql < Exception
      def initialize(@built : String, @server_msg : String)
        super("Cannot execute SQL '#{@built}': #{@server_msg}")
      end
    end

    # The ACL texts real diffs to decide `changed`, read through the
    # same catalog queries its get_*_acls methods run - one text per
    # matching object, NULL where the object carries no explicit ACL.
    private def status_snapshot(
      database : DB::Connection, p : ResolvedParams, raw_objs : Array(String),
    ) : Array(String?)
      return default_privs_snapshot(database, p) if p.type == "default_privs"
      if p.type == "group"
        return group_snapshot(database, raw_objs).map { |row| row.as(String?) }
      end

      raw_objs.map { |obj| fetch_acl(database, p.type, obj, p.schema) }
    end

    private def group_snapshot(database : DB::Connection, groups : Array(String)) : Array(String)
      groups.flat_map do |group|
        database.query_all <<-SQL, group, as: String
          SELECT am.roleid::text || ',' || am.grantor::text || ',' || am.member::text || ',' || am.admin_option::text
          FROM pg_catalog.pg_auth_members am
          JOIN pg_catalog.pg_roles r ON r.oid = am.roleid
          WHERE r.rolname = $1
        SQL
      end
    end

    # Real's get_default_privs is schema-only (it ignores object class
    # and owner), so the snapshot is every defaclacl text in the
    # schema - or in none, when schema is nil.
    private def default_privs_snapshot(database : DB::Connection, p : ResolvedParams) : Array(String?)
      if schema = p.schema
        database.query_all <<-SQL, schema, as: String?
          SELECT a.defaclacl::text
          FROM pg_default_acl a
          JOIN pg_namespace b ON a.defaclnamespace = b.oid
          WHERE b.nspname = $1
        SQL
      else
        database.query_all "SELECT defaclacl::text FROM pg_default_acl", as: String?
      end
    end

    # Ansible's own QueryBuilder, reproduced verbatim: the single
    # GRANT/REVOKE statement (or ALTER DEFAULT PRIVILEGES pair) it builds
    # from the module params and appends to executed_queries, joined by
    # newlines into ONE list entry. Live-verified against
    # ansible-core 2.19.11 + community.postgresql 4.2.0 for table,
    # sequence, schema, database, type, function, group, default_privs
    # and ALL_IN_SCHEMA, grant/revoke, with and without objs.
    #
    # Note it reports the statement it BUILDS, not the statement it ends
    # up needing: Ansible always issues the full requested GRANT (its
    # `changed` comes from diffing the ACL before/after), so `queries` is
    # non-empty even when nothing changed - and #apply_built_queries
    # executes exactly this statement, so the reported and the executed
    # SQL can never drift apart.
    #
    # privs order: real builds a Python frozenset, so its own privilege
    # order is arbitrary (it differs between two runs of the same task);
    # the user's declared order is used here instead, which is identical
    # for every single-privilege request and otherwise as valid SQL.
    private def built_queries(p : ResolvedParams, objs : Array(String), roles : Array(String)) : Array(String)
      for_whom = roles.map { |role| query_grantee(role) }.join(",")
      lines = if p.type == "default_privs"
                default_priv_lines(p, for_whom)
              elsif p.state == "absent"
                ["REVOKE #{set_what(p, objs)} FROM #{for_whom};"]
              else
                present_lines(p, objs, for_whom)
              end
      [lines.join("\n")]
    end

    # Ansible quotes implicit roles (PUBLIC, CURRENT_USER,
    # SESSION_USER, CURRENT_ROLE) as bare uppercase keywords - lowercase
    # quoted forms resolve to the same role but are not what Ansible emits.
    private def query_grantee(role : String) : String
      IMPLICIT_ROLES.includes?(role.upcase) ? role.upcase : quote_ident(role)
    end

    # The `<privs> ON <objtype> <objs>` fragment - Ansible's own wording,
    # including its `privs: ALL` pass-through (ALL stays ALL rather than
    # being expanded to the individual privilege letters).
    private def set_what(p : ResolvedParams, objs : Array(String)) : String
      return p.privs_raw.join(",") if p.type == "default_privs"
      return objs.map { |obj| quote_ident(obj) }.join(",") if p.type == "group"

      obj_clause = if p.all_in_schema
                     "#{ALL_IN_SCHEMA_CLAUSES[p.type]} #{quote_ident(p.schema || "")}"
                   else
                     "#{p.type.gsub('_', ' ')} #{obj_ids(p, objs).join(",")}"
                   end
      "#{p.privs_raw.join(",").gsub('_', ' ')} ON #{obj_clause}"
    end

    ALL_IN_SCHEMA_CLAUSES = {
      "table" => "ALL TABLES IN SCHEMA", "sequence" => "ALL SEQUENCES IN SCHEMA",
      "function" => "ALL FUNCTIONS IN SCHEMA", "procedure" => "ALL PROCEDURES IN SCHEMA",
    }

    IMPLICIT_ROLES = {"PUBLIC", "CURRENT_USER", "SESSION_USER", "CURRENT_ROLE"}

    # obj_ids: real quotes each object itself and then prefixes the
    # schema qualifier where the object type lives in one - applied to
    # raw user input exactly as Ansible does, since Ansible never
    # canonicalizes either. With no schema (schema: not-specified, or
    # objs: schemas for default_privs) the qualifier is absent and the
    # object stands alone.
    private def obj_ids(p : ResolvedParams, objs : Array(String)) : Array(String)
      schema_name = p.schema
      prefix = schema_name ? "#{quote_ident(schema_name)}." : ""
      if ROUTINE_TYPES.includes?(p.type)
        objs.map do |obj|
          name, args = obj.split('(', 2)
          name = name || raise "Illegal function / procedure signature: \"#{obj}\"."
          args = args || raise "Illegal function / procedure signature: \"#{obj}\"."
          "#{prefix}#{quote_ident(name)}(#{args}"
        end
      elsif TYPES_WITH_SCHEMA.includes?(p.type)
        objs.map do |obj|
          next "#{prefix}\"\"" if obj.empty?
          quoted = schema_name ? "\"#{schema_name.gsub(34.chr, "\"\"")}\".\"#{obj.gsub(34.chr, "\"\"")}\"" : "\"#{obj.gsub(34.chr, "\"\"")}\""
          quote_identifier(quoted, "table")
        end
      else
        objs.map { |obj| quote_ident(obj) }
      end
    end

    # state: present, non-default_privs - Ansible's GRANT, followed by the
    # grant/admin option handling: grant_option true appends WITH GRANT
    # OPTION (WITH ADMIN OPTION for group), false appends a plain ';' plus
    # a REVOKE ... OPTION FOR line, and an unset option just ';'.
    private def present_lines(p : ResolvedParams, objs : Array(String), for_whom : String) : Array(String)
      what = set_what(p, objs)
      lines = [] of String

      case p.grant_option
      when true
        option = p.type == "group" ? " WITH ADMIN OPTION;" : " WITH GRANT OPTION;"
        lines << "GRANT #{what} TO #{for_whom}#{option}"
      when false
        lines << "GRANT #{what} TO #{for_whom};"
        option_for = p.type == "group" ? "ADMIN" : "GRANT"
        lines << "REVOKE #{option_for} OPTION FOR #{what} FROM #{for_whom};"
      else
        lines << "GRANT #{what} TO #{for_whom};"
      end

      lines
    end

    # type: default_privs - REVOKE ALL on every class followed by GRANT,
    # joined by newlines into the single queries entry.
    private def default_priv_lines(p : ResolvedParams, for_whom : String) : Array(String)
      classes = p.state == "absent" ? ABSENT_DEFAULT_CLASSES : p.objs
      for_role = p.target_roles.empty? ? "" : " FOR ROLE #{p.target_roles.map { |role| quote_ident(role) }.join(",")}"
      schema_name = p.schema
      in_schema = schema_name ? " IN SCHEMA #{quote_ident(schema_name)}" : ""
      prefix = "ALTER DEFAULT PRIVILEGES#{for_role}#{in_schema}"

      if p.state == "absent"
        return classes.map { |cls| "#{prefix} REVOKE ALL ON #{cls} FROM #{for_whom};" }
      end

      what = p.privs_raw.join(",")
      lines = classes.map { |cls| "#{prefix} REVOKE ALL ON #{cls} FROM #{for_whom};" }
      classes.each do |cls|
        granted = "#{prefix} GRANT #{what} ON #{cls} TO #{for_whom}"
        granted += p.grant_option ? " WITH GRANT OPTION;" : ";"
        lines << granted
      end
      lines
    end

    # Parses and validates every parameter, raising with a clear message
    # on the first problem found (caught by #execute).
    # privs: for default_privs is deliberately NOT expanded the way every
    # other type's is: ALTER DEFAULT PRIVILEGES takes the privilege list
    # verbatim, so `ALL` stays `ALL` in the emitted SQL (Ansible
    # does the same - "we don't want privs to be quoted here").
    # Expansion to letters happens per object class at apply time, since
    # ALL means different privileges for TABLES than for SEQUENCES.
    # Ansible's own privs set is `{pr.upper() for pr in privs.split(',')}`
    # verbatim - spaces and empty elements included - since both land
    # in its invalid-privileges message. Only group treats privs as
    # forbidden; every other type (default_privs included) passes the
    # list through verbatim, which is also what the built ALTER
    # DEFAULT PRIVILEGES statements carry.
    private def default_privs_list(privs_param : String?) : Array(String)
      raise %(Argument "privs" is required for type "default_privs".) unless privs_param
      privs_param.split(',').map(&.upcase)
    end

    # objs: for default_privs are object *classes*, not object names.
    # The class check itself runs post-connection in real (after the
    # global privilege check), so this only shapes the list here;
    # #invalid_privs_msg raises its exact wording.
    private def default_privs_classes(objs_param : String?) : Array(String)
      raise %(Argument "objs" is required for type "default_privs".) unless objs_param

      return ALL_DEFAULT_CLASSES.dup if objs_param == "ALL_DEFAULT"

      objs_param.split(',').map(&.upcase)
    end

    # Each type spells "which privileges" differently: group takes none
    # at all, default_privs passes them through verbatim, everything else
    # expands ALL against that type's own privilege set. The individual
    # names are NOT validated here - real's main() opens the connection
    # before it checks them, so #invalid_privs_msg runs after connecting.
    private def resolve_privs_for(type : String, privs_param : String?) : Array(String)
      case type
      when "group"
        raise %(Argument "privs" is not allowed for type "group".) if privs_param
        [] of String
      when "default_privs"
        default_privs_list(privs_param)
      else
        raise %(Argument "privs" is required for type "#{type}".) unless privs_param
        PluginHelpers::PostgresqlAcl.expand_privs(type, privs_param)
      end
    end

    # community.postgresql's own VALID_PRIVS - ONE global set, not a
    # per-type one: `privs: SELECT` with `type: database` passes this
    # check and is only refused later, by the server itself. Order and
    # membership are the collection's 4.2.0 module source (the version
    # the corpus pins), live-verified against ansible-core 2.21.6.
    VALID_PRIVS = %w[SELECT INSERT UPDATE DELETE TRUNCATE REFERENCES TRIGGER CREATE CONNECT TEMPORARY TEMP EXECUTE USAGE ALL SET ALTER_SYSTEM MAINTAIN]

    # Ansible's own wording over `privs.difference(VALID_PRIVS)`
    # (post-connection, before roles/default_privs classes are looked
    # at), including the Python frozenset repr; real's element order
    # is CPython's hash order, so the task's own order is used.
    # default_privs then checks its object classes and their
    # privilege compatibility with its own two messages. A name valid
    # globally but not for this type passes here and is refused by
    # the server when the built GRANT executes.
    private def invalid_privs_msg(p : ResolvedParams, database : DB::Database) : String?
      _ = database
      invalid = p.privs_raw.reject { |priv| VALID_PRIVS.includes?(priv) }
      unless invalid.empty?
        return "Invalid privileges specified: frozenset({#{invalid.map { |priv| "'#{priv}'" }.join(", ")}})"
      end
      return nil unless p.type == "default_privs"

      invalid_classes = p.objs.reject { |cls| DEFAULT_OBJ_CLASSES.has_key?(cls) }
      unless invalid_classes.empty?
        return "Invalid Object set specified: frozenset({#{invalid_classes.map { |cls| "'#{cls}'" }.join(", ")}})"
      end
      valid_for = PluginHelpers::PostgresqlAcl.default_privs_valid_for(p.privs_raw.uniq, p.objs.uniq)
      if valid_for.size != p.objs.uniq.size
        return "Invalid priv specified. Valid object for priv: #{frozenset_repr(valid_for)}. Objects: #{frozenset_repr(p.objs.uniq)}"
      end
      nil
    end

    private def frozenset_repr(values : Array(String)) : String
      return "frozenset()" if values.empty?

      "frozenset({#{values.map { |value| "'#{value}'" }.join(", ")}})"
    end

    # Ansible warns about (and then ignores) target_roles: for every
    # type but default_privs; see #run_grants.
    TARGET_ROLES_WARNING = %("target_roles" will be ignored Argument "type: default_privs" is required for usage of "target_roles".)

    private def parse_target_roles : Array(String)
      (@params["target_roles"]? || "").split(',').map(&.strip).reject(&.empty?)
    end

    # Ansible's module-level required check (login_db and roles) runs
    # before type/state choice validation, so a missing required
    # argument wins over a bogus type - and an alias counts as its
    # option being set, with the alias itself winning the value.
    private def resolve_params! : ResolvedParams
      check_required_args!

      type = @params["type"]? || "table"
      state = @params["state"]? || "present"
      validate_type_and_state!(type, state)

      privs_param = unset_if_empty(@params["priv"]? || @params["privs"]?)
      roles_param = @params["role"]? || @params["roles"]?

      login_db = @params["database"]? || @params["db"]? || @params["login_db"]?
      raise "missing required arguments: login_db" unless login_db

      # Ansible checks roles/target_roles/session_role/schema for
      # dangerous text before connecting when trust_input is false.
      validate_trust_input!(type)

      schema_param = unset_if_empty(@params["schema"]?)

      # Ansible's own pre-connection validation order is schema, then objs,
      # then privs, and the first problem found is the one it reports - a
      # schema/type mismatch therefore wins over a missing privs.
      validate_schema!(type, schema_param)
      objs, all_in_schema = resolve_objs!(type, login_db)

      privs = resolve_privs_for(type, privs_param)
      privs_raw = privs_param ? privs_param.split(',').map(&.upcase) : [] of String

      schema = resolve_schema(type, schema_param, objs)
      roles_raw = roles_param.to_s.split(',')
      target_roles = parse_target_roles

      build_resolved_params(type, state, privs, privs_raw, roles_raw, objs, all_in_schema,
        target_roles, schema, login_db)
    end

    private def check_required_args! : Nil
      missing = [] of String
      missing << "login_db" unless @params.has_key?("login_db") || @params.has_key?("db") || @params.has_key?("database")
      missing << "roles" unless @params.has_key?("roles") || @params.has_key?("role")
      unless missing.empty?
        raise "missing required arguments: #{missing.sort.join(", ")}"
      end
    end

    # community.postgresql's check_input patterns, applied to the raw
    # roles/target_roles/session_role/schema strings before connect.
    private def validate_trust_input!(type : String) : Nil
      _ = type
      return unless @params.has_key?("trust_input") && !true?(@params["trust_input"])

      dangerous = ["roles", "role", "target_roles", "session_role", "schema"].flat_map do |name|
        value = @params[name]?
        value && dangerous_input?(value) ? [value] : [] of String
      end
      unless dangerous.empty?
        raise "Passed input '#{dangerous.join(", ")}' is potentially dangerous"
      end
    end

    private def dangerous_input?(value : String) : Bool
      return false if value.empty?

      value =~ /(\'|").*--/m || value =~ /(UNION|INTERSECT|EXCEPT).*SELECT/im ||
        value =~ /;.*(SELECT|UPDATE|INSERT|DELETE|DROP|TRUNCATE|ALTER)/im ? true : false
    end

    # For schema-bearing types the schema defaults to public, except
    # that objs: schemas (default_privs) and schema: not-specified
    # both clear it - ALTER DEFAULT PRIVILEGES then carries no
    # IN SCHEMA clause. Every other type has no schema at all.
    private def resolve_schema(type : String, schema_param : String?, objs : Array(String)) : String?
      return nil unless SCHEMA_TYPES.includes?(type)
      return nil if schema_param == "not-specified"
      return nil if type == "default_privs" && @params["objs"]? == "schemas"
      return nil if type == "default_privs" && objs == ["SCHEMAS"] && (@params["objs"]? || "").upcase == "SCHEMAS"

      schema_param || "public"
    end

    # Ansible's argument_spec wording and choices order (live-verified against
    # 2.19.11: "value of type must be one of: table, sequence, function,
    # procedure, database, schema, language, tablespace, group,
    # default_privs, foreign_data_wrapper, foreign_server, type,
    # parameter, got: X"; state's choices are ["present", "absent"]).
    # Raised messages surface verbatim as the result's bare msg through
    # execute's rescue, which the [ERROR] block wraps with Ansible's
    # "Task failed: Module failed:" chain like every argspec failure.
    private VALID_TYPES = %w[table sequence function procedure database schema language tablespace group default_privs foreign_data_wrapper foreign_server type parameter]

    private def validate_type_and_state!(type : String, state : String) : Nil
      raise "value of type must be one of: #{VALID_TYPES.join(", ")}, got: #{type}" unless VALID_TYPES.includes?(type)
      raise "value of state must be one of: present, absent, got: #{state}" unless state == "present" || state == "absent"
    end

    # The object types schema: applies to; Ansible rejects schema: outright
    # for every other type (database, schema, language, tablespace, group,
    # foreign_*, parameter) instead of ignoring it.
    SCHEMA_TYPES = {"table", "sequence", "function", "procedure", "type", "default_privs"}

    private def validate_schema!(type : String, schema : String?) : Nil
      return if schema.nil? || SCHEMA_TYPES.includes?(type)

      raise %(Argument "schema" is not allowed for type "#{type}".)
    end

    # Ansible's argument checks are Python truthiness tests, so an empty
    # string counts as "not provided" (Crystal's "" is truthy).
    private def unset_if_empty(value : String?) : String?
      value.try(&.empty?) ? nil : value
    end

    private def build_resolved_params(
      type : String, state : String, privs : Array(String), privs_raw : Array(String),
      roles_raw : Array(String),
      objs : Array(String), all_in_schema : Bool, target_roles : Array(String),
      schema : String?, login_db : String,
    ) : ResolvedParams
      ResolvedParams.new(
        type: type, state: state, privs: privs, privs_raw: privs_raw,
        roles_raw: roles_raw, objs: objs, all_in_schema: all_in_schema,
        target_roles: target_roles,
        schema: schema, login_db: login_db, check_mode: true?(@params["_ansible_check_mode"]?),
        grant_option: grant_option_param,
        session_role: @params["session_role"]?, fail_on_role: true?(@params["fail_on_role"]?, default: true),
        warnings: alias_warnings,
      )
    end

    # The alias wins when both spellings are set, matching Ansible's
    # parameter merge for this option (verified against real:
    # grant_option true + admin_option false revokes the option).
    private def grant_option_param : Bool?
      raw = @params["admin_option"]? || @params["grant_option"]?
      raw ? true?(raw) : nil
    end

    private def alias_warnings : Array(String)
      pairs = [
        {"login_db", "db"}, {"login_db", "database"},
        {"privs", "priv"}, {"objs", "obj"}, {"roles", "role"},
        {"grant_option", "admin_option"},
      ]
      pairs.select { |option, alias_name| @params.has_key?(option) && @params.has_key?(alias_name) }
        .map { |option, alias_name| "Both option #{option} and its alias #{alias_name} are set." }
    end

    # objs: is required for table/sequence/schema/language/tablespace/
    # type; for database, it defaults to the connected database itself
    # when omitted (see the class doc above for why). `ALL_IN_SCHEMA`
    # (table/sequence only) is returned as `all_in_schema: true` with an
    # empty objs list - resolved live against the DB in #execute, not
    # here. Raises (caught by #execute's own rescue) rather than
    # returning nil, so the caller doesn't need an extra nil-check branch
    # just to get Array(String) instead of Array(String)?.
    private def resolve_objs!(type : String, login_db : String) : {Array(String), Bool}
      objs_param = unset_if_empty(@params["obj"]? || @params["objs"]?)

      return {default_privs_classes(objs_param), false} if type == "default_privs"
      return {[] of String, true} if all_in_schema!(type, objs_param)

      objs = parse_objs(type, login_db, objs_param)
      raise %(Argument "objs" is required for type "#{type}".) if objs.nil? || objs.empty?

      validate_routine_signatures!(type, objs)
      {objs, false}
    end

    # `objs: ALL_IN_SCHEMA` is a sentinel (table/sequence/function/
    # procedure only), not an object name: #execute resolves it live
    # against the schema. Ansible's own spelling of the rejection is
    # reproduced for every other type.
    private def all_in_schema!(type : String, objs_param : String?) : Bool
      return false unless objs_param == "ALL_IN_SCHEMA"
      unless ALL_IN_SCHEMA_TYPES.includes?(type)
        raise %(Argument "objs": ALL_IN_SCHEMA can be used only for type: table, sequence, function or procedure, #{type} was passed.)
      end

      true
    end

    # Routine signatures are encoded with ':' between argument types,
    # because objs: itself is comma-separated - without this convention
    # `f(int, text)` would split into the two nonsense objects `f(int`
    # and `text)`. Ansible uses exactly the same encoding, and applies it
    # after the comma split, not before: `obj.replace(':', ',')`.
    private def parse_objs(type : String, login_db : String, objs_param : String?) : Array(String)?
      if objs_param
        parsed = objs_param.split(',')
        return ROUTINE_TYPES.includes?(type) ? parsed.map(&.gsub(':', ',')) : parsed
      end

      type == "database" ? [login_db] : nil
    end

    # Ansible requires the `name(args)` form for routines and raises on
    # anything else, rather than trying to resolve a bare name -
    # PostgreSQL's own regprocedure input requires the argument list too
    # ("expected a left parenthesis"), so a bare name could only ever
    # work by guessing at overloads. Same message it uses.
    private def validate_routine_signatures!(type : String, objs : Array(String)) : Nil
      return unless ROUTINE_TYPES.includes?(type)

      objs.each do |obj|
        raise "Illegal function / procedure signature: \"#{obj}\"." unless obj.includes?('(')
      end
    end

    # (No identifier allow-list: every identifier reaches SQL only through
    # #qualified_object/#quote_ident, which quote it injection-safely -
    # see those two methods.)
    # Queries every table/sequence currently in schema, fresh each run -
    # Ansible's own ALL_IN_SCHEMA behavior (dynamic membership, not
    # a fixed list captured once). relkind filter for tables matches
    # Ansible's own query exactly (r/v/m/p/f - ordinary/view/merialized
    # view/partitioned/foreign tables), not just 'r'.
    private def all_objs_in_schema(db : DB::Connection, type : String, schema : String?) : Array(String)
      if ROUTINE_TYPES.includes?(type)
        return all_routines_in_schema(db, type, schema)
      end

      relkinds = type == "table" ? "'r', 'v', 'm', 'p', 'f'" : "'S'"
      query = schema ? "SELECT c.relname FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = $1 AND c.relkind IN (#{relkinds}) ORDER BY c.relname" : "SELECT c.relname FROM pg_catalog.pg_class c WHERE c.relkind IN (#{relkinds}) ORDER BY c.relname"
      if schema
        raise %(Schema "#{schema}" does not exist.) unless schema_exists?(db, schema)
        return db.query_all(query, schema, as: String)
      end
      db.query_all(query, as: String)
    end

    private def all_routines_in_schema(db : DB::Connection, type : String, schema : String?) : Array(String)
      if type == "procedure" && !pg_version_at_least?(db, 11)
        raise "PostgreSQL version must be >= 11 for type=procedure. Exit"
      end
      query = "SELECT p.proname, oidvectortypes(p.proargtypes) FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = $1"
      query += " AND p.prokind = $2" if type == "procedure"
      if schema
        raise %(Schema "#{schema}" does not exist.) unless schema_exists?(db, schema)
        rows = type == "procedure" ? db.query_all(query, schema, PROKINDS[type].to_s, as: {String, String}) : db.query_all(query, schema, as: {String, String})
      else
        rows = db.query_all("SELECT p.proname, oidvectortypes(p.proargtypes) FROM pg_catalog.pg_proc p", as: {String, String})
      end
      rows.map { |name, args| "#{name}(#{args})" }
    end

    private def schema_exists?(db : DB::Connection, schema : String) : Bool
      count = db.query_one("SELECT count(*) FROM pg_catalog.pg_namespace WHERE nspname = $1", schema, as: Int64)
      count > 0
    end

    private def pg_version_at_least?(db : DB::Connection, major : Int32) : Bool
      version = db.query_one("SHOW server_version_num", as: String).to_i
      version >= major * 10000
    end

    # community.postgresql routes each role through one rule: an
    # implicit role (gated on the server version) is emitted bare
    # and uppercased, an existing pg_roles entry is quoted, anything
    # else fails or warns-and-skips. Role existence is checked in
    # list order, so the first missing role is the one reported.
    private def resolve_roles!(
      db : DB::Connection, roles_raw : Array(String), fail_on_role : Bool, warnings : Array(String),
    ) : Array(String)
      implicit = implicit_roles(db)
      roles = [] of String
      roles_raw.each do |role|
        if implicit.includes?(role.upcase)
          roles << role.upcase
        elsif db.query_one?("SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = $1", role, as: Int32?)
          roles << role
        elsif fail_on_role
          raise "Role '#{role}' does not exist"
        else
          warnings << "Role '#{role}' does not exist, pass it"
        end
      end
      roles
    end

    private def implicit_roles(db : DB::Connection) : Array(String)
      version = db.query_one("SHOW server_version_num", as: String).to_i
      roles = ["PUBLIC"]
      roles << "CURRENT_USER" << "SESSION_USER" if version >= 95000
      roles << "CURRENT_ROLE" if version >= 140000
      roles
    end

    # Reads the object's ACL column as text (nil if the object itself
    # doesn't exist, surfaced as a clear failure by the caller's own
    # DB::ConnectionRefused/PQError rescues if the subsequent GRANT then
    # fails against a nonexistent object).
    # {acl_column, table_name, name_column} for every type whose ACL
    # lookup is a plain "single row by name" query - everything except
    # table/sequence/type below, which each need a real join/extra
    # WHERE clause instead of a single name match. table/column names
    # here are fixed Postgres catalog names hardcoded by this table
    # itself, never user input - only obj (always a $1 bind parameter)
    # comes from outside.
    SIMPLE_ACL_QUERIES = {
      "schema"     => {"nspacl", "pg_namespace", "nspname"},
      "database"   => {"datacl", "pg_database", "datname"},
      "language"   => {"lanacl", "pg_language", "lanname"},
      "tablespace" => {"spcacl", "pg_tablespace", "spcname"},

      "foreign_data_wrapper" => {"fdwacl", "pg_foreign_data_wrapper", "fdwname"},
      "foreign_server"       => {"srvacl", "pg_foreign_server", "srvname"},
      "parameter"            => {"paracl", "pg_parameter_acl", "parname"},
    }

    private def fetch_acl(db : DB::Connection, type : String, obj : String, schema : String?) : String?
      case type
      when "table"
        fetch_relacl(db, schema, obj, sequence_only: false)
      when "sequence"
        fetch_relacl(db, schema, obj, sequence_only: true)
      when "type"
        if schema
          db.query_one? "SELECT t.typacl::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace WHERE n.nspname = $1 AND t.typname = $2 ORDER BY t.typname", schema, obj, as: String?
        else
          db.query_one? "SELECT typacl::text FROM pg_type WHERE typname = $1 ORDER BY typname", obj, as: String?
        end
      when "function", "procedure"
        funcname = obj.split('(', 2)[0]
        if schema
          db.query_one? "SELECT p.proacl::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = $1 AND p.proname = $2 ORDER BY p.proname, p.proargtypes", schema, funcname, as: String?
        else
          db.query_one? "SELECT p.proacl::text FROM pg_proc p WHERE p.proname = $1 ORDER BY p.proname, p.proargtypes", funcname, as: String?
        end
      when "parameter"
        raise "PostgreSQL version must be >= 15 for type=parameter. Exit" unless pg_version_at_least?(db, 15)
        db.query_one? "SELECT paracl::text FROM pg_parameter_acl WHERE parname = $1 ORDER BY parname", obj, as: String?
      else
        acl_column, table_name, name_column = SIMPLE_ACL_QUERIES[type]? || raise "unsupported type: #{type}"
        db.query_one? "SELECT #{acl_column}::text FROM #{table_name} WHERE #{name_column} = $1 ORDER BY #{name_column}", obj, as: String?
      end
    end

    private def fetch_relacl(db : DB::Connection, schema : String?, obj : String, sequence_only : Bool) : String?
      relkinds = sequence_only ? "'S'" : "'r','p','v','m','f'"
      if schema
        db.query_one? "SELECT relacl::text FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = $1 AND c.relkind IN (#{relkinds}) AND c.relname = $2 ORDER BY c.relname", schema, obj, as: String?
      else
        db.query_one? "SELECT relacl::text FROM pg_class WHERE relkind IN (#{relkinds}) AND relname = $1 ORDER BY relname", obj, as: String?
      end
    end

    private def quote_ident(s : String) : String
      PluginHelpers::SqlQuoting.pg_quote_ident(s)
    end

    # Quotes a raw user-supplied identifier the way Ansible's
    # community.postgresql pg_quote_identifier does (see
    # PluginHelpers::SqlQuoting.pg_quote_identifier): unquoted dotted paths
    # split per fragment, embedded quotes doubled, over-deep dotted paths
    # and malformed quoting rejected with Ansible's own error
    # messages. The allow-list this replaces rejected entirely legitimate
    # identifiers (e.g. role: peering-manager - the hyphen), while the
    # quoting alone is what actually makes arbitrary text injection-safe.
    # id_type follows the object type: table/sequence/type objs may carry
    # up to three dot levels (db.schema.object), schema two, database one,
    # tablespace one; the types Ansible has no level of its own for
    # (language, foreign_data_wrapper, foreign_server, parameter) use
    # Ansible's own fallback id_type, 'table'.
    private def quote_identifier(s : String, id_type : String) : String
      PluginHelpers::SqlQuoting.pg_quote_identifier(s, id_type)
    end
  end
end

# Plugin entry point
input = STDIN.gets_to_end
config = JSON.parse(input)

plugin = Krikri::PostgresqlPrivsPlugin.new(config)
plugin.run
