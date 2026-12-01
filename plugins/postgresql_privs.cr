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
      objs : Array(String), all_in_schema : Bool, schema : String, login_db : String,
      check_mode : Bool, grant_option : Bool?, session_role : String?, fail_on_role : Bool,
      target_roles : Array(String)

    # Ansible's exit_json(changed=..., queries=executed_queries):
    # `failed: false` is backfilled by the controller after the module's
    # own kwargs, and there is no msg. Live-verified against
    # ansible-core 2.19.11 + community.postgresql 4.2.0.
    SUCCESS_KEY_ORDER = %w[changed queries failed]

    private def privs_result(changed : Bool, queries : Array(String)) : PluginResult
      PluginResult.new(changed: changed, failed: false, failed_flag: true,
        queries: queries.map { |query| JSON::Any.new(query) }, key_order: SUCCESS_KEY_ORDER)
    end

    # community.postgresql's shared connection spec still ACCEPTS its
    # deprecated aliases, and Ansible warns about each one the task uses
    # (both on stderr and in the registered result's trailing
    # `deprecations` list) - see PluginHelpers::PostgresqlDeprecations.
    def finalize_result(result : PluginResult) : PluginResult
      PluginHelpers::PostgresqlDeprecations.finalize(result, @params, db_alias: true)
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
        if session_role = p.session_role
          database.exec %(SET ROLE "#{session_role.gsub('"', "\"\"")}")
        end

        # Real's main() builds its Connection before it looks at privs at
        # all, so a bogus privilege name on an unreachable server reports
        # the connection failure instead (issue #2169).
        if invalid = invalid_privs_msg(p.type, p.privs)
          next PluginResult.new(changed: false, failed: true, msg: invalid)
        end

        run_grants(database, p)
      end
    rescue ex : DB::ConnectionRefused
      PluginHelpers::DbErrors.pg_connection_failed(ex, @params)
    rescue ex : PQ::PQError
      PluginHelpers::DbErrors.query_failed(ex, "PostgreSQL")
    end

    # Resolves objs/roles against the live DB (needed for
    # all_in_schema:/role-existence, see ResolvedParams' own doc comment)
    # and applies the grants - split out of #execute to keep its own
    # branch count down (ameba's cyclomatic-complexity budget).
    private def run_grants(database : DB::Database, p : ResolvedParams) : PluginResult
      raw_objs = p.all_in_schema ? all_objs_in_schema(database, p.type, p.schema) : p.objs

      objs = begin
        canonical_routines(database, p, raw_objs)
      rescue ex
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "could not resolve routine")
      end

      roles = begin
        resolve_roles!(database, p.roles_raw, p.fail_on_role)
      rescue ex
        return PluginResult.new(changed: false, failed: true, msg: ex.message || "invalid role")
      end
      return privs_result(false, [] of String) if roles.empty?
      return privs_result(false, [] of String) if raw_objs.empty?

      queries = built_queries(p, raw_objs, roles)

      changed = if p.type == "default_privs"
                  apply_all_default_privs(database, p, roles)
                elsif p.type == "group"
                  apply_all_group_grants(database, objs, roles, p.state, p.grant_option, p.check_mode)
                else
                  apply_all_grants(database, p.type, objs, p.schema, roles, p.privs, p.state, p.grant_option, p.check_mode)
                end
      attach_target_roles_warning(privs_result(changed, queries), p)
    end

    # Ansible only WARNS about target_roles: without type: default_privs
    # (only ALTER DEFAULT PRIVILEGES has a FOR ROLE clause, so no other
    # type can use it) and then carries on, and it does so after the
    # connection and its role checks - so this rides the finished result
    # instead of failing the task before it ever connects. Wording
    # live-verified against ansible-core 2.21.6 + community.postgresql
    # 4.2.0.
    private def attach_target_roles_warning(result : PluginResult, p : ResolvedParams) : PluginResult
      return result if p.target_roles.empty? || p.type == "default_privs"

      text = TARGET_ROLES_WARNING
      existing = result.extra["warnings"]?.try(&.as_a?) || [] of JSON::Any
      texts = existing.map { |entry| entry.as_s? || entry.to_s }
      texts << text unless texts.includes?(text)
      result.extra["warnings"] = JSON::Any.new(texts.map { |entry| JSON::Any.new(entry) })
      result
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
    # non-empty even when nothing changed. The SQL actually executed here
    # is the computed delta (#apply_grants), but both converge to the same
    # database state, and `queries` reports Ansible's shape.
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
                     "#{ALL_IN_SCHEMA_CLAUSES[p.type]} #{quote_ident(p.schema)}"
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

    # obj_ids: real quotes each object itself and then prefixes the schema
    # qualifier where the object type lives in one - applied to raw user
    # input (not the canonicalized signature #canonical_routines produces),
    # exactly as Ansible does, since Ansible never canonicalizes either.
    private def obj_ids(p : ResolvedParams, objs : Array(String)) : Array(String)
      if ROUTINE_TYPES.includes?(p.type)
        objs.map do |obj|
          name, args = obj.split('(', 2)
          "#{quote_ident(p.schema)}.#{quote_ident(name)}(#{args}"
        end
      elsif TYPES_WITH_SCHEMA.includes?(p.type)
        objs.map { |obj| "#{quote_ident(p.schema)}.#{quote_identifier(obj, "table")}" }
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
      in_schema = " IN SCHEMA #{quote_ident(p.schema)}"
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

    # Routine references are canonicalized once, up front, into the
    # fully-qualified signatures PostgreSQL itself renders; everything
    # downstream (ACL lookup, GRANT target) then works with those and
    # never re-parses user input. ALL_IN_SCHEMA already produces them in
    # this form, so it is passed through untouched, as is every
    # non-routine type.
    private def canonical_routines(db : DB::Database, p : ResolvedParams, objs : Array(String)) : Array(String)
      return objs if p.all_in_schema || !ROUTINE_TYPES.includes?(p.type)

      objs.map { |obj| resolve_routine(db, p.type, obj, p.schema)[0] }
    end

    # Parses and validates every parameter, raising with a clear message
    # on the first problem found (caught by #execute).
    # privs: for default_privs is deliberately NOT expanded the way every
    # other type's is: ALTER DEFAULT PRIVILEGES takes the privilege list
    # verbatim, so `ALL` stays `ALL` in the emitted SQL (Ansible
    # does the same - "we don't want privs to be quoted here").
    # Expansion to letters happens per object class at apply time, since
    # ALL means different privileges for TABLES than for SEQUENCES.
    private def default_privs_list(privs_param : String?) : Array(String)
      raise %(Argument "privs" is required for type "default_privs".) unless privs_param
      privs_param.split(',').map(&.strip.upcase).reject(&.empty?)
    end

    # objs: for default_privs are object *classes*, not object names.
    private def default_privs_classes(objs_param : String?) : Array(String)
      raise %(Argument "objs" is required for type "default_privs".) unless objs_param

      classes = if objs_param.strip.upcase == "ALL_DEFAULT"
                  ALL_DEFAULT_CLASSES.dup
                else
                  objs_param.split(',').map(&.strip.upcase).reject(&.empty?)
                end

      classes.each do |cls|
        unless DEFAULT_OBJ_CLASSES.has_key?(cls)
          raise "objs for type 'default_privs' must be one of #{DEFAULT_OBJ_CLASSES.keys.join(", ")} or ALL_DEFAULT, got '#{cls}'"
        end
      end
      raise %(Argument "objs" is required for type "default_privs".) if classes.empty?

      classes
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

    # Ansible's own wording ("Invalid privileges specified: %s" over
    # `privs.difference(VALID_PRIVS)`), including the Python frozenset
    # repr: real's element order is CPython's hash order, i.e. arbitrary
    # and different between two runs for more than one invalid name, so
    # the task's own order is used for that case. A name that is valid
    # globally but not for this object type passes that check in real and
    # is refused later by the server (real reports the GRANT statement it
    # built and the server's "invalid privilege type ... for ..."), so
    # this plugin's own wording is used for it.
    private def invalid_privs_msg(type : String, privs : Array(String)) : String?
      invalid = privs.reject { |priv| VALID_PRIVS.includes?(priv) }
      unless invalid.empty?
        return "Invalid privileges specified: frozenset({#{invalid.map { |priv| "'#{priv}'" }.join(", ")}})"
      end

      return nil if type == "default_privs"

      begin
        privs.each { |priv| PluginHelpers::PostgresqlAcl.letter_for(type, priv) }
      rescue ex
        return ex.message || "invalid privilege"
      end
      nil
    end

    # Ansible warns about (and then ignores) target_roles: for every type
    # but default_privs; see #attach_target_roles_warning.
    TARGET_ROLES_WARNING = %("target_roles" will be ignored Argument "type: default_privs" is required for usage of "target_roles".)

    private def parse_target_roles : Array(String)
      (@params["target_roles"]? || "").split(',').map(&.strip).reject(&.empty?)
    end

    private def resolve_params! : ResolvedParams
      type = @params["type"]? || "table"
      state = @params["state"]? || "present"
      validate_type_and_state!(type, state)

      # Ansible aliases: privs: -> priv:, roles: -> role:,
      # login_db: -> db:/database:, objs: -> obj: (below). Same bug
      # class fixed for postgresql_db/postgresql_user/mysql_db/
      # mysql_user in round 43 (robertdebock.postgres) - a real
      # playbook using any of these aliases got treated as if the
      # param was never set at all.
      privs_param = unset_if_empty(@params["privs"]? || @params["priv"]?)
      roles_param = @params["roles"]? || @params["role"]?
      raise "roles is required" unless roles_param

      login_db = @params["login_db"]? || @params["db"]? || @params["database"]? || "postgres"

      schema_param = unset_if_empty(@params["schema"]?)

      # Ansible's own pre-connection validation order is schema, then objs,
      # then privs, and the first problem found is the one it reports - a
      # schema/type mismatch therefore wins over a missing privs.
      validate_schema!(type, schema_param)
      objs, all_in_schema = resolve_objs!(type, login_db)

      privs = resolve_privs_for(type, privs_param)
      privs_raw = if privs_param
                    privs_param.split(',').map(&.strip.upcase).reject(&.empty?)
                  else
                    [] of String
                  end

      schema = schema_param || "public"
      roles_raw = roles_param.split(',').map(&.strip).reject(&.empty?)
      target_roles = parse_target_roles

      build_resolved_params(type, state, privs, privs_raw, roles_raw, objs, all_in_schema,
        target_roles, schema, login_db)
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
      schema : String, login_db : String,
    ) : ResolvedParams
      ResolvedParams.new(
        type: type, state: state, privs: privs, privs_raw: privs_raw,
        roles_raw: roles_raw, objs: objs, all_in_schema: all_in_schema,
        target_roles: target_roles,
        schema: schema, login_db: login_db, check_mode: true?(@params["_ansible_check_mode"]?),
        grant_option: @params["grant_option"]?.try { |v| true?(v) },
        session_role: @params["session_role"]?, fail_on_role: true?(@params["fail_on_role"]?, default: true),
      )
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
      objs_param = unset_if_empty(@params["objs"]? || @params["obj"]?)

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
        parsed = objs_param.split(',').map(&.strip).reject(&.empty?)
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
    private def all_objs_in_schema(db : DB::Database, type : String, schema : String) : Array(String)
      # Routines come back as fully-qualified signatures, the same form
      # #resolve_routine produces, so overloads are addressed
      # individually rather than collapsing to one ambiguous bare name.
      if ROUTINE_TYPES.includes?(type)
        return db.query_all <<-SQL, schema, PROKINDS[type].to_s, as: String
          SELECT quote_ident(n.nspname) || '.' || quote_ident(p.proname) || '(' ||
                   coalesce((SELECT string_agg(format_type(t, NULL), ', ' ORDER BY ord)
                             FROM unnest(p.proargtypes) WITH ORDINALITY AS a(t, ord)), '') || ')'
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname = $1 AND p.prokind = $2::"char"
          ORDER BY 1
        SQL
      end

      relkinds = type == "table" ? "'r', 'v', 'm', 'p', 'f'" : "'S'"
      db.query_all <<-SQL, schema, as: String
        SELECT c.relname FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = $1 AND c.relkind IN (#{relkinds})
        ORDER BY c.relname
      SQL
    end

    # Checks each requested role against pg_roles (PUBLIC always exists,
    # matching Ansible's own is_implicit_role short-circuit).
    # fail_on_role: true raises immediately on the first missing role
    # (caught by #execute's own rescue right at the call site);
    # fail_on_role: false skips just that role and continues - #execute
    # treats an empty result as "nothing to do", matching Ansible's
    # own behavior exactly.
    private def resolve_roles!(db : DB::Database, roles_raw : Array(String), fail_on_role : Bool) : Array(String)
      roles_raw.select do |role|
        next true if role == "PUBLIC"

        exists = db.query_one? "SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = $1", role, as: Int32?
        next true if exists

        raise "Role '#{role}' does not exist" if fail_on_role
        false
      end
    end

    # Loops every (obj, role) pair, computing and applying each one's own
    # GRANT/REVOKE delta - split out of #execute to keep its own branch
    # count down (ameba's cyclomatic-complexity budget).
    private def apply_all_grants(
      db : DB::Database, type : String, objs : Array(String), schema : String, roles : Array(String),
      privs : Array(String), state : String, grant_option : Bool?, check_mode : Bool,
    ) : Bool
      changed = false

      objs.each do |obj|
        acl = PluginHelpers::PostgresqlAcl.parse(fetch_acl(db, type, obj, schema))

        roles.each do |role|
          changed |= apply_grants(db, type, obj, schema, role, privs, state, grant_option, acl, check_mode)
        end
      end

      changed
    end

    # Computes and (unless check_mode) applies the GRANT/REVOKE delta for
    # a single (obj, role) pair, returning whether anything changed.
    private def apply_grants(
      db : DB::Database, type : String, obj : String, schema : String, role : String,
      privs : Array(String), state : String, grant_option : Bool?, acl : Hash(String, Hash(Char, Bool)), check_mode : Bool,
    ) : Bool
      letters = privs.map { |priv| PluginHelpers::PostgresqlAcl.letter_for(type, priv) }
      to_grant, to_revoke, to_revoke_option = grant_delta(privs, letters, role, state, grant_option, acl)

      changed = !to_grant.empty? || !to_revoke.empty? || !to_revoke_option.empty?
      return changed if check_mode || !changed

      execute_grant_statements(db, type, obj, schema, role, to_grant, to_revoke, to_revoke_option, grant_option)
      changed
    end

    # All three possible statements (GRANT, REVOKE, REVOKE GRANT OPTION
    # FOR) are computed into their own lists *before* anything executes,
    # so #apply_grants's check_mode short-circuit and its returned
    # `changed` value both see the complete picture - a
    # `grant_option: false` request that only needs to strip an existing
    # privilege's grant option (the privilege itself staying granted)
    # doesn't touch to_grant/to_revoke at all, so it has to contribute to
    # `changed` on its own via to_revoke_option.
    private def grant_delta(
      privs : Array(String), letters : Array(Char), role : String,
      state : String, grant_option : Bool?, acl : Hash(String, Hash(Char, Bool)),
    ) : {Array(String), Array(String), Array(String)}
      to_grant = [] of String
      to_revoke = [] of String
      to_revoke_option = [] of String

      privs.zip(letters).each do |priv, letter|
        has_priv = PluginHelpers::PostgresqlAcl.has_privilege?(acl, role, letter)
        has_option = PluginHelpers::PostgresqlAcl.has_grant_option?(acl, role, letter)

        if state == "present"
          to_grant << priv unless has_priv
          # has_priv/!has_priv are mutually exclusive with the branch
          # above, so this can never add priv to to_grant twice.
          to_grant << priv if grant_option == true && has_priv && !has_option
        else
          to_revoke << priv if has_priv
        end

        to_revoke_option << priv if grant_option == false && has_option
      end

      {to_grant, to_revoke, to_revoke_option}
    end

    private def execute_grant_statements(
      db : DB::Database, type : String, obj : String, schema : String, role : String,
      to_grant : Array(String), to_revoke : Array(String), to_revoke_option : Array(String), grant_option : Bool?,
    )
      target = qualified_object(type, obj, schema)
      grantee = role == "PUBLIC" ? "PUBLIC" : quote_ident(role)

      unless to_grant.empty?
        option_clause = grant_option == true ? " WITH GRANT OPTION" : ""
        db.exec "GRANT #{sql_priv_list(to_grant)} ON #{object_kind(type)} #{target} TO #{grantee}#{option_clause}"
      end

      unless to_revoke.empty?
        db.exec "REVOKE #{sql_priv_list(to_revoke)} ON #{object_kind(type)} #{target} FROM #{grantee}"
      end

      unless to_revoke_option.empty?
        db.exec "REVOKE GRANT OPTION FOR #{sql_priv_list(to_revoke_option)} ON #{object_kind(type)} #{target} FROM #{grantee}"
      end
    end

    # Ansible's own VALID_PRIVS spells the parameter: type's second
    # privilege `ALTER_SYSTEM` (an underscore, since a bare privilege
    # name can't contain a space) but the actual SQL keyword is the
    # two-word `ALTER SYSTEM` - swapped back here, the same
    # underscore-to-space substitution Ansible's own query building
    # does (`','.join(privs).replace('_', ' ')`). A no-op for every
    # other privilege name in this codebase, none of which contain an
    # underscore.
    private def sql_priv_list(privs : Array(String)) : String
      privs.map(&.gsub('_', ' ')).join(", ")
    end

    # type: default_privs - ALTER DEFAULT PRIVILEGES, which controls the
    # privileges objects will get *when they are created in future*, not
    # the privileges of anything that exists now. It is stored in
    # `pg_default_acl` rather than on any object, so none of the
    # fetch_acl/qualified_object machinery above applies; this is a
    # parallel path, not another object type.
    #
    # Ansible executes its statements unconditionally and reports
    # `changed` by diffing `pg_default_acl` before and after. That cannot
    # support check_mode (it would have to actually make the change to
    # find out), so idempotency here is computed *predictively* from the
    # current defaclacl instead - the same approach the rest of this
    # plugin already takes for ordinary ACLs, and it produces the same
    # changed/unchanged answer.
    #
    # `state: present` is declarative, matching Ansible's own
    # REVOKE-ALL-then-GRANT pair: afterwards the grantee holds exactly
    # `privs` for that class, no more. So "already correct" means the
    # current letter set equals the desired one, not merely contains it.
    private def apply_all_default_privs(db : DB::Database, p : ResolvedParams, roles : Array(String)) : Bool
      # With no target_roles:, ALTER DEFAULT PRIVILEGES applies to the
      # role running the statement, which is what pg_default_acl records
      # in defaclrole - so that is what idempotency must be checked
      # against.
      owners = p.target_roles.empty? ? [current_role(db)] : p.target_roles

      # state: absent revokes across a fixed class list regardless of
      # objs:, exactly as Ansible's own build_absent does.
      classes = p.state == "absent" ? ABSENT_DEFAULT_CLASSES : p.objs

      changed = false
      owners.each do |owner|
        classes.each do |cls|
          roles.each do |role|
            changed = true if apply_default_priv(db, p, owner, cls, role)
          end
        end
      end
      changed
    end

    # One {owner, class, grantee} triple. Returns whether anything needed
    # changing (and, unless check_mode, changed it).
    private def apply_default_priv(db : DB::Database, p : ResolvedParams, owner : String, cls : String, role : String) : Bool
      objtype, letter_type = DEFAULT_OBJ_CLASSES[cls]

      desired = if p.state == "absent"
                  [] of String
                elsif p.privs.includes?("ALL") || p.privs.includes?("ALL PRIVILEGES")
                  PluginHelpers::PostgresqlAcl.all_privs(letter_type)
                else
                  p.privs
                end

      # Validate against the class, not the type: FUNCTIONS only accepts
      # EXECUTE, TYPES only USAGE, and so on.
      desired.each do |priv|
        PluginHelpers::PostgresqlAcl.letter_for(letter_type, priv)
      end

      parsed = PluginHelpers::PostgresqlAcl.parse(fetch_default_acl(db, owner, p.schema, objtype))
      grantee = role == "PUBLIC" ? "" : role
      current = PluginHelpers::PostgresqlAcl.all_privs(letter_type).select do |priv|
        PluginHelpers::PostgresqlAcl.has_privilege?(parsed, grantee, PluginHelpers::PostgresqlAcl.letter_for(letter_type, priv))
      end

      return false if current.to_set == desired.to_set
      return true if p.check_mode

      execute_default_priv_statements(db, p, owner, cls, role, desired)
      true
    end

    private def execute_default_priv_statements(
      db : DB::Database, p : ResolvedParams, owner : String, cls : String, role : String, desired : Array(String),
    )
      grantee = role == "PUBLIC" ? "PUBLIC" : quote_ident(role)
      # target_roles: is only emitted when it was actually given - with no
      # FOR ROLE clause the statement implicitly applies to the current
      # role, which is what owner already resolved to.
      for_role = p.target_roles.empty? ? "" : " FOR ROLE #{quote_ident(owner)}"
      in_schema = " IN SCHEMA #{quote_ident(p.schema)}"

      # REVOKE ALL first, so the end state is exactly `desired` rather
      # than the union of desired and whatever was there before -
      # Ansible pairs the same two statements for state: present.
      db.exec "ALTER DEFAULT PRIVILEGES#{for_role}#{in_schema} REVOKE ALL ON #{cls} FROM #{grantee}"
      return if desired.empty?

      option = p.grant_option == true ? " WITH GRANT OPTION" : ""
      db.exec "ALTER DEFAULT PRIVILEGES#{for_role}#{in_schema} GRANT #{sql_priv_list(desired)} ON #{cls} TO #{grantee}#{option}"
    end

    private def fetch_default_acl(db : DB::Database, owner : String, schema : String, objtype : Char) : String?
      db.query_one? <<-SQL, owner, schema, objtype.to_s, as: String?
        SELECT a.defaclacl::text
        FROM pg_default_acl a
        JOIN pg_roles r ON r.oid = a.defaclrole
        JOIN pg_namespace n ON n.oid = a.defaclnamespace
        WHERE r.rolname = $1 AND n.nspname = $2 AND a.defaclobjtype = $3::"char"
      SQL
    end

    private def current_role(db : DB::Database) : String
      db.query_one "SELECT current_user", as: String
    end

    # type: group is a fundamentally different SQL construct from every
    # other type above - `GRANT role TO role` (role membership, checked
    # against `pg_auth_members`), not `GRANT priv ON object TO role` (an
    # ACL entry on `relacl`/`nspacl`/etc.) - so it bypasses
    # PostgresqlAcl/apply_all_grants entirely rather than being shoehorned
    # into the privilege-letter machinery above. objs: here are the
    # group/role names being granted; roles: are the members receiving
    # membership in them (Ansible's own naming, kept as-is even
    # though "objs"/"roles" read oddly for this one type).
    private def apply_all_group_grants(
      db : DB::Database, groups : Array(String), members : Array(String),
      state : String, grant_option : Bool?, check_mode : Bool,
    ) : Bool
      changed = false

      groups.each do |group|
        members.each do |member|
          changed |= apply_group_grant(db, group, member, state, grant_option, check_mode)
        end
      end

      changed
    end

    private def apply_group_grant(
      db : DB::Database, group : String, member : String,
      state : String, grant_option : Bool?, check_mode : Bool,
    ) : Bool
      is_member, has_admin = group_membership(db, group, member)

      if state == "present"
        apply_group_grant_present(db, group, member, grant_option, is_member, has_admin, check_mode)
      else
        return false unless is_member
        return true if check_mode

        db.exec %(REVOKE #{quote_ident(group)} FROM #{quote_ident(member)})
        true
      end
    end

    private def apply_group_grant_present(
      db : DB::Database, group : String, member : String, grant_option : Bool?,
      is_member : Bool, has_admin : Bool, check_mode : Bool,
    ) : Bool
      needs_grant = !is_member || (grant_option == true && !has_admin)
      needs_revoke_admin = !needs_grant && grant_option == false && has_admin
      return false unless needs_grant || needs_revoke_admin
      return true if check_mode

      if needs_grant
        option_clause = grant_option == true ? " WITH ADMIN OPTION" : ""
        db.exec %(GRANT #{quote_ident(group)} TO #{quote_ident(member)}#{option_clause})
      else
        db.exec %(REVOKE ADMIN OPTION FOR #{quote_ident(group)} FROM #{quote_ident(member)})
      end
      true
    end

    # {is_member, has_admin_option} for (group, member) - queried
    # directly against pg_auth_members (verified against a real
    # PostgreSQL 17 server: no rows at all means not a member, exactly
    # one row with admin_option true/false otherwise), not derived from
    # any ACL array - group membership isn't stored as an aclitem[] at
    # all, unlike every other type this plugin handles.
    private def group_membership(db : DB::Database, group : String, member : String) : {Bool, Bool}
      admin_option = db.query_one? <<-SQL, group, member, as: Bool?
        SELECT am.admin_option FROM pg_catalog.pg_auth_members am
        JOIN pg_catalog.pg_roles g ON g.oid = am.roleid
        JOIN pg_catalog.pg_roles m ON m.oid = am.member
        WHERE g.rolname = $1 AND m.rolname = $2
      SQL

      {!admin_option.nil?, admin_option == true}
    end

    # Maps our own snake_case type: value to the actual SQL keyword(s)
    # GRANT/REVOKE ON expects - a plain lookup table rather than a
    # case/when chain (ameba's cyclomatic-complexity budget counts each
    # `when` as a branch; a Hash literal isn't branching at all).
    OBJECT_KINDS = {
      "table" => "TABLE", "sequence" => "SEQUENCE", "schema" => "SCHEMA", "database" => "DATABASE",
      "language" => "LANGUAGE", "tablespace" => "TABLESPACE", "type" => "TYPE",
      "foreign_data_wrapper" => "FOREIGN DATA WRAPPER", "foreign_server" => "FOREIGN SERVER",
      "parameter" => "PARAMETER",
      "function" => "FUNCTION", "procedure" => "PROCEDURE",
    }

    # pg_proc.prokind for each routine type: 'f' ordinary function,
    # 'p' procedure. Aggregates ('a') and window functions ('w') are
    # deliberately not addressable - Ansible's module doesn't expose
    # them either.
    PROKINDS = {"function" => 'f', "procedure" => 'p'}

    private def object_kind(type : String) : String
      OBJECT_KINDS[type]? || raise "unsupported type: #{type}"
    end

    private def qualified_object(type : String, obj : String, schema : String) : String
      # function/procedure are resolved through the server itself (see
      # #resolve_routine) and arrive here already fully qualified and
      # correctly quoted, signature included - re-quoting would produce
      # `"public.f(integer)"` as a single identifier.
      return obj if ROUTINE_TYPES.includes?(type)

      if TYPES_WITH_SCHEMA.includes?(type)
        "#{quote_identifier(schema, "schema")}.#{quote_identifier(obj, obj_id_type(type))}"
      else
        quote_identifier(obj, obj_id_type(type))
      end
    end

    # Resolves one user-supplied routine reference - `myfunc`, or
    # `myfunc(int, text)` when overloads make the bare name ambiguous -
    # to `{qualified_signature, proacl}`.
    #
    # The signature is *never* interpolated from user input. It is bound
    # as a parameter and cast to `regprocedure`, so PostgreSQL's own
    # parser resolves it and PostgreSQL's own `pg_get_function_identity_
    # arguments` renders the canonical argument list back. That both
    # removes any injection surface (the alternative - splitting
    # `name(a, b)` in Crystal and interpolating the pieces - would have
    # to hand-parse types like `character varying`, `int[]` and
    # `public.mytype`) and makes overload resolution and type aliasing
    # exactly PostgreSQL's, not an approximation of it: `int` and
    # `integer` resolve to the same function, as they do in psql.
    #
    # Errors from the cast (no such function, ambiguous bare name) are
    # PostgreSQL's own, surfaced through #execute's PQError rescue.
    #
    # The signature is rendered from `proargtypes` via `format_type`
    # rather than the more obvious `pg_get_function_identity_arguments`,
    # because that function includes argument *names* and modes
    # (`f1(a integer)`, `p1(IN a integer)`). GRANT accepts that form, but
    # `regprocedure` input does not - it would fail with "syntax error at
    # or near \"integer\"" when the same string is later used to look the
    # ACL back up. `proargtypes` yields `f1(integer)`, which is valid for
    # both, and covers exactly the IN/INOUT arguments that identify a
    # routine (OUT arguments are correctly excluded).
    private def resolve_routine(db : DB::Database, type : String, obj : String, schema : String) : {String, String?}
      reference = obj.includes?('.') ? obj : "#{schema}.#{obj}"
      wanted = PROKINDS[type]

      row = db.query_one? <<-SQL, reference, as: {String, String, String?}
        SELECT
          quote_ident(n.nspname) || '.' || quote_ident(p.proname) || '(' ||
            coalesce((SELECT string_agg(format_type(t, NULL), ', ' ORDER BY ord)
                      FROM unnest(p.proargtypes) WITH ORDINALITY AS a(t, ord)), '') || ')',
          p.prokind::text,
          p.proacl::text
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE p.oid = $1::regprocedure
      SQL

      raise "#{type} '#{obj}' not found in schema '#{schema}'" unless row
      signature, prokind, acl = row

      # A procedure addressed as a function (or vice versa) would
      # otherwise produce a confusing server-side syntax error from the
      # GRANT itself, since the object exists but under the other keyword.
      unless prokind == wanted.to_s
        actual = PROKINDS.key_for?(prokind[0]?) || "routine of kind '#{prokind}'"
        raise "'#{obj}' is a #{actual}, not a #{type}"
      end

      {signature, acl}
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

    private def fetch_acl(db : DB::Database, type : String, obj : String, schema : String) : String?
      case type
      when "table"
        fetch_relacl(db, schema, obj, sequence_only: false)
      when "sequence"
        fetch_relacl(db, schema, obj, sequence_only: true)
      when "type"
        db.query_one? <<-SQL, schema, obj, as: String?
          SELECT t.typacl::text FROM pg_type t
          JOIN pg_namespace n ON n.oid = t.typnamespace
          WHERE n.nspname = $1 AND t.typname = $2
        SQL
      when "function", "procedure"
        # obj is already the canonical signature run_grants resolved, so
        # the regprocedure cast here is an exact-match lookup, not
        # overload resolution.
        db.query_one? "SELECT p.proacl::text FROM pg_proc p WHERE p.oid = $1::regprocedure", obj, as: String?
      else
        acl_column, table_name, name_column = SIMPLE_ACL_QUERIES[type]? || raise "unsupported type: #{type}"
        db.query_one? "SELECT #{acl_column}::text FROM #{table_name} WHERE #{name_column} = $1", obj, as: String?
      end
    end

    private def fetch_relacl(db : DB::Database, schema : String, obj : String, sequence_only : Bool) : String?
      relkind_clause = sequence_only ? "AND relkind = 'S' " : ""
      db.query_one? <<-SQL, schema, obj, as: String?
        SELECT relacl::text FROM pg_class
        WHERE relname = $2 #{relkind_clause}AND relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = $1)
      SQL
    end

    private def quote_ident(s : String) : String
      PluginHelpers::SqlQuoting.pg_quote_ident(s)
    end

    # Which pg_quote_identifier dot-level the object type's objs: may
    # carry; types the real map has no entry for keep Ansible's own fallback
    # id_type, 'table' (see quote_identifier's doc comment).
    OBJ_ID_TYPES = {
      "table"      => "table",
      "sequence"   => "sequence",
      "schema"     => "schema",
      "database"   => "database",
      "tablespace" => "tablespace",
    }

    private def obj_id_type(type : String) : String
      OBJ_ID_TYPES[type]? || "table"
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
