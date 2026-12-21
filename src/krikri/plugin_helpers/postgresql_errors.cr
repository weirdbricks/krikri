require "pg"

module Krikri
  module PluginHelpers
    # psycopg2's str(e) wording for a server ErrorResponse: libpq strips
    # the severity prefix but keeps DETAIL/HINT lines and, when the server
    # reported a character position, libpq's "LINE n: ..." / caret pair
    # built from the SQL text it sent. crystal-pg exposes only the raw
    # ErrorResponse fields, so the same text is rebuilt here for fail_json
    # messages and computed SQL error texts.
    module PostgresqlErrors
      def self.format(ex : PQ::PQError, query : String? = nil) : String
        parts = [ex.field_message(:message) || ex.message]
        if query && (position = ex.field_message(:position).try(&.to_i?))
          if line = position_line(query, position)
            parts << line
          end
        end
        if detail = ex.field_message(:detail)
          parts << "DETAIL:  #{detail}"
        end
        if hint = ex.field_message(:hint)
          parts << "HINT:  #{hint}"
        end
        parts.join("\n") + "\n"
      end

      # libpq's "...\nLINE <n>: <source line>\n<spaces>^" context for a
      # 1-based character position within *query*.
      private def self.position_line(query : String, position : Int32) : String?
        return nil if position < 1
        chars = query.chars
        index = position - 1
        index = chars.size - 1 if index >= chars.size
        line_start = index
        while line_start > 0 && chars[line_start - 1] != '\n'
          line_start -= 1
        end
        line_end = index
        while line_end < chars.size && chars[line_end] != '\n'
          line_end += 1
        end
        line_number = chars[0...line_start].count('\n') + 1
        line_chars = chars[line_start...line_end]
        column = index - line_start
        prefix = "LINE #{line_number}: "
        display, caret_column = clip_line(line_chars, column)
        "#{prefix}#{display}\n#{" " * (prefix.size + caret_column)}^"
      end

      # libpq clips a query line longer than 60 characters to a 60-char
      # window starting 50 characters before the error column (clamped to
      # the line), marking either cut end with "...".
      private def self.clip_line(chars : Array(Char), column : Int32) : {String, Int32}
        length = chars.size
        if length <= 60
          return {String.build { |io| chars.each { |character| io << character } }, column}
        end
        max_start = length - 60
        start = column - 50
        start = 0 if start < 0
        start = max_start if start > max_start
        finish = start + 60
        lead = start > 0
        tail = finish < length
        text = String.build do |io|
          io << "..." if lead
          chars[start...finish].each { |character| io << character }
          io << "..." if tail
        end
        caret = (lead ? 3 : 0) + (column - start)
        {text, caret}
      end

      # Non-positioned server errors (connection auth failures, SET ROLE)
      # still need the same primary message text psycopg2 reports.
      def self.message(ex : PQ::PQError, query : String? = nil) : String
        format(ex, query)
      end
    end
  end
end
