require "../minitest_helper"
require "../../src/krikri/plugin_helpers/mysql_variables"

# Unit-tests the mysql_variables logic against real ansible.mysql's own
# mysql_variables (typedvalue, convert_bool_setting_value_wanted, the
# variable-name validation, setvariable's driver-parameter escaping and
# its `queries` echo). Execution talks to a real MySQL/MariaDB server -
# the value-handling and SET-statement shapes don't.
#
# The reference values are that module's typedvalue()/
# convert_bool_setting_value_wanted() run under CPython 3.13, from the
# ansible.mysql 5.2.0 release ansible-core 2.21.6 resolves
# community.mysql.mysql_variables to.
describe Krikri::PluginHelpers::MysqlVariables do
  describe ".valid_name?" do
    it "accepts ordinary variable names with dots" do
      ["datadir", "sync_binlog", "innodb_fast_shutdown", "my.var_1"].each do |name|
        Krikri::PluginHelpers::MysqlVariables.valid_name?(name).must_equal(true)
      end
    end

    it "rejects injection-shaped names like the Ansible module" do
      ["a; DROP TABLE x", "var name", "var'"].each do |name|
        Krikri::PluginHelpers::MysqlVariables.valid_name?(name).must_equal(false)
      end
    end
  end

  describe ".typed_value" do
    it "converts numeric strings to numbers" do
      Krikri::PluginHelpers::MysqlVariables.typed_value("3").must_equal(BigInt.new(3))
      Krikri::PluginHelpers::MysqlVariables.typed_value("3.0").must_equal(3.0)
      Krikri::PluginHelpers::MysqlVariables.typed_value(" 600 ").must_equal(BigInt.new(600))
    end

    it "follows Python's int() underscore rules" do
      # int("1_000") == 1000; int("1__0"), int("_1") and int("1_") raise.
      Krikri::PluginHelpers::MysqlVariables.typed_value("1_000").must_equal(BigInt.new(1000))
      Krikri::PluginHelpers::MysqlVariables.typed_value("3_0").must_equal(BigInt.new(30))
      ["1__0", "_1", "1_"].each do |text|
        Krikri::PluginHelpers::MysqlVariables.typed_value(text).must_equal(text)
      end
    end

    it "follows Python's float() grammar" do
      # float("1_0.5") == 10.5, float("1e400") == inf, float("0e999") == 0.0.
      Krikri::PluginHelpers::MysqlVariables.typed_value("1_0.5").must_equal(10.5)
      Krikri::PluginHelpers::MysqlVariables.typed_value("1e400").must_equal(Float64::INFINITY)
      Krikri::PluginHelpers::MysqlVariables.typed_value("0e999").must_equal(0.0)
      Krikri::PluginHelpers::MysqlVariables.typed_value("nan").as(Float64).nan?.must_equal(true)
    end

    it "keeps text Python would reject as a string, without partial parsing" do
      # Crystal's #to_f64? reads "8.4.13" as 8.4; Python's float() rejects it.
      ["/var/lib/mysql", "8.4.13", "12abc", "0x10", "1,000", "--3", "", "."].each do |text|
        Krikri::PluginHelpers::MysqlVariables.typed_value(text).must_equal(text)
      end
    end
  end

  describe ".convert_bool" do
    it "maps the exact lowercase spellings and the numbers 1/0" do
      typecast = ->(text : String) { Krikri::PluginHelpers::MysqlVariables.typed_value(text) }
      Krikri::PluginHelpers::MysqlVariables.convert_bool(typecast.call("1")).must_equal("ON")
      Krikri::PluginHelpers::MysqlVariables.convert_bool(typecast.call("on")).must_equal("ON")
      Krikri::PluginHelpers::MysqlVariables.convert_bool(typecast.call("0")).must_equal("OFF")
      Krikri::PluginHelpers::MysqlVariables.convert_bool(typecast.call("off")).must_equal("OFF")
    end

    it "treats 1.0/0.0 as 1/0 like Python's membership test" do
      Krikri::PluginHelpers::MysqlVariables.convert_bool(1.0).must_equal("ON")
      Krikri::PluginHelpers::MysqlVariables.convert_bool(0.0).must_equal("OFF")
    end

    it "leaves other spellings alone, case included" do
      # `'On' in ('on', 1)` is False in Python: the module issues a SET.
      Krikri::PluginHelpers::MysqlVariables.convert_bool("On").must_equal("On")
      Krikri::PluginHelpers::MysqlVariables.convert_bool("oN").must_equal("oN")
      Krikri::PluginHelpers::MysqlVariables.convert_bool("/var/lib/mysql").must_equal("/var/lib/mysql")
      Krikri::PluginHelpers::MysqlVariables.convert_bool(BigInt.new(2)).must_equal(BigInt.new(2))
    end
  end

  describe ".values_equal?" do
    it "compares numbers Python-style across int and float" do
      typecast = ->(text : String) { Krikri::PluginHelpers::MysqlVariables.typed_value(text) }
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("1"), typecast.call("1.0")).must_equal(true)
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("10"), typecast.call("10.000000")).must_equal(true)
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("1"), typecast.call("0")).must_equal(false)
    end

    it "never equates a string with a number" do
      typecast = ->(text : String) { Krikri::PluginHelpers::MysqlVariables.typed_value(text) }
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("ON"), typecast.call("1")).must_equal(false)
      # typedvalue leaves "0x10" a string (Python's int()/float() reject it),
      # so it never equals the integer 16.
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("0x10"), typecast.call("16")).must_equal(false)
      Krikri::PluginHelpers::MysqlVariables.values_equal?(typecast.call("ON"), typecast.call("ON")).must_equal(true)
    end

    it "compares big integers exactly instead of through Float64" do
      # Python: 9007199254740993 != 9007199254740992.0
      typecast = ->(text : String) { Krikri::PluginHelpers::MysqlVariables.typed_value(text) }
      Krikri::PluginHelpers::MysqlVariables.values_equal?(
        typecast.call("9007199254740993"), typecast.call("9007199254740992")).must_equal(false)
    end

    it "compares plain strings exactly" do
      Krikri::PluginHelpers::MysqlVariables.values_equal?("/var/lib/mysql", "/var/lib/mysql").must_equal(true)
      Krikri::PluginHelpers::MysqlVariables.values_equal?("/var/lib/mysql", "/var/lib/other").must_equal(false)
      Krikri::PluginHelpers::MysqlVariables.values_equal?("ON", "OFF").must_equal(false)
    end
  end

  describe ".set_statement" do
    it "builds a backtick-quoted SET GLOBAL" do
      Krikri::PluginHelpers::MysqlVariables.set_statement("read_only", BigInt.new(1), "global")
        .must_equal("SET GLOBAL `read_only` = 1")
    end

    it "quotes every string the way PyMySQL's driver parameter escaping does" do
      Krikri::PluginHelpers::MysqlVariables.set_statement("log_slow_replica_statements", "ON", "global")
        .must_equal("SET GLOBAL `log_slow_replica_statements` = 'ON'")
      Krikri::PluginHelpers::MysqlVariables.set_statement("datadir", "/var/lib/mysql", "global")
        .must_equal("SET GLOBAL `datadir` = '/var/lib/mysql'")
    end

    it "escapes quotes and backslashes like PyMySQL, not with doubled quotes" do
      # MySQL's own parser consumes backslash escapes, so a raw `a\b` would
      # store `a<backspace>`; PyMySQL doubles the backslash first.
      Krikri::PluginHelpers::MysqlVariables.set_statement("some_var", "o'brien", "global")
        .must_equal("SET GLOBAL `some_var` = 'o\\'brien'")
      Krikri::PluginHelpers::MysqlVariables.set_statement("some_var", "a\\b", "global")
        .must_equal("SET GLOBAL `some_var` = 'a\\\\b'")
      Krikri::PluginHelpers::MysqlVariables.set_statement("some_var", "a\nb", "global")
        .must_equal("SET GLOBAL `some_var` = 'a\\nb'")
    end

    it "sends floats with PyMySQL's e0 suffix" do
      Krikri::PluginHelpers::MysqlVariables.set_statement("long_query_time", 3.0, "global")
        .must_equal("SET GLOBAL `long_query_time` = 3.0e0")
    end

    it "uses PERSIST / PERSIST_ONLY keywords for those modes" do
      Krikri::PluginHelpers::MysqlVariables.set_statement("read_only", BigInt.new(1), "persist")
        .must_equal("SET PERSIST `read_only` = 1")
      Krikri::PluginHelpers::MysqlVariables.set_statement("read_only", BigInt.new(1), "persist_only")
        .must_equal("SET PERSIST_ONLY `read_only` = 1")
    end
  end

  describe ".executed_query" do
    it "echoes the raw value with Python's %s formatting, unquoted" do
      # mysql_variables' executed_queries.append(query + "%s" % value): the
      # statement it *sends* is parameterized, but the echo is not quoted.
      Krikri::PluginHelpers::MysqlVariables.executed_query("sql_mode", "ANSI_QUOTES", "global")
        .must_equal("SET GLOBAL `sql_mode` = ANSI_QUOTES")
      Krikri::PluginHelpers::MysqlVariables.executed_query("max_connections", BigInt.new(1000), "persist")
        .must_equal("SET PERSIST `max_connections` = 1000")
      Krikri::PluginHelpers::MysqlVariables.executed_query("long_query_time", 3.0, "persist_only")
        .must_equal("SET PERSIST_ONLY `long_query_time` = 3.0")
    end
  end

  describe ".non_finite_error" do
    it "reproduces PyMySQL's escape_float rejection text" do
      Krikri::PluginHelpers::MysqlVariables.non_finite_error(Krikri::PluginHelpers::MysqlVariables.typed_value("1e400"))
        .must_equal("inf can not be used with MySQL")
      Krikri::PluginHelpers::MysqlVariables.non_finite_error(Krikri::PluginHelpers::MysqlVariables.typed_value("nan"))
        .must_equal("nan can not be used with MySQL")
      Krikri::PluginHelpers::MysqlVariables.non_finite_error(Krikri::PluginHelpers::MysqlVariables.typed_value("5"))
        .must_be_nil
    end
  end

  describe ".python_str" do
    it "renders floats and ints like Python's str()" do
      Krikri::PluginHelpers::MysqlVariables.python_str(BigInt.new(0)).must_equal("0")
      Krikri::PluginHelpers::MysqlVariables.python_str(10.0).must_equal("10.0")
      Krikri::PluginHelpers::MysqlVariables.python_str(-1.5).must_equal("-1.5")
    end
  end
end
