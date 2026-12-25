require "./quote_scan_state"

module Krikri
  module VariableSubstitutor
    # Python's `+` concatenates two tuple literals into one tuple, and
    # Jinja2 keeps that tuple's own type through filters (`| string`,
    # `| type_debug`). The engine's binary `+` has no tuple case and the
    # hand-rolled fallback stores a tuple's items as a plain JSON array,
    # so a tuple + tuple expression lost its type. Rewriting such a chain
    # into the single tuple literal it spells lets the engine evaluate
    # with a real TupleValue (live-verified vs ansible-core 2.21.6,
    # issue #2917).
    module TuplePlusRewrite
      extend self

      def rewrite(expr : String) : String
        return expr unless expr.includes?('(') && expr.includes?('+')
        grouped = rewrite_nested_groups(expr)
        parts = split_top_level_plus(grouped) || return grouped
        items = parts.map { |part| tuple_items(part) }
        return grouped if items.any?(Nil)
        combined = combine_items(items.compact)
        combined.empty? ? "()" : "(#{combined},)"
      end

      private def rewrite_nested_groups(expr : String) : String
        output = String::Builder.new
        index = 0
        while index < expr.size
          index = rewrite_group_step(expr, index, output)
        end
        output.to_s
      end

      private def rewrite_group_step(expr : String, index : Int32, output : String::Builder) : Int32
        char = expr[index]
        if char == '\'' || char == '"'
          close = quoted_end(expr, index)
          output << expr[index..close]
          return close + 1
        end
        unless opening_bracket?(char)
          output << char
          return index + 1
        end

        if (close = matching_close_index(expr, index))
          output << char
          output << rewrite(expr[(index + 1)...close])
          output << expr[close]
          return close + 1
        end
        output << char
        index + 1
      end

      private def combine_items(items : Array(String)) : String
        pieces = items.map { |inner| strip_tuple_items(inner) }.reject(&.empty?)
        pieces.join(", ")
      end

      private def strip_tuple_items(inner : String) : String
        stripped = inner.strip
        return stripped unless stripped.ends_with?(',')
        stripped[0...-1].rstrip
      end

      # The items text inside a tuple literal (possibly wrapped in extra
      # grouping parens), or nil when *expr* is not a tuple literal.
      private def tuple_items(expr : String) : String?
        stripped = expr.strip
        return nil unless stripped.starts_with?('(')
        close = matching_close_index(stripped, 0)
        return nil unless close == stripped.size - 1

        inner = stripped[1...close]
        return "" if inner.strip.empty?
        return inner.strip if top_level_comma?(inner)
        tuple_items(inner)
      end

      private def split_top_level_plus(expr : String) : Array(String)?
        state = SplitState.new
        expr.each_char { |char| split_plus_step(state, char) }
        state.parts << state.current.to_s.strip
        state.found? ? state.parts : nil
      end

      private class SplitState
        property parts = [] of String
        property current = String::Builder.new
        property depth = 0
        property quote_state = QuoteScanState.new
        property? found = false
      end

      private def split_plus_step(state : SplitState, char : Char) : Nil
        if state.quote_state.quoted?
          state.current << char
          state.quote_state.feed(char)
          return
        end
        if opening_bracket?(char)
          state.depth += 1
          state.current << char
        elsif closing_bracket?(char)
          state.depth -= 1
          state.current << char
        elsif state.quote_state.enter(char)
          state.current << char
        elsif char == '+' && state.depth == 0
          state.parts << state.current.to_s.strip
          state.current = String::Builder.new
          state.found = true
        else
          state.current << char
        end
      end

      private def top_level_comma?(expr : String) : Bool
        depth = 0
        quote_state = QuoteScanState.new
        expr.each_char do |char|
          if quote_state.quoted?
            quote_state.feed(char)
          elsif quote_state.enter(char)
          elsif opening_bracket?(char)
            depth += 1
          elsif closing_bracket?(char)
            depth -= 1
          elsif char == ',' && depth == 0
            return true
          end
        end
        false
      end

      private def opening_bracket?(char : Char) : Bool
        char == '(' || char == '[' || char == '{'
      end

      private def closing_bracket?(char : Char) : Bool
        char == ')' || char == ']' || char == '}'
      end

      private def matching_close_index(expr : String, open_index : Int32) : Int32?
        depth = 0
        index = open_index
        while index < expr.size
          char = expr[index]
          if char == '\'' || char == '"'
            index = quoted_end(expr, index) + 1
            next
          end
          if opening_bracket?(char)
            depth += 1
          elsif closing_bracket?(char)
            depth -= 1
            return index if depth == 0
          end
          index += 1
        end
        nil
      end

      private def quoted_end(expr : String, start_index : Int32) : Int32
        quote = expr[start_index]
        index = start_index + 1
        while index < expr.size
          char = expr[index]
          if char == '\\'
            index += 2
            next
          end
          return index if char == quote
          index += 1
        end
        expr.size - 1
      end
    end
  end
end
