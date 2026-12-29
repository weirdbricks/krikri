require "yaml"
require "big"

require "./param_sentinels"

module Krikri
  # A TOML 1.0 reader for the `toml` inventory plugin.
  #
  # ansible-core 2.21.6's default INVENTORY_ENABLED is
  # [host_list, script, auto, yaml, ini, toml], and the `toml` plugin
  # claims every `.toml` source. Crystal's stdlib has no TOML parser and
  # krikri deliberately takes no dependency on an external one, so this
  # covers what a TOML inventory can express - tables, arrays of tables,
  # dotted keys, arrays, inline tables and scalars - and produces the same
  # YAML::Any tree the YAML inventory plugin parses, letting the inventory
  # layer share one group walker (issue #2736).
  #
  # Only the pieces real's plugin can hand a group matter downstream:
  # `vars`/`hosts` are tables and `children` is an array of group names.
  # A datetime becomes the ISO-8601 text Python's datetime.isoformat()
  # yields, since a JSON::Any-backed inventory var has no datetime type
  # (matching what real's `ansible-inventory --list` prints for one), and
  # an integer wider than Int64 becomes the engine's bigint sentinel
  # string, the same carrier a YAML bigint uses.
  class TomlParser
    class Error < Exception
    end

    def self.parse(text : String) : YAML::Any
      new(text).parse
    end

    private abstract class Node
    end

    private class TableNode < Node
      getter entries = {} of String => Node
      # A `[table]` header was seen for this table; a second one is an
      # error. Dotted-key-created parents stay undefined so a later
      # header can define them.
      property? defined = false
      # Created by an inline table, which cannot be extended afterwards.
      property? inline = false
    end

    private class ArrayNode < Node
      getter items = [] of Node
    end

    private class ScalarNode < Node
      getter value : YAML::Any

      def initialize(@value : YAML::Any)
      end
    end

    private def initialize(@src : String)
      @chars = @src.chars
      @pos = 0
    end

    def parse : YAML::Any
      root = TableNode.new
      current = root

      loop do
        skip_blank
        break if eof?

        if peek == '['
          current = parse_table_header(root)
        else
          parse_key_value(current)
        end
      end

      to_yaml(root)
    end

    # --- scanning helpers -------------------------------------------------

    private def peek(offset : Int32 = 0) : Char?
      index = @pos + offset
      index < @chars.size ? @chars[index] : nil
    end

    private def eof? : Bool
      @pos >= @chars.size
    end

    private def advance : Nil
      @pos += 1
    end

    private def slice(from : Int32, to : Int32) : String
      @chars[from...to].join
    end

    private def starts_with?(text : String) : Bool
      offset = 0
      text.each_char do |character|
        return false unless peek(offset) == character
        offset += 1
      end
      true
    end

    private def error(message : String) : NoReturn
      line = @chars[0...@pos].count('\n') + 1
      raise Error.new("line #{line}: #{message}")
    end

    private def skip_ws : Nil
      while (ch = peek) && (ch == ' ' || ch == '\t')
        advance
      end
    end

    private def skip_line : Nil
      until eof? || peek == '\n'
        advance
      end
    end

    # Whitespace, newlines and comments, between statements and inside
    # arrays (TOML allows both there).
    private def skip_blank : Nil
      loop do
        case peek
        when ' ', '\t', '\r', '\n'
          advance
        when '#'
          skip_line
        else
          return
        end
      end
    end

    private def expect(ch : Char) : Nil
      error("expected '#{ch}'") unless peek == ch
      advance
    end

    private def end_of_statement : Nil
      skip_ws
      skip_line if peek == '#'
      ch = peek
      return if ch.nil?
      error("expected a newline") unless ch == '\n' || ch == '\r'
    end

    # --- tables and keys --------------------------------------------------

    private def parse_table_header(root : TableNode) : TableNode
      advance # '['
      array = false
      if peek == '['
        array = true
        advance
      end

      skip_ws
      path = parse_key_path
      skip_ws
      expect(']')
      expect(']') if array
      end_of_statement

      parent = walk_table(root, path[0...-1])
      name = path.last

      if array
        node = parent.entries[name]?
        array_node = if node
                       node.as?(ArrayNode) || error("key cannot be an array of tables: #{path.join('.')}")
                     else
                       ArrayNode.new.tap { |created| parent.entries[name] = created }
                     end
        table = TableNode.new
        array_node.items << table
        return table
      end

      if node = parent.entries[name]?
        table = node.as?(TableNode) || error("key is already defined and is not a table: #{path.join('.')}")
        error("table can only be defined once: #{path.join('.')}") if table.defined?
        error("inline table cannot be extended: #{path.join('.')}") if table.inline?
        table.defined = true
        return table
      end

      table = TableNode.new
      table.defined = true
      parent.entries[name] = table
      table
    end

    private def walk_table(root : TableNode, segments : Array(String)) : TableNode
      current = root
      segments.each do |segment|
        node = current.entries[segment]?
        current =
          if node.nil?
            created = TableNode.new
            current.entries[segment] = created
            created
          elsif table = node.as?(TableNode)
            table
          elsif array = node.as?(ArrayNode)
            # `[[a.b]]` then `[a.b.c]` descends into the last element.
            last = array.items.last?
            last.as?(TableNode) || error("array of tables has no table element: #{segment}")
          else
            error("key is not a table: #{segment}")
          end
      end
      current
    end

    private def walk_assign(table : TableNode, segments : Array(String)) : TableNode
      current = table
      segments.each do |segment|
        node = current.entries[segment]?
        current =
          if node.nil?
            created = TableNode.new
            current.entries[segment] = created
            created
          elsif node.is_a?(TableNode)
            error("inline table cannot be extended: #{segment}") if node.inline?
            node
          else
            error("key is not a table: #{segment}")
          end
      end
      current
    end

    private def parse_key_path : Array(String)
      keys = [] of String
      loop do
        skip_ws
        keys << parse_key
        skip_ws
        break unless peek == '.'
        advance
      end
      keys
    end

    private def parse_key : String
      case peek
      when '"'
        parse_basic_string
      when '\''
        parse_literal_string
      else
        start = @pos
        while (ch = peek) && (ch.ascii_letter? || ch.ascii_number? || ch == '_' || ch == '-')
          advance
        end
        error("expected a key") if @pos == start
        slice(start, @pos)
      end
    end

    private def parse_key_value(table : TableNode) : Nil
      path = parse_key_path
      skip_ws
      expect('=')
      skip_ws
      value = parse_value
      end_of_statement

      target = walk_assign(table, path[0...-1])
      name = path.last
      error("duplicate key: #{path.join('.')}") if target.entries.has_key?(name)
      target.entries[name] = value
    end

    # --- values -----------------------------------------------------------

    private def parse_value : Node
      case peek
      when '"'
        ScalarNode.new(YAML::Any.new(parse_basic_string))
      when '\''
        ScalarNode.new(YAML::Any.new(parse_literal_string))
      when '['
        parse_array
      when '{'
        parse_inline_table
      else
        parse_bare_value
      end
    end

    private def parse_array : Node
      advance # '['
      node = ArrayNode.new

      loop do
        skip_blank
        break if peek == ']'
        node.items << parse_value
        skip_blank
        if peek == ','
          advance
        elsif peek != ']'
          error("expected ',' or ']' in an array")
        end
      end

      advance # ']'
      node
    end

    private def parse_inline_table : Node
      advance # '{'
      table = TableNode.new
      table.inline = true
      skip_ws
      if peek == '}'
        advance
        return table
      end

      loop do
        skip_ws
        path = parse_key_path
        skip_ws
        expect('=')
        skip_ws
        value = parse_value

        target = walk_assign(table, path[0...-1])
        name = path.last
        error("duplicate key: #{path.join('.')}") if target.entries.has_key?(name)
        target.entries[name] = value

        skip_ws
        if peek == ','
          advance
        elsif peek == '}'
          advance
          break
        else
          error("expected ',' or '}' in an inline table")
        end
      end

      table
    end

    private def parse_bare_value : Node
      start = @pos
      while ch = peek
        break if bare_terminator?(ch)
        advance
      end
      token = slice(start, @pos)
      error("expected a value") if token.empty?

      # A local date-time may separate its date and time with a space.
      if token.matches?(/\A\d{4}-\d{2}-\d{2}\z/) && (peek == ' ' || peek == '\t')
        saved = @pos
        skip_ws
        if (ch = peek) && ch.ascii_number?
          time_start = @pos
          while ch = peek
            break if bare_terminator?(ch)
            advance
          end
          token = "#{token} #{slice(time_start, @pos)}"
        else
          @pos = saved
        end
      end

      classify(token)
    end

    private def bare_terminator?(ch : Char) : Bool
      ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == ',' || ch == ']' || ch == '}' || ch == '#'
    end

    private def classify(token : String) : Node
      case token
      when "true"
        return ScalarNode.new(YAML::Any.new(true))
      when "false"
        return ScalarNode.new(YAML::Any.new(false))
      end

      if text = toml_datetime(token)
        return ScalarNode.new(YAML::Any.new(text))
      end

      if number = toml_integer(token)
        return ScalarNode.new(YAML::Any.new(number))
      end

      if float = toml_float(token)
        return ScalarNode.new(YAML::Any.new(float))
      end

      error("invalid value: #{token}")
    end

    # --- scalar parsing ---------------------------------------------------

    private def toml_date_part(token : String) : String?
      match = token.match(/\A(\d{4})-(\d{2})-(\d{2})\z/)
      return unless match
      year, month, day = match[1].to_i, match[2].to_i, match[3].to_i
      return unless valid_date?(year, month, day)
      token
    end

    private def valid_date?(year : Int32, month : Int32, day : Int32) : Bool
      return false unless (1..12).includes?(month)
      days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
      leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
      limit = month == 2 && leap ? 29 : days[month - 1]
      (1..limit).includes?(day)
    end

    private def toml_datetime(token : String) : String?
      offset_datetime(token) || local_time(token) || toml_date_part(token)
    end

    # Offset or local date-time: date, separator (T/t/space), time, then an
    # optional fraction and offset.
    private def offset_datetime(token : String) : String?
      match = token.match(/\A(\d{4}-\d{2}-\d{2})[Tt ](\d{2}):(\d{2}):(\d{2})(\.\d+)?([Zz]|[+-]\d{2}:\d{2})?\z/)
      return unless match
      date = toml_date_part(match[1])
      return unless date
      hour, minute, second = match[2].to_i, match[3].to_i, match[4].to_i
      return unless valid_time?(hour, minute, second)

      micro = fraction_microseconds(match[5]?)
      offset = match[6]?
      offset = "+00:00" if offset && (offset == "Z" || offset == "z")
      text = "#{date}T#{two(hour)}:#{two(minute)}:#{two(second)}#{fraction_text(micro)}"
      text += offset if offset
      text
    end

    private def local_time(token : String) : String?
      match = token.match(/\A(\d{2}):(\d{2}):(\d{2})(\.\d+)?\z/)
      return unless match
      hour, minute, second = match[1].to_i, match[2].to_i, match[3].to_i
      return unless valid_time?(hour, minute, second)
      "#{two(hour)}:#{two(minute)}:#{two(second)}#{fraction_text(fraction_microseconds(match[4]?))}"
    end

    private def valid_time?(hour : Int32, minute : Int32, second : Int32) : Bool
      (0..23).includes?(hour) && (0..59).includes?(minute) && (0..60).includes?(second)
    end

    private def fraction_microseconds(fraction : String?) : Int32
      return 0 unless fraction
      digits = fraction[1..]
      digits = digits[0, 6] if digits.size > 6
      digits.ljust(6, '0').to_i
    end

    private def fraction_text(micro : Int32) : String
      micro == 0 ? "" : ".#{micro.to_s.rjust(6, '0')}"
    end

    private def two(value : Int32) : String
      value.to_s.rjust(2, '0')
    end

    private def toml_integer(token : String) : Int64 | String | Nil
      if match = token.match(/\A[+-]?(0|[1-9](?:_?[0-9])*)\z/)
        digits = match[0].delete('_')
        digits = digits[1..] if digits.starts_with?('+')
        return integer_value(digits.to_big_i)
      end

      base = case token
             when /\A0x[0-9a-fA-F](?:_?[0-9a-fA-F])*\z/ then 16
             when /\A0o[0-7](?:_?[0-7])*\z/             then 8
             when /\A0b[01](?:_?[01])*\z/               then 2
             else
               return
             end
      return integer_value(token[2..].delete('_').to_big_i(base))
    end

    private def integer_value(value : BigInt) : Int64 | String
      if value >= Int64::MIN.to_big_i && value <= Int64::MAX.to_big_i
        value.to_i64
      else
        Krikri.yaml_bigint_marker(value.to_s)
      end
    end

    private def toml_float(token : String) : Float64 | Nil
      case token
      when "inf", "+inf"
        return Float64::INFINITY
      when "-inf"
        return -Float64::INFINITY
      when "nan", "+nan", "-nan"
        return Float64::NAN
      end

      pattern = /\A[+-]?(0|[1-9](?:_?[0-9])*)(\.[0-9](?:_?[0-9])*)?([eE][+-]?[0-9](?:_?[0-9])*)?\z/
      return unless token.matches?(pattern)
      return unless token.includes?('.') || token.includes?('e') || token.includes?('E')
      token.delete('_').to_f?
    end

    # --- strings ----------------------------------------------------------

    private def parse_basic_string : String
      return parse_multiline_string(basic: true) if starts_with?("\"\"\"")
      advance # opening quote

      String.build do |buf|
        loop do
          ch = peek || error("unterminated string")
          case ch
          when '"'
            advance
            break
          when '\\'
            advance
            buf << read_escape(multiline: false)
          when '\n', '\r'
            error("newline in a single-line string")
          else
            buf << ch
            advance
          end
        end
      end
    end

    private def parse_literal_string : String
      return parse_multiline_string(basic: false) if starts_with?("'''")
      advance # opening quote

      String.build do |buf|
        loop do
          ch = peek || error("unterminated string")
          case ch
          when '\''
            advance
            break
          when '\n', '\r'
            error("newline in a single-line string")
          else
            buf << ch
            advance
          end
        end
      end
    end

    private def parse_multiline_string(basic : Bool) : String
      quote = basic ? '"' : '\''
      3.times { advance }
      # A newline immediately after the opening delimiter is trimmed.
      if peek == '\r'
        advance
        advance if peek == '\n'
      elsif peek == '\n'
        advance
      end

      delimiter = quote.to_s * 3
      String.build do |buf|
        loop do
          if starts_with?(delimiter)
            count = 0
            while peek(count) == quote
              count += 1
            end
            # Up to two extra quotes before the closing delimiter are
            # content ("'''x''''" ends with one literal quote).
            (count - 3).times { buf << quote }
            count.times { advance }
            break
          end

          ch = peek || error("unterminated string")
          if !basic
            buf << ch
            advance
          elsif ch == '\\'
            advance
            buf << read_escape(multiline: true)
          elsif ch == '\r'
            advance
            if peek == '\n'
              advance
              buf << '\n'
            end
          else
            buf << ch
            advance
          end
        end
      end
    end

    # The single-character escapes TOML spells in a basic string. \u/\U and
    # the multiline line-ending backslash are handled separately.
    private SIMPLE_ESCAPES = {
      'b'  => "\b",
      't'  => "\t",
      'n'  => "\n",
      'f'  => "\f",
      'r'  => "\r",
      '"'  => "\"",
      '\\' => "\\",
    }

    private def read_escape(multiline : Bool) : String
      ch = peek || error("unterminated escape")
      advance

      if simple = SIMPLE_ESCAPES[ch]?
        return simple
      end

      case ch
      when 'u'
        codepoint(read_hex(4))
      when 'U'
        codepoint(read_hex(8))
      when ' ', '\t', '\r', '\n'
        error("invalid escape") unless multiline
        # A line-ending backslash trims the whitespace that follows it.
        skip_whitespace
        ""
      else
        error("invalid escape: \\#{ch}")
      end
    end

    private def skip_whitespace : Nil
      while (ch = peek) && (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n')
        advance
      end
    end

    private def read_hex(count : Int32) : String
      start = @pos
      count.times do
        ch = peek || error("unterminated unicode escape")
        error("invalid unicode escape") unless ch.ascii_number? || ('a'..'f').includes?(ch) || ('A'..'F').includes?(ch)
        advance
      end
      slice(start, @pos)
    end

    private def codepoint(hex : String) : String
      value = hex.to_i(16)
      if value > 0x10FFFF || (0xD800..0xDFFF).includes?(value)
        error("invalid unicode codepoint")
      end
      value.chr.to_s
    end

    # --- output -----------------------------------------------------------

    private def to_yaml(node : Node) : YAML::Any
      case node
      when ScalarNode
        node.value
      when ArrayNode
        YAML::Any.new(node.items.map { |item| to_yaml(item) })
      when TableNode
        entries = {} of YAML::Any => YAML::Any
        node.entries.each { |key, value| entries[YAML::Any.new(key)] = to_yaml(value) }
        YAML::Any.new(entries)
      else
        error("internal: unknown node")
      end
    end
  end
end
