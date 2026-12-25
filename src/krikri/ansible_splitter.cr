require "./unicode_names_data"

module Krikri
  # ansible-core's argument splitting and quote removal, ported from
  # ansible/parsing/splitter.py (split_args, parse_kv, join_args,
  # _decode_escapes, _get_quote_state, _count_jinja2_blocks) and
  # ansible/parsing/quoting.py (unquote). Every lookup that reads a
  # `key=value` term (sequence, csvfile, password) and every comma list
  # that is unquoted item by item (config's list type, merge_variables)
  # goes through here, so the escape, quote and jinja rules cannot drift
  # between copies.
  module AnsibleSplitter
    # AnsibleParserError: raised for an unbalanced quote or jinja2 block.
    class ParserError < Exception
    end

    # _decode_escapes' escape table: the single-character forms of the
    # `\\[\\'"abfnrtv]` alternative in ansible's regex.
    SIMPLE_ESCAPES = {
      '\\' => '\\',
      '\'' => '\'',
      '"'  => '"',
      'a'  => 0x07.unsafe_chr,
      'b'  => 0x08.unsafe_chr,
      'f'  => 0x0c.unsafe_chr,
      'n'  => '\n',
      'r'  => '\r',
      't'  => '\t',
      'v'  => 0x0b.unsafe_chr,
    }

    # ansible.parsing.quoting.unquote: one matching pair of quotes is
    # removed, unless the closing quote is backslash-escaped.
    def self.unquote(data : String) : String
      quoted?(data) ? data[1..-2] : data
    end

    private def self.quoted?(data : String) : Bool
      return false unless data.size > 1
      first = data[0]
      first == data[-1] && (first == '"' || first == '\'') && data[-2] != '\\'
    end

    # join_args: tokens are joined with one space, except that nothing is
    # added before the first token or after a token ending in a newline.
    def self.join_args(parts : Array(String)) : String
      result = ""
      parts.each do |part|
        result = result.empty? || result.ends_with?('\n') ? result + part : "#{result} #{part}"
      end
      result
    end

    # _decode_escapes: \U, \u, \x, \N{name} and the single-character
    # escapes are decoded; anything else (including \=) stays as written.
    # A sequence Python would refuse to decode (a surrogate or out-of-range
    # code point, an unknown \N{name}) is left as written rather than
    # raised.
    def self.decode_escapes(text : String) : String
      return text unless text.includes?('\\')
      chars = text.chars
      String.build do |io|
        index = 0
        while index < chars.size
          if escape = decode_escape_at(chars, index)
            io << escape[0]
            index += escape[1]
          else
            io << chars[index]
            index += 1
          end
        end
      end
    end

    # The escape starting at *index*, as {decoded char, characters used},
    # or nil when no escape of ansible's regex starts there.
    private def self.decode_escape_at(chars : Array(Char), index : Int32) : {Char, Int32}?
      return nil unless chars[index] == '\\' && index + 1 < chars.size
      case marker = chars[index + 1]
      when 'U' then hex_escape(chars, index, 8)
      when 'u' then hex_escape(chars, index, 4)
      when 'x' then hex_escape(chars, index, 2)
      when 'N' then named_escape(chars, index)
      else
        SIMPLE_ESCAPES[marker]?.try { |char| {char, 2} }
      end
    end

    private def self.hex_escape(chars : Array(Char), index : Int32, digits : Int32) : {Char, Int32}?
      start = index + 2
      return nil if start + digits > chars.size
      hex = String.build { |io| chars[start, digits].each { |char| io << char } }
      return nil unless hex.matches?(/\A[0-9a-fA-F]+\z/)
      codepoint = hex.to_i(16)
      return nil if codepoint > 0x10FFFF || (0xD800 <= codepoint <= 0xDFFF)
      {codepoint.unsafe_chr, digits + 2}
    end

    private def self.named_escape(chars : Array(Char), index : Int32) : {Char, Int32}?
      return nil unless chars[index + 2]? == '{'
      close = (index + 3...chars.size).find { |position| chars[position] == '}' }
      return nil if close.nil? || close == index + 3
      name = String.build { |io| chars[(index + 3)...close].each { |char| io << char } }
      codepoint = Krikri::UnicodeNames.lookup(name)
      return nil unless codepoint
      {codepoint.unsafe_chr, close - index + 1}
    end

    # split_args: split on whitespace, but keep together what a space
    # inside quotes or a jinja2 block broke apart (the quotes stay in the
    # token; parse_kv unquotes the value afterwards). A backslash on its
    # own outside quotes is a line continuation and is dropped. Kept as
    # one method, mirroring splitter.py's loop, so it reads line by line
    # against the original.
    def self.split_args(args : String) : Array(String) # ameba:disable Metrics/CyclomaticComplexity
      return [] of String if args.empty?

      params = [] of String
      quote_char : Char? = nil
      print_depth = 0
      block_depth = 0
      comment_depth = 0

      items = args.split('\n')
      items.each_with_index do |item, itemidx|
        line_continuation = false
        item.split(' ').each_with_index do |token, idx|
          if token.empty? && idx != 0
            params << "" if params.empty?
            params[-1] += " "
            next
          end

          if token == "\\" && quote_char.nil?
            line_continuation = true
            next
          end

          was_inside_quotes = !quote_char.nil?
          quote_char = quote_state(token, quote_char)
          inside_quotes = !quote_char.nil?
          in_jinja = print_depth > 0 || block_depth > 0 || comment_depth > 0
          appended = false

          if inside_quotes && !was_inside_quotes && !in_jinja
            params << token
            appended = true
          elsif in_jinja || inside_quotes || was_inside_quotes
            params << "" if params.empty?
            if idx == 0 && was_inside_quotes
              params[-1] += token
            else
              params[-1] += (idx > 0 ? " " : "") + token
            end
            appended = true
          end

          previous = print_depth
          print_depth = block_depth_after(token, print_depth, "{{", "}}")
          if print_depth != previous && !appended
            params << token
            appended = true
          end

          previous = block_depth
          block_depth = block_depth_after(token, block_depth, "{%", "%}")
          if block_depth != previous && !appended
            params << token
            appended = true
          end

          previous = comment_depth
          comment_depth = block_depth_after(token, comment_depth, "{#", "#}")
          if comment_depth != previous && !appended
            params << token
            appended = true
          end

          if print_depth == 0 && block_depth == 0 && comment_depth == 0 &&
             !inside_quotes && !appended && !token.empty?
            params << token
          end
        end

        if items.size > 1 && itemidx != items.size - 1 && !line_continuation
          params << "" if params.empty?
          params[-1] += "\n"
        end
      end

      if print_depth > 0 || block_depth > 0 || comment_depth > 0 || !quote_char.nil?
        raise ParserError.new(
          "failed at splitting arguments, either an unbalanced jinja2 block or quotes: #{args}")
      end
      params
    end

    # parse_kv: each split_args token that holds an unescaped '=' (not at
    # position 0) becomes `key=value` with the key stripped and the value
    # stripped and unquoted; every other token is a raw parameter, joined
    # into `_raw_params` from its original text. A token whose only '='
    # signs are escaped is raw too, with the escapes removed.
    def self.parse_kv(args : String) : Hash(String, String)
      options = Hash(String, String).new
      raw_params = [] of String
      split_args(args).each do |original|
        token = decode_escapes(original)
        if token.includes?('=')
          if (position = unescaped_equals(token))
            options[token[0...position].strip] = unquote(token[(position + 1)..].strip)
          else
            raw_params << token.gsub("\\=", "=")
          end
        else
          raw_params << original
        end
      end
      options["_raw_params"] = join_args(raw_params) unless raw_params.empty?
      options
    end

    # The first '=' past position 0 that is not preceded by a backslash.
    private def self.unescaped_equals(token : String) : Int32?
      position = 0
      while (found = token.index('=', position + 1))
        return found if found > 0 && token[found - 1] != '\\'
        position = found
      end
      nil
    end

    # _get_quote_state: the quote character still open after *token*,
    # where a quote preceded by a backslash does not count.
    private def self.quote_state(token : String, quote_char : Char?) : Char?
      previous : Char? = nil
      token.each_char do |current|
        if (current == '"' || current == '\'') && previous != '\\'
          if quote_char.nil?
            quote_char = current
          elsif current == quote_char
            quote_char = nil
          end
        end
        previous = current
      end
      quote_char
    end

    # _count_jinja2_blocks: the nesting depth after *token*, moved by the
    # difference between its openers and closers (never below zero).
    private def self.block_depth_after(token : String, depth : Int32, opener : String, closer : String) : Int32
      opened = occurrences(token, opener)
      closed = occurrences(token, closer)
      return depth if opened == closed
      Math.max(depth + opened - closed, 0)
    end

    # Non-overlapping occurrences, as Python's str.count counts them.
    private def self.occurrences(text : String, needle : String) : Int32
      count = 0
      position = 0
      while (found = text.index(needle, position))
        count += 1
        position = found + needle.size
      end
      count
    end
  end
end
