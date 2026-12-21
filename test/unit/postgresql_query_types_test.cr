require "../minitest_helper"
require "json"
require "../../src/krikri/plugin_helpers/postgresql_query_types"

PG_QUERY_TYPES = Krikri::PluginHelpers::PostgresqlQueryTypes

describe Krikri::PluginHelpers::PostgresqlQueryTypes do
  it "formats intervals like Python str(timedelta)" do
    PG_QUERY_TYPES.python_timedelta_str(PG::Interval.new(7_200_000_000_i64, 1, 0)).must_equal("1 day, 2:00:00")
    PG_QUERY_TYPES.python_timedelta_str(PG::Interval.new(0_i64, 0, 1)).must_equal("30 days, 0:00:00")
    PG_QUERY_TYPES.python_timedelta_str(PG::Interval.new(-7_200_000_000_i64, -1, 0)).must_equal("-2 days, 22:00:00")
  end

  it "formats date/timestamp/timestamptz like Python isoformat" do
    time = Time.utc(2024, 1, 2, 3, 4, 5)
    PG_QUERY_TYPES.to_json_any(time, 1082).as_s.must_equal("2024-01-02")
    PG_QUERY_TYPES.to_json_any(time, 1114).as_s.must_equal("2024-01-02T03:04:05")
    PG_QUERY_TYPES.to_json_any(time, 1184).as_s.must_equal("2024-01-02T03:04:05+00:00")
  end

  it "renders bytea as Ansible's per-byte text list" do
    PG_QUERY_TYPES.to_json_any(Bytes[0x68, 0x69], 17).to_json.must_equal(%(["h","i"]))
  end

  it "raises real's unknown-type crash message for a numeric array element" do
    numeric = PG::Numeric.new(2_i16, 0_i16, 0_i16, 1_i16, [1_i16, 5000_i16])
    ex = assert_raises(Krikri::PluginHelpers::PostgresqlQueryTypes::UnsupportedValueError) do
      PG_QUERY_TYPES.to_json_any([numeric], 1231)
    end
    ex.message.must_equal("Value of unknown type: <class 'decimal.Decimal'>, 1.5")
  end

  it "decodes binary interval arrays into real's timedelta unknown-type crash" do
    io = IO::Memory.new
    io.write_bytes(1_i32, IO::ByteFormat::BigEndian)              # ndim
    io.write_bytes(0_i32, IO::ByteFormat::BigEndian)              # hasnull
    io.write_bytes(1186_i32, IO::ByteFormat::BigEndian)           # element oid
    io.write_bytes(1_i32, IO::ByteFormat::BigEndian)              # dim
    io.write_bytes(1_i32, IO::ByteFormat::BigEndian)              # lower bound
    io.write_bytes(16_i32, IO::ByteFormat::BigEndian)             # element length
    io.write_bytes(86_400_000_000_i64, IO::ByteFormat::BigEndian) # micros
    io.write_bytes(0_i32, IO::ByteFormat::BigEndian)              # days
    io.write_bytes(0_i32, IO::ByteFormat::BigEndian)              # months
    ex = assert_raises(Krikri::PluginHelpers::PostgresqlQueryTypes::UnsupportedValueError) do
      PG_QUERY_TYPES.to_json_any(io.to_slice, 1187)
    end
    ex.message.must_equal("Value of unknown type: <class 'datetime.timedelta'>, 1 day, 0:00:00")
  end

  it "transcodes LATIN1 client text for the encoding option" do
    PG_QUERY_TYPES.client_encoding = "LATIN1"
    begin
      encoded = PG_QUERY_TYPES.encode_client("café")
      encoded.to_slice.must_equal(Bytes[0x63, 0x61, 0x66, 0xE9])
      PG_QUERY_TYPES.decode_client(encoded).must_equal("café")
    ensure
      PG_QUERY_TYPES.client_encoding = "UTF8"
    end
  end
end
