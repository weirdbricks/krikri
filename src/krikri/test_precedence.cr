module Krikri
  # Jinja parses an `is` test at filter level, so it binds tighter than every
  # binary operator: `'a' + 'b' is string` is `'a' + ('b' is string)`. The
  # hand-rolled evaluators split text on operators first and would test the
  # whole left side, so an expression where the two readings differ has to go
  # to the engine instead (#2963).
  module TestPrecedence
    extend self

    private record Token, text : String, word : Bool, literal : Bool

    TOKEN = /\G(?:\s+|('(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")|(\d+(?:\.\d+)?)|([[:alpha:]_]\w*)|(\*\*|\/\/|==|!=|<=|>=|.))/m

    BINARY = Set{"+", "-", "*", "/", "//", "%", "**", "~", "==", "!=", "<", ">", "<=", ">=", "in"}

    # Words that can never be a test's parenthesis-less argument. Jinja
    # itself only excludes else/or/and; the others are left alone rather
    # than reproducing its "'in' is undefined" reading.
    NOT_ARGUMENT = Set{"else", "or", "and", "in", "not", "is", "if"}

    # Whether *expression* has a test that is itself the operand of a binary
    # operator or a filter.
    def nested?(expression : String) : Bool
      return false unless expression.includes?(" is ")
      tokens = tokenize(expression)
      return false unless tokens

      tokens.each_index.any? { |index| operand?(tokens, index) }
    end

    private def operand?(tokens : Array(Token), index : Int32) : Bool
      return false unless tokens[index].word && tokens[index].text == "is"
      first = operand_start(tokens, index)
      tail = test_end(tokens, index)
      return false unless first && tail
      return true if first > 0 && binary?(tokens[first - 1])
      after = tokens[tail]?
      !!(after && (binary?(after) || after.text == "|" || after.text == "not"))
    end

    # The engine reports a bool operand by the integer it coerces to, and
    # names types by their Crystal classes.
    def python_type_error(message : String) : String
      message = message.sub(/\Aline \d+: /, "")
      if match = message.match(/\Aunsupported operands for \+: (String|Array)\b.* and Int64\z/)
        kind = match[1] == "String" ? "str" : "list"
        return %(can only concatenate #{kind} (not "bool") to #{kind})
      end
      message.sub("argument of type Bool ", "argument of type 'bool' ")
    end

    private def tokenize(expression : String) : Array(Token)?
      tokens = [] of Token
      position = 0
      while position < expression.size
        match = TOKEN.match(expression, position)
        return unless match
        stop = match.end(0)
        if text = match[1]? || match[2]?
          tokens << Token.new(text, false, true)
        elsif text = match[3]?
          tokens << Token.new(text, true, false)
        elsif text = match[4]?
          # An unterminated quote: not an expression to reshape.
          return if text == "'" || text == "\""
          tokens << Token.new(text, false, false)
        end
        position = stop
      end
      tokens
    end

    private def binary?(token : Token) : Bool
      !token.literal && BINARY.includes?(token.text)
    end

    private def opening?(token : Token) : Bool
      !token.literal && (token.text == "(" || token.text == "[" || token.text == "{")
    end

    private def closing?(token : Token) : Bool
      !token.literal && (token.text == ")" || token.text == "]" || token.text == "}")
    end

    private def operand_word?(token : Token) : Bool
      token.literal || (token.word && !{"and", "or", "not", "in", "is", "if", "else"}.includes?(token.text))
    end

    # Index of the bracket matching the one at *index*, scanning in *step*.
    private def matching(tokens : Array(Token), index : Int32, step : Int32) : Int32?
      depth = 0
      while 0 <= index < tokens.size
        depth += 1 if opening?(tokens[index])
        depth -= 1 if closing?(tokens[index])
        return index if depth == 0
        index += step
      end
    end

    # First token of the filter expression (primary, postfixes, filters and
    # a unary sign) that ends just before the `is` at *index*.
    private def operand_start(tokens : Array(Token), index : Int32) : Int32?
      first = index
      while first > 0 && (start = chain_link(tokens, first))
        first = start
      end
      return if first == index
      unary_sign?(tokens, first - 1) ? first - 1 : first
    end

    # Where the chain grows to when the tokens before *first* belong to it.
    private def chain_link(tokens : Array(Token), first : Int32) : Int32?
      previous = first - 1
      token = tokens[previous]
      if closing?(token)
        open = matching(tokens, previous, -1)
        return open unless open && open > 0 && ends_operand?(tokens[open - 1])
        # `name(...)` and `x[...]` continue into what precedes the group.
        chain_link(tokens, open) || open
      elsif operand_word?(token)
        joiner = previous > 0 ? tokens[previous - 1].text : nil
        return previous unless joiner == "." || joiner == "|"
        chain_link(tokens, previous - 1) || previous - 1
      end
    end

    private def ends_operand?(token : Token) : Bool
      operand_word?(token) || closing?(token)
    end

    private def unary_sign?(tokens : Array(Token), index : Int32) : Bool
      return false if index < 0 || !{"-", "+"}.includes?(tokens[index].text)
      index == 0 || !ends_operand?(tokens[index - 1])
    end

    # Index of the token following the test that starts at *index*.
    private def test_end(tokens : Array(Token), index : Int32) : Int32?
      cursor = index + 1
      cursor += 1 if tokens[cursor]?.try(&.text) == "not"
      return unless tokens[cursor]?.try(&.word)
      while attribute?(tokens, cursor)
        cursor += 2
      end
      argument = tokens[cursor + 1]?
      return cursor + 1 unless argument && argument?(argument)
      argument_end(tokens, cursor + 1).try(&.+(1))
    end

    private def argument?(token : Token) : Bool
      opening?(token) || token.literal || (token.word && !NOT_ARGUMENT.includes?(token.text))
    end

    private def attribute?(tokens : Array(Token), cursor : Int32) : Bool
      tokens[cursor + 1]?.try(&.text) == "." && !!tokens[cursor + 2]?.try(&.word)
    end

    # Last token of the parenthesis-less or grouped argument at *cursor*.
    private def argument_end(tokens : Array(Token), cursor : Int32) : Int32?
      return matching(tokens, cursor, 1) if opening?(tokens[cursor])
      loop do
        following = tokens[cursor + 1]?.try(&.text)
        if attribute?(tokens, cursor)
          cursor += 2
        elsif (following == "(" || following == "[") && (close = matching(tokens, cursor + 1, 1))
          cursor = close
        else
          return cursor
        end
      end
    end
  end
end
