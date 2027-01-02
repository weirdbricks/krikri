require "json"
require "big"
require "./quote_scan_state"
require "./jinja_renderer"

module Krikri
  module VariableSubstitutor
    # ArraySlicer - Handles Python-style array slicing
    # Supports: array[:5], array[2:], array[1:3], array[-3:], array[:-2],
    # the step form (array[::-1], array[::2]) and a nested base
    # (array[0][:2], result.stdout_lines[1:3]).
    class ArraySlicer
      @vars : Hash(String, JSON::Any)

      def initialize(@vars : Hash(String, JSON::Any))
      end

      # Evaluate array slicing expression
      # Example: numbers.stdout_lines[:5]
      def slice(expr : String) : String
        expr = expr.strip
        return "undefined" unless expr.ends_with?(']')

        open_idx = matching_open_bracket(expr)
        return "undefined" unless open_idx

        spec = expr[(open_idx + 1)...-1]
        return "undefined" unless has_unquoted_colon?(spec)

        var_value = resolve_path(expr[0...open_idx])
        return "undefined" unless var_value

        start_str, stop_str, step_str = parse_slice_spec(spec)
        start_bound = parse_slice_bound(start_str)
        stop_bound = parse_slice_bound(stop_str)
        step = parse_slice_step(step_str)

        case raw = var_value.raw
        when Array
          indices = python_slice_indices(raw.size, start_bound, stop_bound, step)
          indices.map { |i| raw[i] }.to_json
        when String
          chars = raw.chars
          indices = python_slice_indices(chars.size, start_bound, stop_bound, step)
          String.build { |io| indices.each { |i| io << chars[i] } }
        else
          "undefined"
        end
      end

      SLICE_INDEX_ERROR     = "slice indices must be integers or None or have an __index__ method"
      SLICE_ZERO_STEP_ERROR = "slice step cannot be zero"

      # Python parses a non-empty slice bound with __index__; a non-integer
      # bound raises TypeError instead of silently coercing to 0. Empty
      # bounds stay None (the default).
      private def parse_slice_bound(str : String) : BigInt?
        return nil if str.empty?
        evaluate_slice_int(str)
      end

      # Same contract for the step: empty means 1, a non-integer step is
      # TypeError, and a zero step is ValueError. A literal/var `none` is
      # Python's None, which is the default step rather than a TypeError.
      private def parse_slice_step(str : String) : BigInt
        return BigInt.new(1) if str.empty?
        step = evaluate_slice_int(str)
        return BigInt.new(1) if step.nil?
        raise RenderExpressionError.new(SLICE_ZERO_STEP_ERROR) if step == 0
        step
      end

      # Slice bounds are Python expressions, not base-10 Int32 text: literal
      # grammar includes 0x/0o/0b, `_` separators and arbitrary precision
      # (CPython clamps huge bounds), while variable/arithmetic bounds like
      # `n` or `1 + 1` evaluate against the task vars first. Returns nil for
      # Python's None (`none`, `None`, null var), which is the default bound.
      private def evaluate_slice_int(str : String) : BigInt?
        if literal = parse_python_int_literal(str)
          return literal
        end
        value = begin
          JinjaRenderer.evaluate_structured(str, @vars, strict: true)
        rescue ex : KrikriJinja::TemplateError
          raise RenderExpressionError.new(ex.raw_message)
        rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
          raise ex
        end
        return raise_slice_index_error unless value
        raw = value.raw
        case raw
        when Int64
          BigInt.new(raw)
        when Bool
          BigInt.new(raw ? 1 : 0)
        when Nil
          nil
        else
          raise_slice_index_error
        end
      end

      private def raise_slice_index_error : NoReturn
        raise RenderExpressionError.new(SLICE_INDEX_ERROR)
      end

      private def parse_python_int_literal(str : String) : BigInt?
        text = str.strip
        return nil if text.empty?
        sign = 1
        if text.starts_with?('+') || text.starts_with?('-')
          sign = -1 if text.starts_with?('-')
          text = text[1..]
        end
        return nil if text.empty?
        base = 10
        if text.starts_with?("0x") || text.starts_with?("0X")
          base = 16
          text = text[2..]
        elsif text.starts_with?("0o") || text.starts_with?("0O")
          base = 8
          text = text[2..]
        elsif text.starts_with?("0b") || text.starts_with?("0B")
          base = 2
          text = text[2..]
        end
        return nil if text.empty?
        return nil if text.starts_with?('_') && base == 10
        return nil if text.ends_with?('_') || text.includes?("__")
        begin
          cleaned = text.delete('_')
          return nil if cleaned.empty?
          value = BigInt.new(cleaned, base)
          sign < 0 ? -value : value
        rescue ArgumentError
          nil
        end
      end

      private def parse_slice_spec(spec : String) : {String, String, String}
        parts = split_unquoted_colons(spec)
        start_str = parts[0]?.try(&.strip) || ""
        stop_str = parts[1]?.try(&.strip) || ""
        step_str = parts[2]?.try(&.strip) || ""
        {start_str, stop_str, step_str}
      end

      # A colon inside a quoted subscript literal (`xq['a:b']`) is key text,
      # not slice punctuation: real ansible-core 2.21.6 looks up the key
      # literally and only splits a slice on unquoted colons.
      private def has_unquoted_colon?(text : String) : Bool
        quote_state = QuoteScanState.new
        text.each_char do |char|
          if quote_state.quoted?
            quote_state.feed(char)
            next
          end
          next if quote_state.enter(char)
          return true if char == ':'
        end
        false
      end

      private def split_unquoted_colons(text : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        quote_state = QuoteScanState.new
        text.each_char do |char|
          if quote_state.quoted?
            current << char
            quote_state.feed(char)
          elsif quote_state.enter(char)
            current << char
          elsif char == ':' && parts.size < 2
            parts << current.to_s
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s
        parts
      end

      # CPython's PySlice_GetIndicesEx, the index list `x[start:stop:step]`
      # selects over a sequence of *length* items.
      private def python_slice_indices(length : Int32, start_bound : BigInt?, stop_bound : BigInt?, step_bound : BigInt) : Array(Int32)
        step = clamp_slice_step(step_bound, length)
        lower = step < 0 ? -1 : 0
        upper = step < 0 ? length - 1 : length

        start = clamp_slice_bound(start_bound, length, step < 0 ? upper : lower, lower, upper)
        stop = clamp_slice_bound(stop_bound, length, step < 0 ? lower : upper, lower, upper)

        indices = [] of Int32
        if step > 0
          i = start
          while i < stop
            indices << i
            i += step
          end
        else
          i = start
          while i > stop
            indices << i
            i += step
          end
        end
        indices
      end

      # A step larger than the sequence can still only pick the first index;
      # clamping its magnitude avoids Int32 overflow in the loop while
      # preserving CPython's result.
      private def clamp_slice_step(step : BigInt, length : Int32) : Int32
        limit = BigInt.new(length.to_i64 + 1)
        return length + 1 if step > limit
        return -(length + 1) if step < -limit
        step.to_i32
      end

      private def clamp_slice_bound(value : BigInt?, length : Int32, default : Int32, lower : Int32, upper : Int32) : Int32
        return default if value.nil?
        adjusted = value < 0 ? value + length : value
        return lower if adjusted < lower
        return upper if adjusted > upper
        adjusted.to_i32
      end

      # The index of the `[` matching the string's final `]` (depth-aware,
      # quote-aware), or nil when unbalanced.
      private def matching_open_bracket(expr : String) : Int32?
        depth = 0
        quote_state = QuoteScanState.new
        open = nil.as(Int32?)
        expr.each_char_with_index do |char, i|
          if quote_state.quoted?
            quote_state.feed(char)
            next
          end
          if quote_state.enter(char)
            next
          end
          case char
          when '['
            open = i if depth == 0
            depth += 1
          when ']'
            depth -= 1
            return open if depth == 0 && i == expr.size - 1
          end
        end
        nil
      end

      # Resolves the operand a slice applies to: a dotted path
      # (`result.stdout_lines`), an indexed path (`a[0]`, `m['k']`), or the
      # plain variable name.
      private def resolve_path(expr : String) : JSON::Any?
        expr = expr.strip
        if expr.ends_with?(']')
          open_idx = matching_open_bracket(expr)
          return nil unless open_idx
          base = resolve_path(expr[0...open_idx])
          return nil unless base
          key = expr[(open_idx + 1)...-1].strip
          return nil if has_unquoted_colon?(key)
          if index = key.to_i?
            array = base.as_a?
            return nil unless array
            index += array.size if index < 0
            return array[index]? if index >= 0 && index < array.size
            return nil
          end
          return base.as_h?.try(&.[unquote(key)]?)
        end
        lookup_nested_variable(expr)
      end

      private def unquote(text : String) : String
        return text[1...-1] if text.size >= 2 && (text[0] == '\'' || text[0] == '"') && text[-1] == text[0]
        text
      end

      # Look up a nested variable (e.g., result.stdout_lines) - the
      # shared plain-hash walker (see VariableSubstitutor.walk_dotted_
      # path); this was its own copy that could drift.
      private def lookup_nested_variable(expr : String) : JSON::Any?
        parts = expr.split(".")
        base = @vars[parts[0]]?
        return nil unless base

        VariableSubstitutor.walk_dotted_path(base, parts[1..])
      end
    end
  end
end
