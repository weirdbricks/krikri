require "json"
require "pg"

# Expose the column OID on crystal-pg's result set so the query plugin can
# tell date from timestamp/time (all decoded through the same decoder or
# raw bytes in crystal-pg) and distinguish bytea from unknown arrays.
class PG::ResultSet
  def krikri_column_oid(index : Int32) : Int32
    oid(index)
  end
end

module Krikri
  module PluginHelpers
    # Result-value conversion for community.postgresql.postgresql_query:
    # psycopg2 hands the module Python values and Ansible's JSON encoder
    # renders them (date/time/datetime via isoformat, timedelta via str,
    # memoryview bytea as a list of per-byte text values, numeric as
    # float, arrays as lists). crystal-pg decodes several of those as
    # Time, PG::Numeric, PG::Interval or raw Bytes; this turns them into
    # the same JSON values.
    module PostgresqlQueryTypes
      @@client_encoding = "UTF8"

      # psycopg2 encodes outgoing SQL and decodes returned text using the
      # connection's client_encoding; crystal-pg always uses UTF8 on the
      # wire, so the plugin transcodes the common single-byte LATIN1
      # case itself when postgresql_query's encoding: option asks for it.
      def self.client_encoding=(encoding : String) : Nil
        @@client_encoding = encoding.upcase
      end

      def self.client_encoding : String
        @@client_encoding
      end

      def self.latin1?(encoding : String = @@client_encoding) : Bool
        encoding == "LATIN1" || encoding == "ISO-8859-1" || encoding == "ISO88591"
      end

      def self.decode_client(value : String) : String
        return value unless latin1?
        String.build do |io|
          value.to_slice.each { |byte| io << byte.chr }
        end
      end

      def self.encode_client(value : String) : String
        return value unless latin1?
        memory = IO::Memory.new
        value.each_char do |char|
          codepoint = char.ord
          memory.write_byte((codepoint <= 0xFF ? codepoint : '?'.ord).to_u8)
        end
        String.new(memory.to_slice)
      end

      BYTEA_OID       =   17
      DATE_OID        = 1082
      TIME_OID        = 1083
      TIMESTAMP_OID   = 1114
      TIMESTAMPTZ_OID = 1184
      INTERVAL_OID    = 1186
      NUMERIC_OID     = 1700

      ARRAY_ELEMENT_OIDS = {
        1000 => 16,
        1002 => 18,
        1005 => 21,
        1007 => 23,
        1016 => 20,
        1021 => 700,
        1022 => 701,
        1009 => 25,
        1231 => 1700,
        1115 => 1114,
        1182 => 1082,
        2951 => 2950,
      }

      class UnsupportedValueError < Exception
      end

      RAW_ARRAY_ELEMENT_OIDS = {
        1001 => 17,
        1183 => 1083,
        1185 => 1184,
        1187 => 1186,
         199 => 114,
        3807 => 3802,
        1028 => 26,
        1041 => 869,
      }

      def self.to_json_any(value, oid : Int32, in_array : Bool = false) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
        if element_oid = ARRAY_ELEMENT_OIDS[oid]?
          return from_array(value, element_oid)
        end
        if element_oid = RAW_ARRAY_ELEMENT_OIDS[oid]?
          return parse_binary_array(value, element_oid)
        end

        case value
        when Nil
          JSON::Any.new(nil)
        when Bool
          JSON::Any.new(value)
        when Int, Float
          JSON::Any.new(value)
        when String
          JSON::Any.new(decode_client(value))
        when PG::Numeric
          if in_array
            raise UnsupportedValueError.new("Value of unknown type: <class 'decimal.Decimal'>, #{value}")
          end
          JSON::Any.new(value.to_f)
        when PG::Interval
          if in_array
            raise UnsupportedValueError.new("Value of unknown type: <class 'datetime.timedelta'>, #{python_timedelta_str(value)}")
          end
          JSON::Any.new(python_timedelta_str(value))
        when Time
          JSON::Any.new(format_time_value(value, oid))
        when Bytes
          oid == TIME_OID ? JSON::Any.new(format_pg_time(value)) : bytea_json(value)
        when UUID
          JSON::Any.new(value.to_s)
        when JSON::PullParser
          JSON::Any.new(value)
        when JSON::Any
          value
        when Array
          from_array(value, oid, in_array: true)
        else
          JSON::Any.new(value.to_s)
        end
      end

      private def self.parse_binary_array(value, element_oid : Int32) : JSON::Any
        return JSON::Any.new(value.to_s) unless value.is_a?(Bytes)
        io = IO::Memory.new(value)
        ndim = io.read_bytes(Int32, IO::ByteFormat::BigEndian)
        io.read_bytes(Int32, IO::ByteFormat::BigEndian) # hasnull
        io.read_bytes(Int32, IO::ByteFormat::BigEndian) # declared element oid
        dims = [] of Int32
        ndim.times do
          dims << io.read_bytes(Int32, IO::ByteFormat::BigEndian)
          io.read_bytes(Int32, IO::ByteFormat::BigEndian) # lower bound
        end
        return JSON::Any.new([] of JSON::Any) if ndim == 0
        parse_array_dims(io, dims, element_oid, 0)
      rescue ex
        raise ex if ex.is_a?(UnsupportedValueError)
        JSON::Any.new(value.to_s)
      end

      private def self.parse_array_dims(io : IO::Memory, dims : Array(Int32), element_oid : Int32, level : Int32) : JSON::Any
        count = dims[level]
        items = Array(JSON::Any).new(count)
        count.times do
          if level + 1 < dims.size
            items << parse_array_dims(io, dims, element_oid, level + 1)
          else
            size = io.read_bytes(Int32, IO::ByteFormat::BigEndian)
            if size == -1
              items << JSON::Any.new(nil)
            else
              bytes = Bytes.new(size)
              io.read_fully(bytes)
              items << decode_array_element(bytes, element_oid)
            end
          end
        end
        JSON::Any.new(items)
      end

      private def self.decode_array_element(bytes : Bytes, element_oid : Int32) : JSON::Any # ameba:disable Metrics/CyclomaticComplexity
        io = IO::Memory.new(bytes)
        case element_oid
        when BYTEA_OID
          bytea_json(bytes)
        when TIMESTAMPTZ_OID
          micros = io.read_bytes(Int64, IO::ByteFormat::BigEndian)
          time = Time.utc(2000, 1, 1) + micros.microseconds
          JSON::Any.new(format_tz_datetime(time))
        when TIMESTAMP_OID
          micros = io.read_bytes(Int64, IO::ByteFormat::BigEndian)
          time = Time.utc(2000, 1, 1) + micros.microseconds
          JSON::Any.new(format_naive_datetime(time))
        when DATE_OID
          days = io.read_bytes(Int32, IO::ByteFormat::BigEndian)
          time = Time.utc(2000, 1, 1) + days.days
          JSON::Any.new(time.to_s("%Y-%m-%d"))
        when TIME_OID
          micros = io.read_bytes(Int64, IO::ByteFormat::BigEndian)
          JSON::Any.new(format_time_micros(micros))
        when INTERVAL_OID
          micros = io.read_bytes(Int64, IO::ByteFormat::BigEndian)
          days = io.read_bytes(Int32, IO::ByteFormat::BigEndian)
          months = io.read_bytes(Int32, IO::ByteFormat::BigEndian)
          interval = PG::Interval.new(micros, days, months)
          raise UnsupportedValueError.new(
            "Value of unknown type: <class 'datetime.timedelta'>, #{python_timedelta_str(interval)}")
        when 16
          JSON::Any.new(io.read_byte != 0)
        when 21
          JSON::Any.new(io.read_bytes(Int16, IO::ByteFormat::BigEndian).to_i64)
        when 23
          JSON::Any.new(io.read_bytes(Int32, IO::ByteFormat::BigEndian).to_i64)
        when 20
          JSON::Any.new(io.read_bytes(Int64, IO::ByteFormat::BigEndian))
        when 700
          JSON::Any.new(io.read_bytes(Float32, IO::ByteFormat::BigEndian).to_f64)
        when 701
          JSON::Any.new(io.read_bytes(Float64, IO::ByteFormat::BigEndian))
        when 2950
          JSON::Any.new(UUID.new(bytes).to_s)
        else
          text = decode_client(String.new(bytes))
          JSON::Any.new(text)
        end
      end

      private def self.format_time_micros(micros : Int64) : String
        hours = micros // 3_600_000_000
        rem = micros - hours * 3_600_000_000
        minutes = rem // 60_000_000
        rem -= minutes * 60_000_000
        seconds = rem // 1_000_000
        micro = rem - seconds * 1_000_000
        base = "#{hours.to_s.rjust(2, '0')}:#{minutes.to_s.rjust(2, '0')}:#{seconds.to_s.rjust(2, '0')}"
        micro == 0 ? base : "#{base}.#{micro.to_s.rjust(6, '0')}"
      end

      OID_ARRAY_ELEMENT = {1000 => 16, 1002 => 18, 1005 => 21, 1007 => 23,
                           1016 => 20, 1021 => 700, 1022 => 701, 1009 => 25, 1231 => 1700,
                           1115 => 1114, 1182 => 1082, 2951 => 2950}

      private def self.from_array(value, element_oid : Int32, in_array : Bool = true) : JSON::Any
        return JSON::Any.new(value.to_s) unless value.is_a?(Array)
        JSON::Any.new(value.map { |item| to_json_any(item, element_oid, in_array) })
      end

      private def self.bytea_json(value : Bytes) : JSON::Any
        # psycopg2 adapts bytea as a memoryview whose elements are
        # one-byte bytes objects; Ansible's module result cleanup iterates
        # it as a Sequence and turns each element into text.
        entries = value.to_a.map do |byte|
          JSON::Any.new(String.new(Bytes[byte]))
        end
        JSON::Any.new(entries)
      end

      private def self.format_time_value(value : Time, oid : Int32) : String
        case oid
        when DATE_OID
          value.to_s("%Y-%m-%d")
        when TIMESTAMP_OID
          format_naive_datetime(value)
        else
          format_tz_datetime(value)
        end
      end

      private def self.format_naive_datetime(value : Time) : String
        base = value.to_s("%Y-%m-%dT%H:%M:%S")
        micros = value.nanosecond // 1000
        micros == 0 ? base : "#{base}.#{micros.to_s.rjust(6, '0')}"
      end

      private def self.format_tz_datetime(value : Time) : String
        offset = value.to_s("%:z")
        "#{format_naive_datetime(value)}#{offset}"
      end

      private def self.format_pg_time(bytes : Bytes) : String
        return "" unless bytes.size == 8
        micros = IO::ByteFormat::BigEndian.decode(Int64, bytes)
        format_time_micros(micros)
      end

      # psycopg2 converts an interval to datetime.timedelta with a month
      # counted as 30 days; str(timedelta) is Python's own wording.
      def self.python_timedelta_str(value : PG::Interval) : String
        total_micros = value.months.to_i64 * 30 * 86_400_000_000_i64 +
                       value.days.to_i64 * 86_400_000_000_i64 +
                       value.microseconds
        days, rem = total_micros.divmod(86_400_000_000_i64)
        # Crystal's divmod keeps a positive remainder (Python timedelta's
        # normalized representation), matching str(timedelta).
        seconds, micros = rem.divmod(1_000_000_i64)
        hours, rem_seconds = seconds.divmod(3600_i64)
        minutes, secs = rem_seconds.divmod(60_i64)
        clock = "#{hours}:#{minutes.to_s.rjust(2, '0')}:#{secs.to_s.rjust(2, '0')}"
        clock += ".#{micros.to_s.rjust(6, '0')}" unless micros == 0
        if days == 0
          clock
        else
          "#{days} #{days == 1 ? "day" : "days"}, #{clock}"
        end
      end
    end
  end
end

# crystal-pg rejects any server-reported client_encoding other than UTF8,
# but postgresql_query's `encoding:` option legitimately asks psycopg2 to
# set latin1/other client encodings (the module then returns server text
# decoded in that encoding). Keep tracking ParameterStatus while letting
# the query plugin set the encoding and transcode text itself.
class PQ::Connection
  private def handle_async_frames(frame : PQ::Frame::ParameterStatus)
    @server_parameters[frame.key] = frame.value
    true
  end
end
