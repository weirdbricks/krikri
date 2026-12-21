require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/postgresql_input_check"

PG_INPUT_CHECK = Krikri::PluginHelpers::PostgresqlInputCheck

describe Krikri::PluginHelpers::PostgresqlInputCheck do
  it "matches the collection's three dangerous-input patterns" do
    PG_INPUT_CHECK.dangerous?("x'; DROP TABLE y; --").must_equal(true)
    PG_INPUT_CHECK.dangerous?("a' UNION SELECT 1").must_equal(true)
    PG_INPUT_CHECK.dangerous?("r; DROP TABLE x").must_equal(true)
    PG_INPUT_CHECK.dangerous?("safe_identifier").must_equal(false)
    PG_INPUT_CHECK.dangerous?("").must_equal(false)
  end

  it "collects list/dict members in Python's check_input order" do
    value = JSON.parse(%({"bad'; DROP TABLE x":"v' UNION SELECT 1"}))
    error = Krikri::PluginHelpers::PostgresqlInputCheck.error([value])
    error.must_equal("Passed input 'bad'; DROP TABLE x, v' UNION SELECT 1' is potentially dangerous")
  end

  it "keeps duplicate argument occurrences like the module's repeated comment slot" do
    comment = JSON::Any.new("a' UNION SELECT 1")
    error = Krikri::PluginHelpers::PostgresqlInputCheck.error([comment, JSON::Any.new(nil), comment])
    error.must_equal("Passed input 'a' UNION SELECT 1, a' UNION SELECT 1' is potentially dangerous")
  end

  it "skips booleans and nulls and stringifies other scalars" do
    values = [JSON::Any.new(nil), JSON::Any.new(true), JSON::Any.new(5_i64)]
    Krikri::PluginHelpers::PostgresqlInputCheck.error(values).must_equal(nil)
  end
end
