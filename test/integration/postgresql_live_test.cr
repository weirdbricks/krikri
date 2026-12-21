require "../minitest_helper"
require "socket"

# Live-server integration spec for postgresql_query and postgresql_user,
# driven through the real plugin binaries (PluginSpecHelper) against a
# throwaway PostgreSQL at 127.0.0.1:15432 - the same pattern cli_spec.cr's
# "requires a real server at 127.0.0.1:15432" smoke test uses. With no
# server listening there, the spec pendings instead of failing.
#
# Covers two real bugs found by an ad-hoc CLI comparison sweep against
# Ansible (2026-09-13):
#
# 1. postgresql_query flattened a multi-row SELECT's result set down to
#    only its first row (and returned it as a bare object instead of an
#    array) - silent data loss; and integer columns came back as JSON
#    strings instead of native numbers.
#
# 2. postgresql_user unconditionally ran ALTER ROLE ... PASSWORD when a
#    password: was given, so every repeat call reported changed: true;
#    Ansible diffs the desired password against the stored
#    pg_authid.rolpassword verifier and no-ops when they match.
private def postgres_reachable? : Bool
  PluginSpecHelper.postgres_server_at?("127.0.0.1", 15432)
end

POSTGRES_LOGIN = {
  "login_host"     => "127.0.0.1",
  "login_port"     => "15432",
  "login_user"     => "postgres",
  "login_password" => "rootpass",
}

describe "postgresql_query/postgresql_user against a real PostgreSQL server at 127.0.0.1:15432" do
  # One shared throwaway server with fixed db/role names: never run in parallel with
  # sibling workers (see test/minitest_helper.cr).
  serial!

  describe "postgresql_query" do
    it "returns the full multi-row result set as an array of typed row objects" do
      skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
      PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "DROP TABLE IF EXISTS krikri_spec_rows",
      }))
      PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "CREATE TABLE krikri_spec_rows (id INT PRIMARY KEY, name VARCHAR(50))",
      }))
      insert = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "INSERT INTO krikri_spec_rows VALUES (1, 'alice'), (2, 'bob')",
      }))
      insert["changed"].as_bool.must_equal(true)

      select_result = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "SELECT * FROM krikri_spec_rows ORDER BY id",
      }))

      select_result["rowcount"].as_i.must_equal(2)
      rows = select_result["query_result"].as_a
      rows.size.must_equal(2)
      # Native JSON integers - not "1"/"2" strings (psycopg2 hands
      # Ansible native ints).
      rows[0]["id"].as_i.must_equal(1)
      rows[0]["name"].as_s.must_equal("alice")
      rows[1]["id"].as_i.must_equal(2)
      rows[1]["name"].as_s.must_equal("bob")
      # query_all_results: one row-list per statement, same rows.
      all_rows = select_result["query_all_results"].as_a[0].as_a
      all_rows.size.must_equal(2)
      all_rows[1]["id"].as_i.must_equal(2)
      # SELECTs never report changed (the Ansible module's command-tag rule).
      select_result["changed"].as_bool.must_equal(false)

      PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "DROP TABLE krikri_spec_rows",
      }))
    end

    it "coerces numeric column types to native JSON numbers" do
      skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
      result = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
        "login_db" => "postgres",
        "query"    => "SELECT 7::int AS i, 8::bigint AS b, 2.5::float8 AS f, 1.23::numeric AS n",
      }))
      row = result["query_result"].as_a[0]
      row["i"].as_i.must_equal(7)
      row["b"].as_i.must_equal(8)
      row["f"].as_f.must_equal(2.5)
      # Ansible module's convert_to_supported: Decimal -> float, i.e. a
      # native JSON number (not the string "1.23").
      row["n"].as_f.must_equal(1.23)
    end
  end

  describe "postgresql_user" do
    it "reports changed: false on an unchanged repeat call with the same password" do
      skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
      created = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
        "name"     => "krikri_spec_role",
        "password" => "s3cretpw",
      }))
      created["changed"].as_bool.must_equal(true)

      repeat = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
        "name"     => "krikri_spec_role",
        "password" => "s3cretpw",
      }))
      # The core idempotency regression: this used to be true on every
      # call because the plugin never compared against the stored
      # pg_authid.rolpassword verifier.
      repeat["changed"].as_bool.must_equal(false)

      changed = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
        "name"     => "krikri_spec_role",
        "password" => "otherpw",
      }))
      changed["changed"].as_bool.must_equal(true)

      dropped = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
        "name"  => "krikri_spec_role",
        "state" => "absent",
      }))
      dropped["changed"].as_bool.must_equal(true)
    end
  end
end

# Issue #3150's live shapes: mogrified query/error text, psycopg2/Ansible
# value typing, positional/named binds, check-mode rollback, search_path,
# client encoding and typed arrays. Live-verified against ansible-core
# 2.21.6 + community.postgresql 4.2.0 on PostgreSQL 16.
describe "postgresql_query live shapes (issue #3150)" do
  serial!

  it "mogrifies positional and named arguments and renders typed results" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    positional = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db"        => "postgres",
      "query"           => "SELECT %s::text AS a, %s::int[] AS b, %s AS c",
      "positional_args" => %(["o'brien", [1, 2], null]),
    }))
    positional["query"].as_s.must_equal("SELECT 'o''brien'::text AS a, '{1, 2}'::int[] AS b, NULL AS c")
    row = positional["query_result"].as_a[0]
    row["a"].as_s.must_equal("o'brien")
    row["b"].as_a.map(&.as_i).must_equal([1, 2])
    row["c"].raw.nil?.must_equal(true)

    named = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db"   => "postgres",
      "query"      => "SELECT %(id)s::int AS id, %(name)s::text AS name",
      "named_args" => %({"id": 7, "name": "alice"}),
    }))
    named["query"].as_s.must_equal("SELECT 7::int AS id, 'alice'::text AS name")
    named["query_list"].as_a.map(&.as_s).must_equal(["SELECT %(id)s::int AS id, %(name)s::text AS name"])

    typed = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "SELECT '2024-01-02'::date AS d, '2024-01-02 03:04:05'::timestamp AS ts, " \
                 "'2024-01-02 03:04:05+02'::timestamptz AS tstz, '03:04:05'::time AS tm, " \
                 "'1 day 2 hours'::interval AS iv, '\\x6869'::bytea AS by, ARRAY[1,2] AS arr",
    }))
    typed_row = typed["query_result"].as_a[0]
    typed_row["d"].as_s.must_equal("2024-01-02")
    typed_row["ts"].as_s.must_equal("2024-01-02T03:04:05")
    typed_row["tstz"].as_s.must_equal("2024-01-02T01:04:05+00:00")
    typed_row["tm"].as_s.must_equal("03:04:05")
    typed_row["iv"].as_s.must_equal("1 day, 2:00:00")
    typed_row["by"].as_a.map(&.as_s).must_equal(["h", "i"])
    typed_row["arr"].as_a.map(&.as_i).must_equal([1, 2])
  end

  it "rolls back check mode statements and reports psycopg2 SQL error wording" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "DROP TABLE IF EXISTS krikri_spec_check",
    }))
    PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "CREATE TABLE krikri_spec_check (id int)",
    }))
    checked = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db"            => "postgres",
      "query"               => "INSERT INTO krikri_spec_check VALUES (1)",
      "_ansible_check_mode" => "true",
    }))
    checked["changed"].as_bool.must_equal(true)
    checked["statusmessage"].as_s.must_equal("INSERT 0 1")
    count = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "SELECT count(*)::int AS c FROM krikri_spec_check",
    }))
    count["query_result"].as_a[0]["c"].as_i.must_equal(0)

    error = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "SELECT * FROM krikri_spec_missing_table",
    }))
    error["failed"].as_bool.must_equal(true)
    error["msg"].as_s.must_equal(
      "Cannot execute SQL 'SELECT * FROM krikri_spec_missing_table' None: " \
      "relation \"krikri_spec_missing_table\" does not exist\n" \
      "LINE 1: SELECT * FROM krikri_spec_missing_table\n" \
      "                      ^\n, query list: ['SELECT * FROM krikri_spec_missing_table']")

    PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "DROP TABLE krikri_spec_check",
    }))
  end

  it "applies search_path and client encoding" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    path = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db"    => "postgres",
      "query"       => "SHOW search_path",
      "search_path" => %(["pg_catalog", "public"]),
    }))
    path["statusmessage"].as_s.must_equal("SHOW")
    path["query_result"].as_a[0]["search_path"].as_s.must_equal("pg_catalog, public")

    encoded = PluginSpecHelper.run("postgresql_query", POSTGRES_LOGIN.merge({
      "login_db" => "postgres",
      "query"    => "SELECT chr(233) AS s",
      "encoding" => "LATIN1",
    }))
    encoded["query_result"].as_a[0]["s"].as_s.must_equal("é")
  end
end

# Issue #3151's live shapes: frozenset flag order, combined ALTER USER
# templates, comment/configuration/expires/conn_limit idempotency,
# PUBLIC and fail_on_user. Live-verified against ansible-core 2.21.6 +
# community.postgresql 4.2.0 on PostgreSQL 16.
describe "postgresql_user live shapes (issue #3151)" do
  serial!

  it "creates roles with real frozenset flag order and emits combined ALTER statements" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_u3151", "state" => "absent"}))
    created = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
      "name"            => "krikri_spec_u3151",
      "password"        => "secret1",
      "role_attr_flags" => "CREATEDB,CREATEROLE,LOGIN,INHERIT,SUPERUSER,REPLICATION,BYPASSRLS",
    }))
    created["queries"].as_a.map(&.as_s).must_equal([
      "CREATE USER \"krikri_spec_u3151\" WITH ENCRYPTED PASSWORD %(password)s " \
      "SUPERUSER REPLICATION BYPASSRLS LOGIN CREATEDB CREATEROLE INHERIT",
    ])

    altered = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
      "name"            => "krikri_spec_u3151",
      "password"        => "secret2",
      "role_attr_flags" => "NOCREATEDB,INHERIT",
    }))
    altered["changed"].as_bool.must_equal(true)
    altered["queries"].as_a.map(&.as_s).must_equal([
      "ALTER USER \"krikri_spec_u3151\" WITH ENCRYPTED PASSWORD %(password)s NOCREATEDB INHERIT",
    ])
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_u3151", "state" => "absent"}))
  end

  it "manages comment, configuration, expires and conn_limit idempotently" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_u3151b", "state" => "absent"}))
    created = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
      "name"          => "krikri_spec_u3151b",
      "expires"       => "2030-01-01",
      "conn_limit"    => "3",
      "comment"       => "it's live",
      "configuration" => %({"work_mem":"16MB"}),
    }))
    created["queries"].as_a.map(&.as_s).must_equal([
      "CREATE USER \"krikri_spec_u3151b\" VALID UNTIL %(expires)s CONNECTION LIMIT 3 ",
      "COMMENT ON ROLE \"krikri_spec_u3151b\" IS 'it''s live'",
      "ALTER ROLE \"krikri_spec_u3151b\" SET \"work_mem\" TO '16MB';",
    ])
    repeat = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
      "name"          => "krikri_spec_u3151b",
      "expires"       => "2030-01-01",
      "conn_limit"    => "3",
      "comment"       => "it's live",
      "configuration" => %({"work_mem":"16MB"}),
    }))
    repeat["changed"].as_bool.must_equal(false)
    repeat["queries"].as_a.must_be_empty
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_u3151b", "state" => "absent"}))
  end

  it "reports fail_on_user false on a dependent role and PUBLIC's configuration lookup failure" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"  => "krikri_spec_owned3151",
      "state" => "absent",
      "force" => "true",
    }))
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_owner3151", "state" => "absent"}))
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_owner3151"}))
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"  => "krikri_spec_owned3151",
      "owner" => "krikri_spec_owner3151",
    }))
    soft = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({
      "name"         => "krikri_spec_owner3151",
      "state"        => "absent",
      "fail_on_user" => "false",
    }))
    soft["failed"].as_bool.must_equal(false)
    soft["changed"].as_bool.must_equal(false)
    soft["user_removed"].as_bool.must_equal(false)
    soft["queries"].as_a.map(&.as_s).must_equal(["DROP USER \"krikri_spec_owner3151\""])

    public_result = PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "PUBLIC"}))
    public_result["failed"].as_bool.must_equal(true)
    public_result["msg"].as_s.must_equal("Can't find user PUBLIC in 'pg_roles'")
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"  => "krikri_spec_owned3151",
      "state" => "absent",
      "force" => "true",
    }))
    PluginSpecHelper.run("postgresql_user", POSTGRES_LOGIN.merge({"name" => "krikri_spec_owner3151", "state" => "absent"}))
  end
end

# Issue #3149's live shapes: present/absent/rename/comment/conn_limit/
# owner/encoding/lc/check-mode and dump/restore. Live-verified against
# ansible-core 2.21.6 + community.postgresql 4.2.0 on PostgreSQL 16.
describe "postgresql_db live shapes (issue #3149)" do
  serial!

  it "manages a database's attributes idempotently and reports real command shapes" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149", "state" => "absent", "force" => "true"}))
    created = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"       => "krikri_spec_db3149",
      "template"   => "template0",
      "encoding"   => "UTF8",
      "lc_collate" => "C",
      "lc_ctype"   => "C",
      "owner"      => "postgres",
      "conn_limit" => "5",
      "comment"    => "it's live",
    }))
    created["executed_commands"].as_a.map(&.as_s).must_equal([
      "CREATE DATABASE \"krikri_spec_db3149\" OWNER \"postgres\" TEMPLATE \"template0\" " \
      "ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' CONNECTION LIMIT 5",
      "COMMENT ON DATABASE \"krikri_spec_db3149\" IS 'it''s live'",
    ])
    repeat = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"       => "krikri_spec_db3149",
      "template"   => "template0",
      "encoding"   => "UTF8",
      "lc_collate" => "C",
      "lc_ctype"   => "C",
      "owner"      => "postgres",
      "conn_limit" => "5",
      "comment"    => "it's live",
    }))
    repeat["changed"].as_bool.must_equal(false)
    repeat["executed_commands"].as_a.must_be_empty

    updated = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"       => "krikri_spec_db3149",
      "conn_limit" => "7",
      "comment"    => "",
    }))
    updated["changed"].as_bool.must_equal(true)
    updated["executed_commands"].as_a.map(&.as_s).must_equal([
      "ALTER DATABASE \"krikri_spec_db3149\" CONNECTION LIMIT 7",
      "COMMENT ON DATABASE \"krikri_spec_db3149\" IS ''",
    ])

    check = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"                => "krikri_spec_db3149",
      "conn_limit"          => "9",
      "comment"             => "other",
      "_ansible_check_mode" => "true",
    }))
    check["changed"].as_bool.must_equal(true)
    check["executed_commands"].as_a.must_be_empty

    renamed = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"   => "krikri_spec_db3149",
      "state"  => "rename",
      "target" => "krikri_spec_db3149_renamed",
    }))
    renamed["changed"].as_bool.must_equal(true)
    renamed["executed_commands"].as_a.map(&.as_s).must_equal([
      "ALTER DATABASE \"krikri_spec_db3149\" RENAME TO \"krikri_spec_db3149_renamed\"",
    ])

    dropped = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"  => "krikri_spec_db3149_renamed",
      "state" => "absent",
      "force" => "true",
    }))
    dropped["changed"].as_bool.must_equal(true)
    dropped["executed_commands"].as_a.map(&.as_s).must_equal([
      "DROP DATABASE \"krikri_spec_db3149_renamed\" WITH (FORCE)",
    ])
  end

  it "dumps and restores plain SQL with real pg_dump/psql result shapes" do
    skip "no PostgreSQL server at 127.0.0.1:15432" unless postgres_reachable?
    pg_dump = Process.find_executable("pg_dump")
    psql = Process.find_executable("psql")
    skip "pg_dump/psql not on PATH" unless pg_dump && psql
    dump_path = PluginSpecHelper.tmp_path("krikri_spec_db3149.sql")
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_src", "state" => "absent", "force" => "true"}))
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_dst", "state" => "absent", "force" => "true"}))
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_src"}))
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_dst"}))

    dumped = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"   => "krikri_spec_db3149_src",
      "state"  => "dump",
      "target" => dump_path,
    }))
    dumped["changed"].as_bool.must_equal(true)
    dumped["rc"].as_i.must_equal(0)
    dumped["stdout"]?.must_be_nil
    dumped["stderr"].as_s.must_equal("")
    dumped["msg"].as_s.must_equal("")
    dumped["cmd"].as_s.includes?("> #{dump_path}").must_equal(true)
    dumped["executed_commands"].as_a.map(&.as_s).must_equal([dumped["cmd"].as_s])
    File.exists?(dump_path).must_equal(true)

    restored = PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({
      "name"   => "krikri_spec_db3149_dst",
      "state"  => "restore",
      "target" => dump_path,
    }))
    restored["changed"].as_bool.must_equal(true)
    restored["rc"].as_i.must_equal(0)
    restored["stderr"].as_s.must_equal("")
    restored["cmd"].as_s.includes?("--file=#{dump_path}").must_equal(true)
    restored["executed_commands"].as_a.map(&.as_s).must_equal([restored["cmd"].as_s])

    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_src", "state" => "absent", "force" => "true"}))
    PluginSpecHelper.run("postgresql_db", POSTGRES_LOGIN.merge({"name" => "krikri_spec_db3149_dst", "state" => "absent", "force" => "true"}))
  end
end
