# A small GVariant textual parser/comparator matching what
# community.general.dconf's variants_are_equal() does through
# gi.repository.GLib: parse the canonical text dconf read printed (with
# its type inferred or annotated), then parse the user's value AS that
# type, and compare the two values. Any parse failure falls back to plain
# string equality, exactly like the module's `except GError` branch.
#
# Only the textual grammar dconf values can carry is modelled: basic
# scalars, strings/byte strings with the C-style escapes GVariant
# accepts, arrays, tuples, dict entries, variants, maybe types, and type
# annotations (@t / basic-type keywords). That is enough to keep
# idempotency checks (`value: 0`, `[1,2]`, `1.50`, `"hi"`, `\u00e9`,
# `@as []`) identical to GLib's own parser.
module Krikri
  module PluginHelpers
    module GVariant
      extend self

      class Type
        enum Form
          Basic
          Array
          Tuple
          Dict
          Maybe
        end

        enum Basic
          Bool
          Byte
          Int16
          UInt16
          Int32
          UInt32
          Int64
          UInt64
          Handle
          Double
          String
          ObjectPath
          Signature
          Variant
        end

        getter form : Form
        getter basic : Basic
        getter element : Type?
        getter members : Array(Type)
        getter key_type : Type?
        getter value_type : Type?

        def initialize(@form : Form, @basic : Basic = Basic::Int32)
          @element = nil
          @members = [] of Type
          @key_type = nil
          @value_type = nil
        end

        def self.basic(kind : Basic) : Type
          Type.new(Form::Basic, kind)
        end

        def self.array(element : Type) : Type
          type = Type.new(Form::Array)
          type.element = element
          type
        end

        def self.tuple(members : Array(Type)) : Type
          type = Type.new(Form::Tuple)
          type.members = members
          type
        end

        def self.dict(key_type : Type, value_type : Type) : Type
          type = Type.new(Form::Dict)
          type.key_type = key_type
          type.value_type = value_type
          type
        end

        def self.maybe(element : Type) : Type
          type = Type.new(Form::Maybe)
          type.element = element
          type
        end

        protected def element=(element : Type) : Type
          @element = element
        end

        protected def members=(members : Array(Type)) : Array(Type)
          @members = members
        end

        protected def key_type=(key_type : Type) : Type
          @key_type = key_type
        end

        protected def value_type=(value_type : Type) : Type
          @value_type = value_type
        end

        def basic? : Bool
          form == Form::Basic
        end

        def numeric? : Bool
          basic? && basic != Basic::Bool && basic != Basic::Variant &&
            basic != Basic::String && basic != Basic::ObjectPath && basic != Basic::Signature
        end

        def integer? : Bool
          basic? && basic != Basic::Bool && basic != Basic::Double &&
            basic != Basic::String && basic != Basic::ObjectPath &&
            basic != Basic::Signature && basic != Basic::Variant
        end

        def same?(other : Type) : Bool # ameba:disable Metrics/CyclomaticComplexity
          return false unless form == other.form
          case form
          when Form::Basic
            basic == other.basic
          when Form::Array, Form::Maybe
            left = element
            right = other.element
            return false if left.nil? || right.nil?
            left.same?(right)
          when Form::Tuple
            return false unless members.size == other.members.size
            members.each_with_index.all? { |member, index| member.same?(other.members[index]) }
          when Form::Dict
            left_key = key_type
            right_key = other.key_type
            left_value = value_type
            right_value = other.value_type
            return false if left_key.nil? || right_key.nil? || left_value.nil? || right_value.nil?
            left_key.same?(right_key) && left_value.same?(right_value)
          else
            false
          end
        end

        # The common type GVariant's parser infers for two element types:
        # numeric types promote to double or to the wider integer type,
        # and aggregate types promote their components recursively.
        def self.common(a : Type, b : Type) : Type? # ameba:disable Metrics/CyclomaticComplexity
          return a if a.same?(b)
          if a.numeric? && b.numeric?
            return basic(Basic::Double) if a.basic == Basic::Double || b.basic == Basic::Double
            return wider_integer(a, b)
          end
          if a.form == Form::Array && b.form == Form::Array
            left_element = a.element
            right_element = b.element
            return nil if left_element.nil? || right_element.nil?
            element = common(left_element, right_element)
            return element ? array(element) : nil
          end
          if a.form == Form::Tuple && b.form == Form::Tuple && a.members.size == b.members.size
            combined = [] of Type
            a.members.each_with_index do |member, index|
              common_member = common(member, b.members[index])
              return nil unless common_member
              combined << common_member
            end
            return tuple(combined)
          end
          if a.form == Form::Dict && b.form == Form::Dict
            left_key = a.key_type
            right_key = b.key_type
            left_value = a.value_type
            right_value = b.value_type
            return nil if left_key.nil? || right_key.nil? || left_value.nil? || right_value.nil?
            key = common(left_key, right_key)
            val = common(left_value, right_value)
            return key && val ? dict(key, val) : nil
          end
          nil
        end

        private def self.wider_integer(a : Type, b : Type) : Type
          widths = {
            Basic::Byte   => 8,
            Basic::Int16  => 16,
            Basic::UInt16 => 16,
            Basic::Int32  => 32,
            Basic::UInt32 => 32,
            Basic::Int64  => 64,
            Basic::UInt64 => 64,
            Basic::Handle => 32,
          }
          wa = widths[a.basic]? || 32
          wb = widths[b.basic]? || 32
          return a if wa > wb
          return b if wb > wa
          # Same width: unsigned wins (GVariant promotes int32+uint32 to uint32).
          unsigned = ->(kind : Basic) { kind == Basic::UInt16 || kind == Basic::UInt32 || kind == Basic::UInt64 || kind == Basic::Byte }
          unsigned.call(a.basic) && !unsigned.call(b.basic) ? a : b
        end
      end

      class Value
        enum Kind
          Bool
          Int
          Double
          String
          Array
          Tuple
          Dict
          Variant
          Maybe
        end

        property kind : Kind
        property? bool_value : Bool = false
        property int_value : Int128 = 0_i128
        property float_value : Float64 = 0.0
        property string_value : String = ""
        property elements : Array(Value) = [] of Value
        property pairs : Array(Tuple(Value, Value)) = [] of Tuple(Value, Value)
        property inner_type : Type? = nil
        property inner_value : Value? = nil
        property? nothing : Bool = false

        def initialize(@kind : Kind)
        end

        def self.bool(value : Bool) : Value
          result = Value.new(Kind::Bool)
          result.bool_value = value
          result
        end

        def self.int(value : Int128) : Value
          result = Value.new(Kind::Int)
          result.int_value = value
          result
        end

        def self.double(value : Float64) : Value
          result = Value.new(Kind::Double)
          result.float_value = value
          result
        end

        def self.string(value : String) : Value
          result = Value.new(Kind::String)
          result.string_value = value
          result
        end

        def self.array(elements : Array(Value)) : Value
          result = Value.new(Kind::Array)
          result.elements = elements
          result
        end

        def self.tuple(elements : Array(Value)) : Value
          result = Value.new(Kind::Tuple)
          result.elements = elements
          result
        end

        def self.dict(pairs : Array(Tuple(Value, Value))) : Value
          result = Value.new(Kind::Dict)
          result.pairs = pairs
          result
        end

        def self.variant(type : Type, value : Value) : Value
          result = Value.new(Kind::Variant)
          result.inner_type = type
          result.inner_value = value
          result
        end

        def self.maybe_nothing : Value
          result = Value.new(Kind::Maybe)
          result.nothing = true
          result
        end

        def self.maybe_value(value : Value) : Value
          result = Value.new(Kind::Maybe)
          result.inner_value = value
          result
        end

        def equals(other : Value) : Bool # ameba:disable Metrics/CyclomaticComplexity
          return false unless kind == other.kind
          case kind
          when Kind::Bool
            bool_value? == other.bool_value?
          when Kind::Int
            int_value == other.int_value
          when Kind::Double
            # GVariant compares doubles bit-for-bit: -0.0 and 0.0 differ.
            float_value.unsafe_as(UInt64) == other.float_value.unsafe_as(UInt64)
          when Kind::String
            string_value == other.string_value
          when Kind::Array, Kind::Tuple
            elements.size == other.elements.size &&
              elements.each_with_index.all? { |item, index| item.equals(other.elements[index]) }
          when Kind::Dict
            pairs.size == other.pairs.size &&
              pairs.each_with_index.all? do |pair, index|
                other_pair = other.pairs[index]
                pair[0].equals(other_pair[0]) && pair[1].equals(other_pair[1])
              end
          when Kind::Variant
            left_type = inner_type
            right_type = other.inner_type
            left_value = inner_value
            right_value = other.inner_value
            !left_type.nil? && !right_type.nil? && !left_value.nil? && !right_value.nil? &&
              left_type.same?(right_type) && left_value.equals(right_value)
          when Kind::Maybe
            return true if nothing? && other.nothing?
            return false if nothing? || other.nothing?
            left = inner_value
            right = other.inner_value
            !left.nil? && !right.nil? && left.equals(right)
          else
            false
          end
        end
      end

      class Parsed
        getter type : Type
        getter value : Value

        def initialize(@type : Type, @value : Value)
        end
      end

      private record Match, value : Value, type : Type, index : Int32

      BASIC_CHARS = {
        'b' => Type::Basic::Bool,
        'y' => Type::Basic::Byte,
        'n' => Type::Basic::Int16,
        'q' => Type::Basic::UInt16,
        'i' => Type::Basic::Int32,
        'u' => Type::Basic::UInt32,
        'x' => Type::Basic::Int64,
        't' => Type::Basic::UInt64,
        'h' => Type::Basic::Handle,
        'd' => Type::Basic::Double,
        's' => Type::Basic::String,
        'o' => Type::Basic::ObjectPath,
        'g' => Type::Basic::Signature,
        'v' => Type::Basic::Variant,
      }

      KEYWORDS = {
        "boolean"    => Type::Basic::Bool,
        "byte"       => Type::Basic::Byte,
        "int16"      => Type::Basic::Int16,
        "uint16"     => Type::Basic::UInt16,
        "int32"      => Type::Basic::Int32,
        "uint32"     => Type::Basic::UInt32,
        "int64"      => Type::Basic::Int64,
        "uint64"     => Type::Basic::UInt64,
        "handle"     => Type::Basic::Handle,
        "double"     => Type::Basic::Double,
        "string"     => Type::Basic::String,
        "objectpath" => Type::Basic::ObjectPath,
        "signature"  => Type::Basic::Signature,
        "variant"    => Type::Basic::Variant,
      }

      def parse(text : String, expected : Type? = nil) : Parsed?
        chars = text.chars
        match = parse_value(chars, 0, expected)
        return nil unless match
        finish = skip_ws(chars, match.index)
        return nil unless finish == chars.size
        Parsed.new(match.type, match.value)
      end

      private def parse_value(chars : Array(Char), index : Int32, expected : Type?) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size

        char = chars[index]
        if char == '@'
          parsed_type = parse_type_string(chars, index + 1)
          return nil unless parsed_type
          type, after = parsed_type
          # GLib requires separation between @type and the value.
          return nil if after >= chars.size || !chars[after].whitespace?
          body_index = skip_ws(chars, after)
          return nil if body_index >= chars.size
          if expected
            body = parse_body(chars, body_index, expected)
            body ? Match.new(body.value, expected, body.index) : nil
          else
            body = parse_body(chars, body_index, type)
            body ? Match.new(body.value, type, body.index) : nil
          end
        elsif (word = read_identifier(chars, index))
          if keyword = KEYWORDS[word]?
            keyword_type = Type.basic(keyword)
            after = skip_ws(chars, index + word.size)
            return nil if after >= chars.size
            if expected
              body = parse_body(chars, after, expected)
              body ? Match.new(body.value, expected, body.index) : nil
            else
              body = parse_body(chars, after, keyword_type)
              body ? Match.new(body.value, keyword_type, body.index) : nil
            end
          else
            body = parse_body(chars, index, expected)
            body
          end
        else
          parse_body(chars, index, expected)
        end
      end

      # Parses the value at *index* under *expected* (nil = infer the
      # type the way g_variant_parse(None, ...) does).
      private def parse_body(chars : Array(Char), index : Int32, expected : Type?) : Match? # ameba:disable Metrics/CyclomaticComplexity
        return nil if index >= chars.size
        if expected
          return parse_expected(chars, index, expected)
        end

        char = chars[index]
        case char
        when '\'', '"'
          parsed = parse_quoted(chars, index)
          parsed ? Match.new(Value.string(parsed[0]), Type.basic(Type::Basic::String), parsed[1]) : nil
        when 'b'
          if index + 1 < chars.size && (chars[index + 1] == '\'' || chars[index + 1] == '"')
            parsed = parse_quoted(chars, index + 1)
            return nil unless parsed
            values = byte_values(parsed[0])
            return Match.new(Value.array(values), Type.array(Type.basic(Type::Basic::Byte)), parsed[1])
          end
          nil
        when '['
          parse_array_infer(chars, index)
        when '('
          parse_tuple_infer(chars, index)
        when '{'
          parse_dict_infer(chars, index)
        when '<'
          parse_variant(chars, index)
        else
          if word = read_identifier(chars, index)
            if word == "true" || word == "false"
              return Match.new(Value.bool(word == "true"), Type.basic(Type::Basic::Bool), index + word.size)
            end
            return nil
          end
          parse_number(chars, index, nil)
        end
      end

      private def parse_expected(chars : Array(Char), index : Int32, expected : Type) : Match? # ameba:disable Metrics/CyclomaticComplexity
        if expected.form == Type::Form::Maybe
          skip = skip_ws(chars, index)
          if (word = read_identifier(chars, skip)) && word == "nothing"
            return Match.new(Value.maybe_nothing, expected, skip + word.size)
          end
          element = expected.element
          return nil unless element
          inner = parse_expected(chars, index, element)
          return inner ? Match.new(Value.maybe_value(inner.value), expected, inner.index) : nil
        end

        if expected.form == Type::Form::Basic
          case expected.basic
          when Type::Basic::Bool
            word = read_identifier(chars, index)
            if word && (word == "true" || word == "false")
              return Match.new(Value.bool(word == "true"), expected, index + word.size)
            end
            return nil
          when Type::Basic::Double
            return parse_number(chars, index, expected)
          when Type::Basic::Byte, Type::Basic::Int16, Type::Basic::UInt16,
               Type::Basic::Int32, Type::Basic::UInt32, Type::Basic::Int64,
               Type::Basic::UInt64, Type::Basic::Handle
            return parse_number(chars, index, expected)
          when Type::Basic::String, Type::Basic::ObjectPath, Type::Basic::Signature
            parsed = parse_quoted(chars, index)
            parsed ? Match.new(Value.string(parsed[0]), expected, parsed[1]) : nil
          when Type::Basic::Variant
            parsed = parse_variant(chars, index)
            return parsed ? Match.new(parsed.value, expected, parsed.index) : nil
          else
            return nil
          end
        else
          case expected.form
          when Type::Form::Array
            element = expected.element
            return nil unless element
            if element.basic? && element.basic == Type::Basic::Byte &&
               index + 1 < chars.size && chars[index] == 'b' &&
               (chars[index + 1] == '\'' || chars[index + 1] == '"')
              parsed = parse_quoted(chars, index + 1)
              return nil unless parsed
              return Match.new(Value.array(byte_values(parsed[0])), expected, parsed[1])
            end
            parse_array_expected(chars, index, expected, element)
          when Type::Form::Tuple
            parse_tuple_expected(chars, index, expected)
          when Type::Form::Dict
            parse_dict_expected(chars, index, expected)
          else
            return nil
          end
        end
      end

      private def parse_quoted(chars : Array(Char), index : Int32) : {String, Int32}? # ameba:disable Metrics/CyclomaticComplexity
        return nil if index >= chars.size
        quote = chars[index]
        return nil unless quote == '\'' || quote == '"'
        index += 1
        builder = String::Builder.new
        while index < chars.size
          char = chars[index]
          if char == quote
            return {builder.to_s, index + 1}
          elsif char == '\\'
            index += 1
            return nil if index >= chars.size
            escaped = chars[index]
            case escaped
            when 'a' then builder << '\a'
            when 'b' then builder << '\b'
            when 'f' then builder << '\f'
            when 'n' then builder << '\n'
            when 'r' then builder << '\r'
            when 't' then builder << '\t'
            when 'v' then builder << '\v'
            when 'u'
              code, index = parse_hex_escape(chars, index + 1, 4)
              return nil unless code
              return nil unless valid_unicode_scalar?(code)
              builder << code.chr
              next
            when 'U'
              code, index = parse_hex_escape(chars, index + 1, 8)
              return nil unless code
              return nil unless valid_unicode_scalar?(code)
              builder << code.chr
              next
            else
              builder << escaped
            end
            index += 1
          else
            builder << char
            index += 1
          end
        end
        nil
      end

      private def valid_unicode_scalar?(code : Int32) : Bool
        code >= 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF)
      end

      private def parse_hex_escape(chars : Array(Char), index : Int32, count : Int32) : {Int32?, Int32}
        value = 0
        local = index
        count.times do
          return {nil, index} if local >= chars.size
          digit = hex_digit(chars[local])
          return {nil, index} unless digit
          value = value * 16 + digit
          local += 1
        end
        {value, local}
      end

      private def hex_digit(char : Char) : Int32?
        case char
        when '0'..'9' then char.ord - '0'.ord
        when 'a'..'f' then char.ord - 'a'.ord + 10
        when 'A'..'F' then char.ord - 'A'.ord + 10
        else               return nil
        end
      end

      private def byte_values(text : String) : Array(Value)
        values = [] of Value
        text.each_byte { |byte| values << Value.int(byte.to_i128) }
        values
      end

      private def skip_ws(chars : Array(Char), index : Int32) : Int32
        while index < chars.size && chars[index].whitespace?
          index += 1
        end
        index
      end

      private def read_identifier(chars : Array(Char), index : Int32) : String?
        return nil if index >= chars.size
        char = chars[index]
        return nil unless char.letter? || char == '_'
        local = index + 1
        while local < chars.size
          next_char = chars[local]
          break unless next_char.letter? || next_char.number? || next_char == '_'
          local += 1
        end
        chars[index...local].join
      end

      private def parse_number(chars : Array(Char), index : Int32, expected : Type?) : Match? # ameba:disable Metrics/CyclomaticComplexity
        start = index
        negative = false
        if index < chars.size && (chars[index] == '+' || chars[index] == '-')
          negative = chars[index] == '-'
          index += 1
        end
        return nil if index >= chars.size
        digit_start = index

        # Hex integer literal.
        if chars[index] == '0' && index + 1 < chars.size && (chars[index + 1] == 'x' || chars[index + 1] == 'X')
          index += 2
          hex_start = index
          while index < chars.size && hex_digit(chars[index])
            index += 1
          end
          return nil if index == hex_start
          return nil if invalid_number_tail?(chars, index)
          value = parse_int_digits(chars[hex_start...index], 16)
          return nil unless value
          value = -value if negative
          return finish_integer(value, expected, index)
        end

        while index < chars.size && chars[index].ascii_number?
          index += 1
        end
        digits_before = index - digit_start
        has_dot = false
        if index < chars.size && chars[index] == '.'
          has_dot = true
          index += 1
          while index < chars.size && chars[index].ascii_number?
            index += 1
          end
        end
        digits_after = index - digit_start - digits_before - (has_dot ? 1 : 0)
        return nil if digits_before == 0 && digits_after == 0
        has_exp = false
        if index < chars.size && (chars[index] == 'e' || chars[index] == 'E')
          has_exp = true
          index += 1
          if index < chars.size && (chars[index] == '+' || chars[index] == '-')
            index += 1
          end
          exp_start = index
          while index < chars.size && chars[index].ascii_number?
            index += 1
          end
          return nil if index == exp_start
        end
        return nil if invalid_number_tail?(chars, index)
        token = chars[start...index].join
        if has_dot || has_exp
          value = parse_double(token)
          return nil unless value
          type = expected || Type.basic(Type::Basic::Double)
          return nil if expected && expected.integer?
          return Match.new(Value.double(value), type, index)
        end

        # Integer literal in decimal/octal.
        digits = chars[digit_start...index].join
        if digits.size > 1 && digits.starts_with?('0')
          return nil unless digits.each_char.all? { |char| char >= '0' && char <= '7' }
          value = parse_int_digits(digits.chars, 8)
        else
          value = parse_int_digits(digits.chars, 10)
        end
        return nil unless value
        value = -value if negative
        finish_integer(value, expected, index)
      end

      private def invalid_number_tail?(chars : Array(Char), index : Int32) : Bool
        return false if index >= chars.size
        char = chars[index]
        char.letter? || char.ascii_number? || char == '_' || char == '.'
      end

      private def parse_int_digits(chars : Array(Char), base : Int32) : Int128?
        value = 0_i128
        chars.each do |char|
          digit = case char
                  when '0'..'9' then char.ord - '0'.ord
                  when 'a'..'f' then char.ord - 'a'.ord + 10
                  when 'A'..'F' then char.ord - 'A'.ord + 10
                  else
                    return nil
                  end
          return nil if digit >= base
          value = value * base + digit
        end
        value
      rescue OverflowError
        nil
      end

      private def parse_double(token : String) : Float64?
        sign = ""
        body = token
        if body.starts_with?('+') || body.starts_with?('-')
          sign = body[0].to_s
          body = body[1..]
        end
        exp_index = body.index('e') || body.index('E')
        mantissa = exp_index ? body[0, exp_index] : body
        exponent = exp_index ? body[exp_index..] : ""
        mantissa = "0#{mantissa}" if mantissa.starts_with?('.')
        mantissa = "#{mantissa}0" if mantissa.ends_with?('.')
        "#{sign}#{mantissa}#{exponent}".to_f64?
      end

      private def finish_integer(value : Int128, expected : Type?, index : Int32) : Match?
        type = expected || Type.basic(Type::Basic::Int32)
        return nil unless integer_in_range?(value, type)
        if type.basic? && type.basic == Type::Basic::Double
          return Match.new(Value.double(value.to_f64), type, index)
        end
        Match.new(Value.int(value), type, index)
      end

      private def integer_in_range?(value : Int128, type : Type) : Bool # ameba:disable Metrics/CyclomaticComplexity
        return true unless type.basic?
        case type.basic
        when Type::Basic::Byte
          value >= 0 && value <= 255
        when Type::Basic::Int16
          value >= -32768 && value <= 32767
        when Type::Basic::UInt16
          value >= 0 && value <= 65535
        when Type::Basic::Int32, Type::Basic::Handle
          value >= -2147483648_i128 && value <= 2147483647_i128
        when Type::Basic::UInt32
          value >= 0 && value <= 4294967295_i128
        when Type::Basic::Int64
          value >= -9223372036854775808_i128 && value <= 9223372036854775807_i128
        when Type::Basic::UInt64
          value >= 0 && value <= 18446744073709551615_i128
        when Type::Basic::Double
          true
        else
          false
        end
      end

      private def parse_array_expected(chars : Array(Char), index : Int32, expected : Type, element : Type) : Match?
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '['
        index = skip_ws(chars, index + 1)
        values = [] of Value
        if index < chars.size && chars[index] == ']'
          return Match.new(Value.array(values), expected, index + 1)
        end
        loop do
          parsed = parse_maybe_annotated(chars, index, element)
          return nil unless parsed
          values << parsed.value
          index = skip_ws(chars, parsed.index)
          return nil if index >= chars.size
          if chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index < chars.size && chars[index] == ']'
          elsif chars[index] == ']'
            return Match.new(Value.array(values), expected, index + 1)
          else
            return nil
          end
        end
      end

      private def parse_tuple_expected(chars : Array(Char), index : Int32, expected : Type) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '('
        index = skip_ws(chars, index + 1)
        values = [] of Value
        members = expected.members
        if members.empty?
          return nil unless index < chars.size && chars[index] == ')'
          return Match.new(Value.tuple(values), expected, index + 1)
        end
        members.each_with_index do |member, member_index|
          parsed = parse_maybe_annotated(chars, index, member)
          return nil unless parsed
          values << parsed.value
          index = skip_ws(chars, parsed.index)
          return nil if index >= chars.size
          if member_index == members.size - 1
            if members.size == 1
              # GLib requires the comma in a one-element tuple: `(1,)`.
              return nil unless chars[index] == ','
              index = skip_ws(chars, index + 1)
              return nil if index >= chars.size || chars[index] != ')'
              return Match.new(Value.tuple(values), expected, index + 1)
            end
            return nil unless chars[index] == ')'
            return Match.new(Value.tuple(values), expected, index + 1)
          else
            return nil unless chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index < chars.size && chars[index] == ')'
          end
        end
        nil
      end

      private def parse_dict_expected(chars : Array(Char), index : Int32, expected : Type) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '{'
        index = skip_ws(chars, index + 1)
        pairs = [] of Tuple(Value, Value)
        key_type = expected.key_type
        value_type = expected.value_type
        return nil if key_type.nil? || value_type.nil?
        if index < chars.size && chars[index] == '}'
          return Match.new(Value.dict(pairs), expected, index + 1)
        end
        loop do
          key = parse_maybe_annotated(chars, index, key_type)
          return nil unless key
          index = skip_ws(chars, key.index)
          return nil if index >= chars.size || chars[index] != ':'
          index = skip_ws(chars, index + 1)
          value = parse_maybe_annotated(chars, index, value_type)
          return nil unless value
          pairs << {key.value, value.value}
          index = skip_ws(chars, value.index)
          return nil if index >= chars.size
          if chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index < chars.size && chars[index] == '}'
          elsif chars[index] == '}'
            return Match.new(Value.dict(pairs), expected, index + 1)
          else
            return nil
          end
        end
      end

      # In canonical inference, each value may carry its own annotation
      # (e.g. `[uint32 1, 2]`), which parse_value handles.
      private def parse_maybe_annotated(chars : Array(Char), index : Int32, expected : Type) : Match?
        index = skip_ws(chars, index)
        parsed = parse_value(chars, index, expected)
        parsed
      end

      private def parse_variant(chars : Array(Char), index : Int32) : Match?
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '<'
        inner = parse_value(chars, skip_ws(chars, index + 1), nil)
        return nil unless inner
        close = skip_ws(chars, inner.index)
        return nil if close >= chars.size || chars[close] != '>'
        Match.new(Value.variant(inner.type, inner.value), Type.basic(Type::Basic::Variant), close + 1)
      end

      private def parse_array_infer(chars : Array(Char), index : Int32) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '['
        index = skip_ws(chars, index + 1)
        return nil if index < chars.size && chars[index] == ']' # unable to infer type

        elements = [] of {Match, String}
        common : Type? = nil
        loop do
          start = skip_ws(chars, index)
          parsed = parse_value(chars, start, nil)
          return nil unless parsed
          raw = chars[start...parsed.index].join
          if current_common = common
            merged = Type.common(current_common, parsed.type)
            return nil unless merged
            common = merged
          else
            common = parsed.type
          end
          elements << {parsed, raw}
          index = skip_ws(chars, parsed.index)
          return nil if index >= chars.size
          if chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index < chars.size && chars[index] == ']'
          elsif chars[index] == ']'
            break
          else
            return nil
          end
        end
        element_type = common
        return nil unless element_type
        values = [] of Value
        elements.each do |(_, raw)|
          reparsed = parse(raw, element_type)
          return nil unless reparsed
          values << reparsed.value
        end
        Match.new(Value.array(values), Type.array(element_type), index + 1)
      end

      private def parse_tuple_infer(chars : Array(Char), index : Int32) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '('
        index = skip_ws(chars, index + 1)
        values = [] of Value
        types = [] of Type
        if index < chars.size && chars[index] == ')'
          return Match.new(Value.tuple(values), Type.tuple(types), index + 1)
        end
        loop do
          parsed = parse_value(chars, index, nil)
          return nil unless parsed
          values << parsed.value
          types << parsed.type
          index = skip_ws(chars, parsed.index)
          return nil if index >= chars.size
          if chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index >= chars.size
            if chars[index] == ')'
              return nil unless values.size == 1
              return Match.new(Value.tuple(values), Type.tuple(types), index + 1)
            end
          elsif chars[index] == ')'
            # A one-element tuple needs its trailing comma.
            return nil if values.size == 1
            return Match.new(Value.tuple(values), Type.tuple(types), index + 1)
          else
            return nil
          end
        end
      end

      private def parse_dict_infer(chars : Array(Char), index : Int32) : Match? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size || chars[index] != '{'
        index = skip_ws(chars, index + 1)
        return nil if index < chars.size && chars[index] == '}' # unable to infer type

        pairs = [] of Tuple(Value, Value)
        key_type : Type? = nil
        value_type : Type? = nil
        first = true
        loop do
          key = parse_value(chars, index, key_type)
          return nil unless key
          index = skip_ws(chars, key.index)
          return nil if index >= chars.size || chars[index] != ':'
          index = skip_ws(chars, index + 1)
          value = parse_value(chars, index, value_type)
          return nil unless value
          if first
            key_type = key.type
            value_type = value.type
            first = false
          end
          pairs << {key.value, value.value}
          index = skip_ws(chars, value.index)
          return nil if index >= chars.size
          if chars[index] == ','
            index = skip_ws(chars, index + 1)
            return nil if index < chars.size && chars[index] == '}'
          elsif chars[index] == '}'
            resolved_key = key_type
            resolved_value = value_type
            return nil if resolved_key.nil? || resolved_value.nil?
            return Match.new(Value.dict(pairs),
              Type.dict(resolved_key, resolved_value), index + 1)
          else
            return nil
          end
        end
      end

      private def parse_type_string(chars : Array(Char), index : Int32) : {Type, Int32}? # ameba:disable Metrics/CyclomaticComplexity
        index = skip_ws(chars, index)
        return nil if index >= chars.size
        char = chars[index]
        if char == 'a'
          if index + 1 < chars.size && chars[index + 1] == '{'
            return parse_dict_type(chars, index + 1)
          end
          inner = parse_type_string(chars, index + 1)
          return inner ? {Type.array(inner[0]), inner[1]} : nil
        elsif char == 'm'
          inner = parse_type_string(chars, index + 1)
          return inner ? {Type.maybe(inner[0]), inner[1]} : nil
        elsif char == '('
          index += 1
          members = [] of Type
          loop do
            index = skip_ws(chars, index)
            return nil if index >= chars.size
            if chars[index] == ')'
              return {Type.tuple(members), index + 1}
            end
            member = parse_type_string(chars, index)
            return nil unless member
            members << member[0]
            index = skip_ws(chars, member[1])
          end
        elsif char == '{'
          parse_dict_type(chars, index)
        elsif basic = BASIC_CHARS[char]?
          {Type.basic(basic), index + 1}
        else
          return nil
        end
      end

      private def parse_dict_type(chars : Array(Char), index : Int32) : {Type, Int32}?
        return nil if index >= chars.size || chars[index] != '{'
        key = parse_type_string(chars, index + 1)
        return nil unless key
        value = parse_type_string(chars, key[1])
        return nil unless value
        close = skip_ws(chars, value[1])
        return nil if close >= chars.size || chars[close] != '}'
        {Type.dict(key[0], value[0]), close + 1}
      end
    end
  end
end
