require "../minitest_helper"
require "../../src/krikri/plugin_helpers/mysql_info_convert"

# Pins plugins/mysql_info.cr's value conversions to the shapes real
# community.mysql/ansible.mysql mysql_info produces (issue #2564):
# mysql_info.py's __convert (Python int() over the driver's typed values),
# the JSON forms Ansible's encoder gives a datetime and a too-wide int, and
# the int() __get_databases applies to its aggregates. All live-verified
# against ansible-core 2.21.6 + ansible.mysql 5.2.0 on MySQL 8.4 and
# MariaDB 11.
private CONVERT = Krikri::PluginHelpers::MysqlInfoConvert

describe "mysql_info Python int() conversion" do
  it "reads Python's int() grammar, not Crystal's #to_i?" do
    CONVERT.python_int_digits("0").must_equal("0")
    CONVERT.python_int_digits("18446744073709551615").must_equal("18446744073709551615")
    CONVERT.python_int_digits("-42").must_equal("-42")
    CONVERT.python_int_digits("+7").must_equal("7")
    CONVERT.python_int_digits(" 12 ").must_equal("12")
    # int() accepts single underscores BETWEEN digits only.
    CONVERT.python_int_digits("1_000").must_equal("1000")
    CONVERT.python_int_digits("_1").must_be_nil
    CONVERT.python_int_digits("1_").must_be_nil
    CONVERT.python_int_digits("1__0").must_be_nil
    # int() rejects fractions and exponents - "0.0" stays a string in the
    # result's settings (observed live for MariaDB variables).
    CONVERT.python_int_digits("0.0").must_be_nil
    CONVERT.python_int_digits("1e3").must_be_nil
    CONVERT.python_int_digits("0x10").must_be_nil
    CONVERT.python_int_digits("").must_be_nil
    CONVERT.python_int_digits("   ").must_be_nil
  end

  it "renders an int as a JSON number, or as the bigint wire marker past Int64" do
    CONVERT.int_json("42").as_i64.must_equal(42_i64)
    # MySQL's unsigned BIGINT columns and max_join_size go past Int64; real
    # prints them as bare digits, which the marker reproduces on the wire.
    digits = CONVERT.int_json("18446744073709551615").as_s
    Krikri.bigint_digits(digits).must_equal("18446744073709551615")
  end

  it "converts a value exactly like mysql_info.py's __convert" do
    CONVERT.convert(JSON::Any.new(nil)).raw.must_be_nil
    CONVERT.convert(JSON::Any.new("123")).as_i64.must_equal(123_i64)
    CONVERT.convert(JSON::Any.new("-5")).as_i64.must_equal(-5_i64)
    CONVERT.convert(JSON::Any.new(" 7 ")).as_i64.must_equal(7_i64)
    CONVERT.convert(JSON::Any.new("1_000")).as_i64.must_equal(1000_i64)
    # A value int() cannot read stays the string it was.
    CONVERT.convert(JSON::Any.new("0.0")).as_s.must_equal("0.0")
    CONVERT.convert(JSON::Any.new("8.4.13")).as_s.must_equal("8.4.13")
    # A Decimal arrives as the JSON float real's float() makes it.
    CONVERT.convert(JSON::Any.new(0.5)).as_f.must_equal(0.5)
    Krikri.bigint_digits(CONVERT.convert(JSON::Any.new("18446744073709551615")).as_s)
      .must_equal("18446744073709551615")
  end

  it "truncates __get_databases' aggregates with int()" do
    CONVERT.sql_int(nil).must_equal(0_i64)
    CONVERT.sql_int(JSON::Any.new(31_i64)).must_equal(31_i64)
    # SUM(data_length + index_length) is a DECIMAL: real int()s it.
    CONVERT.sql_int(JSON::Any.new(656593.9)).must_equal(656593_i64)
    CONVERT.sql_int(JSON::Any.new("42")).must_equal(42_i64)
    CONVERT.sql_int(JSON::Any.new("")).must_equal(0_i64)
  end
end

describe "mysql_info datetime rendering" do
  it "renders a DATE as date.isoformat() and a DATETIME as datetime.isoformat()" do
    time = Time.utc(2026, 12, 13, 3, 49, 12)
    # A DATE column: no time part at all.
    CONVERT.iso_time(time, 0x0au8).must_equal("2026-12-13")
    # TIMESTAMP (0x07) and DATETIME (0x0c): a "T" separator, microseconds
    # only when non-zero (mysql.user.password_last_changed live-verified).
    CONVERT.iso_time(time, 0x07u8).must_equal("2026-12-13T03:49:12")
    CONVERT.iso_time(time, 0x0cu8).must_equal("2026-12-13T03:49:12")
    CONVERT.iso_time(Time.utc(2026, 12, 13, 3, 49, 12, nanosecond: 123456000), 0x0cu8)
      .must_equal("2026-12-13T03:49:12.123456")
  end
end

describe "mysql_info Python text renderings" do
  it "renders Python str() of filter members" do
    CONVERT.python_repr(JSON.parse(%(["a", 1]))).must_equal("['a', 1]")
    CONVERT.python_repr(JSON.parse(%({"a": "b"}))).must_equal("{'a': 'b'}")
    CONVERT.python_repr(JSON::Any.new(true)).must_equal("True")
    CONVERT.python_repr(JSON::Any.new(nil)).must_equal("None")
    CONVERT.python_repr(JSON::Any.new("it's")).must_equal("'it\\'s'")
  end

  it "renders a float the way Python does, exponents included" do
    CONVERT.python_float_text(0.5).must_equal("0.5")
    CONVERT.python_float_text(0.0).must_equal("0.0")
    CONVERT.python_float_text(1e20).must_equal("1e+20")
    CONVERT.python_float_text(1234567890123456.7).must_equal("1234567890123456.8")
    CONVERT.python_float_text(Float64::INFINITY).must_equal("inf")
  end
end
