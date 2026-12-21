module Krikri
  module PluginHelpers
    # PostgresqlQueryHeuristics - pure logic for postgresql_query (see
    # plugins/postgresql_query.cr): the changed-determination the real
    # module performs on psycopg's statusmessage (it cannot see row
    # counts for SELECT either - anything whose command tag is not
    # SELECT/SHOW counts as a change), and psycopg %(name)s named-arg
    # expansion down to positional binds (crystal-pg has no named-arg
    # binding).
    module PostgresqlQueryHeuristics
      # First significant SQL word, skipping line comments and block
      # comments - the same leading-keyword view the Ansible module's
      # statusmessage check is driven by.
      def self.leading_keyword(sql : String) : String
        scanner = sql
        loop do
          scanner = scanner.lstrip
          if scanner.starts_with?("--")
            scanner = scanner.split('\n', 2)[1]? || ""
            next
          end
          if scanner.starts_with?("/*")
            _, _, rest = scanner.partition("*/")
            scanner = rest
            next
          end
          break
        end
        scanner.match(/\A[a-zA-Z_]+/).try(&.[0]) || ""
      end

      # The Ansible module's rule, applied to the synthesized command tag:
      # SELECT/SHOW never report changed; UPDATE/INSERT/DELETE report
      # changed only when the affected-row count is non-zero (its
      # "len(s) == 2/3" checks); anything else (CREATE, DROP, ALTER,
      # TRUNCATE, SET, ...) always reports changed.
      def self.changed?(keyword : String, rows_affected : Int64) : Bool
        case keyword.upcase
        when "SELECT", "SHOW", "EXPLAIN"
          false
        when "UPDATE", "INSERT", "DELETE"
          rows_affected != 0
        else
          true
        end
      end

      # psycopg2 executes client-mogrified SQL as one simple-query message,
      # which PostgreSQL accepts as several semicolon-separated commands
      # (crystal-pg's extended protocol refuses that). Split on semicolons
      # outside quotes, comments and dollar-quoted bodies, keeping each
      # statement's character offset so an error position can be shifted
      # back into the original multi-statement text.
      def self.split_statements(sql : String) : Array({String, Int32}) # ameba:disable Metrics/CyclomaticComplexity
        chars = sql.chars
        results = [] of {String, Int32}
        start = 0
        i = 0
        state = :normal
        dollar_tag = ""
        block_depth = 0
        escape_string = false
        while i < chars.size
          c = chars[i]
          case state
          when :normal
            if c == '\''
              escape_string = escape_prefix?(chars, i)
              state = :single
              i += 1
            elsif c == '"'
              state = :double
              i += 1
            elsif c == '-' && chars[i + 1]? == '-'
              state = :line_comment
              i += 2
            elsif c == '/' && chars[i + 1]? == '*'
              state = :block_comment
              block_depth = 1
              i += 2
            elsif c == '$' && (tag = dollar_tag_at(chars, i))
              dollar_tag = tag
              state = :dollar
              i += tag.size
            elsif c == ';'
              piece = slice_chars(chars, start, i)
              results << {piece, start} unless piece.strip.empty?
              start = i + 1
              i += 1
            else
              i += 1
            end
          when :single
            if c == '\''
              if chars[i + 1]? == '\''
                i += 2
              else
                state = :normal
                i += 1
              end
            elsif escape_string && c == '\\' && i + 1 < chars.size
              i += 2
            else
              i += 1
            end
          when :double
            if c == '"'
              if chars[i + 1]? == '"'
                i += 2
              else
                state = :normal
                i += 1
              end
            else
              i += 1
            end
          when :line_comment
            if c == '\n'
              state = :normal
            end
            i += 1
          when :block_comment
            if c == '/' && chars[i + 1]? == '*'
              block_depth += 1
              i += 2
            elsif c == '*' && chars[i + 1]? == '/'
              block_depth -= 1
              state = :normal if block_depth == 0
              i += 2
            else
              i += 1
            end
          when :dollar
            if chars_match?(chars, i, dollar_tag)
              i += dollar_tag.size
              state = :normal
            else
              i += 1
            end
          end
        end
        tail = slice_chars(chars, start, chars.size)
        results << {tail, start} unless tail.strip.empty?
        results
      end

      private def self.slice_chars(chars : Array(Char), from : Int32, to : Int32) : String
        String.build do |io|
          chars[from...to].each { |character| io << character }
        end
      end

      private def self.escape_prefix?(chars : Array(Char), quote_index : Int32) : Bool
        return false if quote_index == 0
        prev = chars[quote_index - 1]
        return false unless prev == 'E' || prev == 'e'
        quote_index < 2 || !(chars[quote_index - 2].alphanumeric? || chars[quote_index - 2] == '_')
      end

      private def self.dollar_tag_at(chars : Array(Char), index : Int32) : String?
        j = index + 1
        while j < chars.size && (chars[j].alphanumeric? || chars[j] == '_')
          j += 1
        end
        return nil unless j < chars.size && chars[j] == '$'
        slice_chars(chars, index, j + 1)
      end

      private def self.chars_match?(chars : Array(Char), index : Int32, text : String) : Bool
        text_chars = text.chars
        return false if index + text_chars.size > chars.size
        text_chars.each_with_index do |character, offset|
          return false unless chars[index + offset] == character
        end
        true
      end

      # Rewrites psycopg-style %(name)s placeholders to $N binds and
      # returns the values in that order. Names appearing repeatedly
      # reuse their position. Raises on a name missing from the dict -
      # real psycopg raises "KeyError" equivalently.
      def self.expand_named_args(sql : String, named : Hash(String, JSON::Any)) : {String, Array(JSON::Any)}
        args = [] of JSON::Any
        mapping = Hash(String, Int32).new

        expanded = sql.gsub(/%\(([^)]+)\)s/) do
          name = $1
          raise "named argument '#{name}' not in named_args" unless named.has_key?(name)
          index = mapping[name]?
          unless index
            args << named[name]
            index = args.size
            mapping[name] = index
          end
          "$#{index}"
        end

        {expanded, args}
      end

      # JSON::Any bind value down to crystal-pg's accepted set - JSON
      # numbers are always Float64-or-Int64 from parse; keep everything
      # else as its rendered string (matching the module's own string
      # passthrough for arrays etc.).
      def self.bind_value(value : JSON::Any)
        case value.raw
        when Nil, Bool, Int64, Float64, String then value.raw
        else                                        value.to_s
        end
      end
    end
  end
end
