require "big"
require "json"
require "../param_sentinels"

module Krikri
  module PluginHelpers
    # MysqlInfoConvert - the value conversions mysql_info.py's collectors
    # apply to what its DictCursor returned (its own __convert), plus the
    # renderings Ansible's JSON encoder gives the driver types that
    # conversion leaves alone (datetime/date). Split out of the plugin so
    # the logic can be unit-spec'd without a live server.
    #
    # The plugin reads the same wire values PyMySQL hands real - NULL as
    # None, a DATETIME as a datetime, a DECIMAL as Decimal - so the input
    # here is the JSON form of that typed value, not the column's text.
    # A text-only view erases exactly the distinctions real's __convert
    # branches on (see #2564).
    module MysqlInfoConvert
      # Python's int(text) grammar: optional surrounding whitespace and
      # sign, then decimal digits with single underscores only BETWEEN
      # digits. Python's int() (unlike decimal.Decimal) rejects a fraction
      # and an exponent, and is unbounded - an unsigned BIGINT like
      # MySQL's 18446744073709551615 is still an int there.
      private DIGITS = "[0-9](?:_?[0-9])*"
      private INT_RE = /\A\s*([+-]?)(#{DIGITS})\s*\z/

      # The decimal digits Python's int(text) would produce (sign
      # included), or nil when int() raises ValueError.
      def self.python_int_digits(text : String) : String?
        match = INT_RE.match(text) || return nil
        digits = match[2].delete('_')
        match[1] == "-" ? "-#{digits}" : digits
      end

      # A Python int as the JSON number the wire carries: an Int64 while it
      # fits, otherwise a BIGINT_SENTINEL_PREFIX-marked string that
      # BasePlugin's wire rewrite turns back into bare digits (JSON::Any
      # cannot hold anything wider).
      def self.int_json(digits : String) : JSON::Any
        if value = digits.to_i64?
          JSON::Any.new(value)
        else
          JSON::Any.new(Krikri.plugin_bigint_sentinel(digits))
        end
      end

      # mysql_info.py's __convert(val):
      #
      #   if isinstance(val, Decimal): val = float(val)
      #   else: val = int(val)
      #
      # with ValueError/TypeError leaving the value untouched. A None
      # stays None (int(None) raises TypeError), a Decimal stays the float
      # it was turned into, and a str becomes an int only when Python's
      # int() accepts it - "0.0" and "8.4.13" stay strings.
      #
      # A float value is left alone: the plugin's typed-row reader has
      # already applied this method's two float branches by column type
      # (DECIMAL keeps the float Python's float(val) makes it, FLOAT/DOUBLE
      # are int()-truncated like real).
      def self.convert(value : JSON::Any) : JSON::Any
        case raw = value.raw
        when Nil
          value
        when String
          digits = python_int_digits(raw)
          digits ? int_json(digits) : value
        else
          value
        end
      end

      # The `int(db_data.get(key, 0) or 0)` __get_databases applies to its
      # SUM/COUNT columns: a NULL (a database the grouped query never
      # returned), an integral type, a Decimal (SUM) and a numeric string
      # all become a plain int.
      def self.sql_int(value : JSON::Any?) : Int64
        case raw = value.try(&.raw)
        when Nil     then 0_i64
        when Int64   then raw
        when Float64 then raw.to_i64
        when String
          digits = python_int_digits(raw)
          digits ? (digits.to_i64? || 0_i64) : 0_i64
        else 0_i64
        end
      end

      # Python's datetime.isoformat()/date.isoformat(), which Ansible's
      # JSON encoder writes for a driver datetime/date. A TIMESTAMP or
      # DATETIME carries a `T` separator and microseconds only when they
      # are non-zero; a DATE has no time part at all.
      def self.iso_time(time : Time, mysql_type_code : UInt8) : String
        return time.to_s("%Y-%m-%d") if mysql_type_code == DATE_TYPE_CODE

        base = time.to_s("%Y-%m-%dT%H:%M:%S")
        microsecond = time.nanosecond // 1000
        microsecond == 0 ? base : "#{base}.#{microsecond.to_s.rjust(6, '0')}"
      end

      # MySQL's protocol type code for DATE (a DATETIME/TIMESTAMP shares
      # the timed branch above).
      private DATE_TYPE_CODE = 0x0au8

      # Python's str() of the dict/list value check_type_str would produce
      # for a non-string `filter:` element (its membership test operates on
      # the converted text). Only the warning text ever shows it.
      def self.python_repr(value : JSON::Any) : String
        case raw = value.raw
        when Nil     then "None"
        when Bool    then raw ? "True" : "False"
        when Int64   then raw.to_s
        when Float64 then MysqlInfoConvert.python_float_text(raw)
        when String  then "'#{raw.gsub('\\', "\\\\").gsub('\'', "\\'")}'"
        when Array   then "[#{raw.map { |item| python_repr(item) }.join(", ")}]"
        when Hash
          pairs = raw.map { |key, item| "#{python_repr(JSON::Any.new(key))}: #{python_repr(item)}" }
          "{#{pairs.join(", ")}}"
        else raw.to_s
        end
      end

      # Python's float str(): Crystal spells exponents "1.0e+20" where
      # Python drops the redundant ".0" and pads the exponent to two
      # digits.
      def self.python_float_text(value : Float64) : String
        return "nan" if value.nan?
        return "inf" if value == Float64::INFINITY
        return "-inf" if value == -Float64::INFINITY

        text = value.to_s
        if match = /(\A-?\d+(?:\.\d+)?)e([+-])(\d+)\z/.match(text)
          mantissa = match[1].ends_with?(".0") ? match[1][0...-2] : match[1]
          return "#{mantissa}e#{match[2]}#{match[3].rjust(2, '0')}"
        end
        text
      end
    end
  end
end
