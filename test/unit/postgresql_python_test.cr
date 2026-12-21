require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/postgresql_python"

PG_PYTHON = Krikri::PluginHelpers::PostgresqlPython

describe Krikri::PluginHelpers::PostgresqlPython do
  it "renders Python repr for scalars, lists and dicts" do
    repr = Krikri::PluginHelpers::PostgresqlPython.repr(JSON.parse(%({"a":[1,true,null,"x'y"]})))
    repr.must_equal(%({'a': [1, True, None, "x'y"]}))
  end

  it "converts list args to PostgreSQL array strings" do
    value = JSON.parse("[1, 2, 3]")
    Krikri::PluginHelpers::PostgresqlPython.list_to_pg_array(value).must_equal("{1, 2, 3}")
  end

  it "renders psycopg2 SQL literals" do
    PG_PYTHON.sql_literal(JSON::Any.new("o'brien")).must_equal("'o''brien'")
    PG_PYTHON.sql_literal(JSON::Any.new(nil)).must_equal("NULL")
    PG_PYTHON.sql_literal(JSON::Any.new(true)).must_equal("true")
    PG_PYTHON.sql_literal(JSON.parse("[1, 2]")).must_equal("'{1, 2}'")
  end

  it "matches Python shlex.quote for safe and unsafe words" do
    PG_PYTHON.shlex_quote("audit_seed").must_equal("audit_seed")
    PG_PYTHON.shlex_quote("/tmp/a b.sql").must_equal("'/tmp/a b.sql'")
    PG_PYTHON.shlex_quote("a'b").must_equal(%q('a'"'"'b'))
  end
end
