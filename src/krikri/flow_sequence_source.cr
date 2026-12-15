module Krikri
  # The item layout of a YAML FLOW sequence (`[a, "b", [c]]`) read from the
  # raw source lines. ansible-core labels a failing conditional clause with
  # that ITEM's own token, while the source carries the whole sequence as
  # ONE node - a locator that only knows the value token reports the `[`,
  # one column left of the item (issue #2901). Both the `when:`-style scan
  # (which matches the failing clause's TEXT) and assert's `that:` scan
  # (which picks the failing item by INDEX) work from this list.
  module FlowSequenceSource
    # One top-level item: its 0-based line index, the 1-based column of its
    # first character, and its source text with YAML's folded line breaks
    # applied.
    alias Item = {Int32, Int32, String}

    # Every top-level item of the sequence whose opening `[` sits at
    # `value_start` (a 0-based index) in line `key_idx`. Empty when the
    # sequence's text is unreadable (its bracket never balances) or it
    # holds no items (`[]`).
    def self.items(lines : Array(String), key_idx : Int32, value_start : Int32) : Array(Item)
      Scanner.new(lines, key_idx, value_start).scan
    end

    # A single walk over the sequence's characters, tracking quotes and
    # nesting so a comma inside a quoted item (or a nested flow collection)
    # separates nothing.
    private class Scanner
      @items = [] of Item
      @quote : Char? = nil
      @escaped = false
      @depth = 0
      @brace_depth = 0
      @item_line = -1
      @item_column = 0
      @item = String::Builder.new

      def initialize(@lines : Array(String), @key_idx : Int32, @value_start : Int32)
      end

      def scan : Array(Item)
        (@key_idx...@lines.size).each do |line_idx|
          text = @lines[line_idx]
          offset = line_idx == @key_idx ? @value_start : 0
          while offset < text.size
            return @items if consume(text[offset], line_idx, offset)
            offset += 1
          end
          @item << ' ' if @item_line >= 0
        end
        @items
      end

      # True once the sequence's closing bracket has been reached.
      private def consume(ch : Char, line_idx : Int32, offset : Int32) : Bool
        if open = @quote
          consume_quoted(ch, open)
        elsif ch == '"' || ch == '\''
          @quote = ch
          @escaped = false
          start_item(line_idx, offset)
          @item << ch
        elsif ch == '['
          @depth += 1
          unless @depth == 1
            start_item(line_idx, offset)
            @item << ch
          end
        elsif ch == ']'
          return close_sequence
        elsif ch == '{'
          @brace_depth += 1
          start_item(line_idx, offset)
          @item << ch
        elsif ch == '}'
          @brace_depth -= 1
          @item << ch
        elsif separator?(ch)
          append_item
          @item_line = -1
          @item = String::Builder.new
        else
          consume_plain(ch, line_idx, offset)
        end
        false
      end

      private def consume_quoted(ch : Char, open : Char) : Nil
        @item << ch
        if open == '"' && ch == '\\'
          @escaped = !@escaped
          return
        end
        @quote = nil if ch == open && !@escaped
        @escaped = false
      end

      private def consume_plain(ch : Char, line_idx : Int32, offset : Int32) : Nil
        if @item_line >= 0
          @item << ch
        elsif !ch.ascii_whitespace?
          start_item(line_idx, offset)
          @item << ch
        end
      end

      # A top-level comma (not inside a quoted item, a nested sequence or a
      # flow mapping) ends the current item.
      private def separator?(ch : Char) : Bool
        ch == ',' && @depth == 1 && @brace_depth == 0
      end

      private def close_sequence : Bool
        @depth -= 1
        return true if @depth < 0
        unless @depth == 0
          @item << ']'
          return false
        end
        append_item
        true
      end

      private def start_item(line_idx : Int32, offset : Int32) : Nil
        return unless @item_line < 0
        @item_line = line_idx
        @item_column = offset + 1
      end

      private def append_item : Nil
        return if @item_line < 0
        @items << {@item_line, @item_column, @item.to_s}
      end
    end
  end
end
