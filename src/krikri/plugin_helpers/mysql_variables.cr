require "big"
require "json"

module Krikri
  module PluginHelpers
    # MysqlVariables - pure logic for the mysql_variables plugin: the
    # Ansible module's typedvalue conversion, its ON/OFF boolean
    # normalization, value comparison, the variable-name validation, the
    # SET statement construction (PyMySQL's own literal escaping, since
    # upstream passes the value as a driver parameter) and the
    # `queries` echo (upstream's `"%s" % value`, which is NOT the
    # statement it executes). Split out so this logic is unit-spec-able
    # (execution needs a real MySQL/MariaDB server).
    module MysqlVariables
      # The Ansible module's validation: ^[0-9A-Za-z_.]+$ on the variable
      # name, failing with "invalid variable name \"X\"".
      def self.valid_name?(variable : String) : Bool
        /^[0-9A-Za-z_.]+$/.matches?(variable)
      end

      # Python's int(value) then float(value), returning value unchanged
      # when both reject it (upstream's typedvalue). Python's parsers,
      # not Crystal's #to_i?/#to_f?: int() reads "_"-separated digits
      # ("1_000" -> 1000) and float() reads an overflowing exponent as
      # infinity ("1e400"), where the Crystal methods either return nil
      # or partially parse ("8.4.13" is a string to Python, never 8.4).
      # Values are compared and re-rendered as Python renders them, so an
      # int is unbounded (BigInt).
      def self.typed_value(value : String) : String | BigInt | Float64
        if int = python_int(value)
          return int
        end
        if number = python_float(value)
          return number
        end
        value
      end

      # int(text): optional surrounding whitespace and sign, then decimal
      # digits with single underscores only BETWEEN digits. (Python also
      # accepts non-ASCII decimal digits; those stay strings here, which
      # is the pre-existing shape for every non-ASCII spelling.)
      private DIGITS = "[0-9](?:_?[0-9])*"
      private INT_RE = /\A\s*([+-]?)(#{DIGITS})\s*\z/

      private def self.python_int(value : String) : BigInt?
        match = INT_RE.match(value) || return nil
        digits = BigInt.new(match[2].delete('_'))
        match[1] == "-" ? -digits : digits
      end

      # float(text): Python's grammar - optional whitespace/sign, inf/
      # infinity/nan in any case, or a decimal literal with optional
      # fraction and exponent (underscores between digits). An exponent
      # past Float64's range is infinity (Python's float("1e400")); a
      # zero mantissa stays 0.0.
      private FLOAT_RE = /\A\s*([+-]?)(?:(inf(?:inity)?|nan)|(?:#{DIGITS}(?:\.(?:#{DIGITS})?)?|\.#{DIGITS})(?:[eE]([+-]?)(#{DIGITS}))?)\s*\z/i

      private def self.python_float(value : String) : Float64?
        match = FLOAT_RE.match(value) || return nil
        sign = match[1] == "-" ? -1.0 : 1.0
        if word = match[2]?
          return Float64::NAN if word.downcase == "nan"
          return sign * Float64::INFINITY
        end

        text = value.strip.delete('_')
        if number = text.to_f64?
          return number
        end
        # Float64 cannot hold the exponent: Python returns infinity, and
        # an all-zero mantissa is still zero rather than an overflow.
        mantissa = text.split(/[eE]/, 2).first.lstrip("+-")
        digits = mantissa.delete('.')
        return sign * 0.0 if digits.each_char.all? { |char| char == '0' }
        sign * Float64::INFINITY
      end

      # Converts 0/1/on/off to ON/OFF (upstream's
      # convert_bool_setting_value_wanted). Python's `in ('on', 1)` /
      # `in ('off', 0)` membership is case-SENSITIVE and numeric-aware:
      # "On" is left alone (the module then issues a SET of 'On'), while
      # the float 1.0 equals 1 and converts. The old downcasing turned
      # "On" into "ON" and missed 1.0, so a no-op task diverged and a
      # real change was skipped.
      def self.convert_bool(value : String | BigInt | Float64) : String | BigInt | Float64
        case value
        when String
          value == "on" ? "ON" : value == "off" ? "OFF" : value
        else
          if number_equals?(value, 1)
            "ON"
          elsif number_equals?(value, 0)
            "OFF"
          else
            value
          end
        end
      end

      # Python's == on typedvalue results. A string never equals a number
      # (Python 3), so text typedvalue could not convert (a server value
      # like "8.4.13", a value like "0x10") compares by text; numbers
      # compare by exact value, which the old Float64 round-trip broke
      # ("9007199254740993" == ...992) and crashed on any non-numeric
      # server value ("Invalid Float64: \"ON\"").
      def self.values_equal?(wanted : String | BigInt | Float64, actual : String | BigInt | Float64) : Bool
        case wanted
        when String
          actual.is_a?(String) && wanted == actual
        else
          case actual
          when String
            false
          else
            numbers_equal?(wanted, actual)
          end
        end
      end

      private def self.number_equals?(value : String | BigInt | Float64, wanted : Int32) : Bool
        case value
        when BigInt
          value == wanted
        when Float64
          value == wanted
        else
          false
        end
      end

      private def self.numbers_equal?(left : BigInt | Float64, right : BigInt | Float64) : Bool
        if left.is_a?(BigInt) && right.is_a?(BigInt)
          left == right
        elsif left.is_a?(Float64) && right.is_a?(Float64)
          left == right
        else
          int, float = left.is_a?(BigInt) ? {left, right.as(Float64)} : {right.as(BigInt), left.as(Float64)}
          # Python: int == inf/-inf/nan is always False, and only an
          # integral float can equal an int; BigFloat keeps the integer
          # exact where a Float64 round-trip would round.
          return false if float.infinite? || float.nan?
          return false unless float == float.trunc
          BigFloat.new(int) == BigFloat.new(float)
        end
      end

      # Python's str() of a typed value - what the module's
      # "prev_value=%s" and its queries echo carry.
      def self.python_str(value : String | BigInt | Float64) : String
        case value
        when Float64
          return "nan" if value.nan?
          return "inf" if value == Float64::INFINITY
          return "-inf" if value == -Float64::INFINITY
          text = value.to_s
          # Crystal spells exponents "1.0e+20"; Python drops the
          # redundant ".0" and pads the exponent to two digits.
          if match = /(\A-?\d+(?:\.\d+)?)e([+-])(\d+)\z/.match(text)
            mantissa = match[1].ends_with?(".0") ? match[1][0...-2] : match[1]
            return "#{mantissa}e#{match[2]}#{match[3].rjust(2, '0')}"
          end
          text
        else
          value.to_s
        end
      end

      # PyMySQL's escape of one driver parameter (escape_int/escape_float/
      # escape_str). Upstream passes `value_wanted` to cursor.execute, so
      # the SQL the server sees quotes every string - including ON/OFF -
      # and escapes backslashes, which MySQL's own string-literal parser
      # would otherwise consume (a stored `a\\b` became `a\b`). Floats
      # take PyMySQL's "e0" suffix; non-finite floats are rejected by the
      # driver before the statement runs (see non_finite_error).
      def self.sql_literal(value : String | BigInt | Float64) : String
        case value
        when String
          "'#{escape_string(value)}'"
        when Float64
          text = value.to_s
          text.includes?('e') ? text : "#{text}e0"
        else
          value.to_s
        end
      end

      private def self.escape_string(value : String) : String
        String.build do |escaped|
          value.each_char do |char|
            case char
            when '\0'     then escaped << "\\0"
            when '\n'     then escaped << "\\n"
            when '\r'     then escaped << "\\r"
            when '\\'     then escaped << "\\\\"
            when '\''     then escaped << "\\'"
            when '"'      then escaped << "\\\""
            when '\u001A' then escaped << "\\Z"
            else               escaped << char
            end
          end
        end
      end

      # PyMySQL's escape_float raises ProgrammingError for these three
      # before any statement is sent; mysql_variables catches it in
      # setvariable and fails with str(e) verbatim (live-verified on
      # MySQL 8.4: value "1e400" -> "inf can not be used with MySQL").
      def self.non_finite_error(value : String | BigInt | Float64) : String?
        return nil unless value.is_a?(Float64)
        return nil unless value.nan? || value.infinite?
        "#{python_str(value)} can not be used with MySQL"
      end

      private def self.keyword(mode : String) : String
        mode == "persist" ? "PERSIST" : mode == "persist_only" ? "PERSIST_ONLY" : "GLOBAL"
      end

      # SET statement construction: SET GLOBAL/PERSIST/PERSIST_ONLY
      # `variable` = <PyMySQL-escaped literal>.
      def self.set_statement(variable : String, value : String | BigInt | Float64, mode : String) : String
        "SET #{keyword(mode)} `#{variable}` = #{sql_literal(value)}"
      end

      # The `queries` entry upstream appends: its query prefix formatted
      # with "%s" % value, i.e. Python's str(value) with NO SQL quoting -
      # a string value appears bare ("SET GLOBAL `sql_mode` =
      # ANSI_QUOTES"), unlike the parameterized statement it sent.
      def self.executed_query(variable : String, value : String | BigInt | Float64, mode : String) : String
        "SET #{keyword(mode)} `#{variable}` = #{python_str(value)}"
      end
    end
  end
end
