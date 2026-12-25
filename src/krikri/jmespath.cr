require "json"
require "./py_dump"

module Krikri
  # A JMESPath query engine backing the `json_query` filter (Ansible's own filter from `community.general`, commonly reachable as
  # a bare name). Implemented here rather than vendored: the Crystal
  # ecosystem has no maintained JMESPath shard, so this is a from-scratch
  # recursive-descent parser + evaluator over JSON::Any.
  #
  # Supported grammar (per the JMESPath specification):
  # - field access (`foo`, `foo.bar`, quoted `"a-b"`)
  # - the current node `@` and JSON literals in backticks (`` `42` ``)
  # - index `[0]` (negative ok) and slices `[1:10:2]`
  # - wildcards `[*]`/`.*`, list flattening `[]`, filters `[?expr]`
  # - multi-select lists `[a, b]` and hashes `{k: v}`
  # - pipe `|`, and/or/not (`&&`, `||`, `!`), comparisons
  #   (`==`, `!=`, `<`, `<=`, `>`, `>=`)
  # - expression references `&expr` for the by/map functions
  # - functions: length, keys, values, type, not_null, to_string,
  #   to_number, to_array, abs, ceil, floor, avg, sum, min, max, min_by,
  #   max_by, sort, sort_by, reverse, join, contains, starts_with,
  #   ends_with, map, merge
  #
  # Projection semantics follow the spec's observable behavior: a
  # wildcard/flatten/filter produces a projection, and a field access /
  # index / slice applied to a projection maps over its elements, dropping
  # `null` results. Syntactically invalid expressions raise
  # `JMESPath::Error` (Ansible's json_query fails the task on an
  # unparseable expression too).
  module JMESPath
    class Error < Exception; end

    # An expression that ends mid-way (the parser hit EOF where another
    # token was required). Raised as its own type so the wrapper can apply
    # jmespath.py's canned incomplete-expression shape instead of callers
    # sniffing the EOF token's empty text out of the message (UF-004).
    class IncompleteExpressionError < Error; end

    # A jmespath.py JMESPathError that is not a ParseError (a type, arity or
    # unknown-function failure): its message carries no "Invalid jmespath
    # expression:" prefix, so the wrapper prints it bare.
    class PlainError < Error; end

    # A Python exception jmespath.py lets escape as a TypeError (`search in
    # subject` on a non-string needle). community.general's plugin prints
    # it under its own "Error in jmespath.search" heading.
    class PythonError < Error; end

    # A json_query filter failure whose message is already worded the way
    # community.general's plugin wrapper prints it (JMESPathError in
    # json_query filter plugin: ...). Callers wrap this with the
    # community.general.json_query plugin name.
    class QueryError < Exception; end

    NULL = JSON::Any.new(nil)

    # Per-node Python class provenance for the values the evaluator sees.
    # community.general's json_query patches jmespath's accepted type names
    # for _AnsibleTaggedStr/_AnsibleLazyTemplateList/_AnsibleLazyTemplateDict,
    # but jmespath.py still uses type(value).__name__ against its static type
    # map: tagged scalars/lazy containers read "unknown" and fail numeric
    # signatures/subtypes, while literals and filter results stay plain.
    # Issue #3511.
    class TagNode
      getter? tagged : Bool
      getter items : Array(TagNode)?
      getter fields : Hash(String, TagNode)?
      # Dict keys from YAML/CLI vars are _AnsibleTaggedStr too, while keys of
      # a literal or from_json dict stay plain str. Kept apart from #tagged?:
      # every container crossing Jinja is a lazy template class, but its keys
      # and leaves keep their source's tag (issue #3511).
      getter? keys_tagged : Bool

      def initialize(@tagged : Bool, @items : Array(TagNode)? = nil,
                     @fields : Hash(String, TagNode)? = nil,
                     @keys_tagged : Bool = false)
      end

      def self.from_json(value : JSON::Any, tagged : Bool) : TagNode
        case raw = value.raw
        when Array
          TagNode.new(tagged, items: raw.map { |item| from_json(item, tagged) })
        when Hash
          fields = Hash(String, TagNode).new
          raw.each { |key, item| fields[key] = from_json(item, tagged) }
          TagNode.new(tagged, fields: fields, keys_tagged: tagged)
        when Nil, Bool
          TagNode.new(false)
        else
          TagNode.new(tagged)
        end
      end

      def self.plain(value : JSON::Any) : TagNode
        from_json(value, false)
      end

      def at(index : Int32) : TagNode
        @items.try { |items| items[index]? } || TagNode.new(false)
      end

      def at_key(key : String) : TagNode
        @fields.try { |fields| fields[key]? } || TagNode.new(false)
      end
    end

    # Applies a JMESPath expression to *data*, returning the result.
    def self.evaluate(expression : String, data : JSON::Any, root_tagged : Bool = false) : JSON::Any
      evaluate(expression, data, TagNode.from_json(data, root_tagged))
    end

    def self.evaluate(expression : String, data : JSON::Any, tags : TagNode) : JSON::Any
      tokens = Tokenizer.new(expression).tokenize
      parser = Parser.new(tokens, expression)
      ast = parser.parse_expression
      parser.expect_end
      Evaluator.new.eval(ast, data, tags)
    end

    # Applies a JMESPath expression to *data* with the `json_query`
    # filter's task-failure semantics: any engine error (parse or
    # evaluation) is re-raised wrapped in the filter-style message.
    #
    # The hand-rolled FilterEngine path passes only JSON::Any and defaults to
    # tagged data; the krikri-jinja registration converts the AnsibleValue
    # tag tree so vars/filter/from_json provenance survives (issue #3511).
    def self.evaluate_json_query(expression : String, data : JSON::Any, root_tagged : Bool = true) : JSON::Any
      evaluate_json_query(expression, data, TagNode.from_json(data, root_tagged))
    end

    def self.evaluate_json_query(expression : String, data : JSON::Any, tags : TagNode) : JSON::Any
      if expression.empty?
        raise QueryError.new("JMESPathError in json_query filter plugin:\nInvalid JMESPath expression: cannot be empty.")
      end
      evaluate(expression, data, tags)
    rescue IncompleteExpressionError
      raise QueryError.new("JMESPathError in json_query filter plugin:\n#{incomplete_expression_detail(expression)}")
    rescue ex : PlainError
      raise QueryError.new("JMESPathError in json_query filter plugin:\n#{ex.message}")
    rescue ex : PythonError
      raise QueryError.new("Error in jmespath.search in json_query filter plugin:\n#{ex.message}")
    rescue ex : Error
      raise QueryError.new("JMESPathError in json_query filter plugin:\n#{ansible_error_detail(ex.message || "")}")
    end

    # jmespath.py's text for an expression that ends mid-way (verified vs
    # jmespath 1.0.1 + ansible-core 2.21.6, UF-004): the expression is
    # truncated-inspected and a caret underlines its end position -
    # "Invalid jmespath expression: Incomplete expression:\n\"[\"\n  ^".
    def self.incomplete_expression_detail(expression : String) : String
      "Invalid jmespath expression: Incomplete expression:\n" \
      "#{expression.inspect}\n#{" " * (expression.size + 1)}^"
    end

    # Prefixes an engine error message with jmespath.py's wording unless it
    # already carries it (parse errors raise with the prefix in place).
    def self.ansible_error_detail(message : String) : String
      return message if message.starts_with?("Invalid jmespath expression:") ||
                        message.starts_with?("Invalid JMESPath expression:")
      "Invalid jmespath expression: #{message}"
    end

    # ------------------------------------------------------------------
    # Tokenizer
    # ------------------------------------------------------------------
    enum TokenKind
      Identifier; QuotedIdent; StringLit; RawLit; Number
      Dot; Star; LBracket; RBracket; LBrace; RBrace; LParen; RParen
      Pipe; PipePipe; Comma; Colon; At; Bang; Amp; Question; Lt; Gt; Le; Ge; Eq; Ne; AndAnd
      Eof
    end

    struct Token
      getter kind : TokenKind
      getter text : String
      getter start : Int32
      getter jmes_type : String
      getter jmes_value : String

      def initialize(@kind : TokenKind, @text : String, @start : Int32,
                     @jmes_type : String, @jmes_value : String); end
    end

    class Tokenizer
      def initialize(@input : String); end

      def tokenize : Array(Token)
        tokens = [] of Token
        chars = @input.chars
        i = 0
        while i < chars.size
          char = chars[i]
          case char
          when .whitespace? then i += 1
          when '.'          then emit(tokens, TokenKind::Dot, ".", i, "dot"); i += 1
          when '*'          then emit(tokens, TokenKind::Star, "*", i, "star"); i += 1
          when '['
            next_char = i + 1 < chars.size ? chars[i + 1] : nil
            jtype, jvalue = case next_char
                            when ']' then {"flatten", "[]"}
                            when '?' then {"filter", "[?"}
                            else          {"lbracket", "["}
                            end
            emit(tokens, TokenKind::LBracket, "[", i, jtype, jvalue)
            i += 1
          when ']' then emit(tokens, TokenKind::RBracket, "]", i, "rbracket"); i += 1
          when '{' then emit(tokens, TokenKind::LBrace, "{", i, "lbrace"); i += 1
          when '}' then emit(tokens, TokenKind::RBrace, "}", i, "rbrace"); i += 1
          when '(' then emit(tokens, TokenKind::LParen, "(", i, "lparen"); i += 1
          when ')' then emit(tokens, TokenKind::RParen, ")", i, "rparen"); i += 1
          when ',' then emit(tokens, TokenKind::Comma, ",", i, "comma"); i += 1
          when ':' then emit(tokens, TokenKind::Colon, ":", i, "colon"); i += 1
          when '@' then emit(tokens, TokenKind::At, "@", i, "current"); i += 1
          when '?'
            # jmespath.py's lexer only knows '?' as the second character of
            # its '[?' filter token; a standalone '?' is an unknown token.
            if i > 0 && chars[i - 1] == '['
              emit(tokens, TokenKind::Question, "?", i, "filter")
              i += 1
            else
              raise lexer_error(i, "?", "Unknown token ?")
            end
          when '<'
            if i + 1 < chars.size && chars[i + 1] == '='
              emit(tokens, TokenKind::Le, "<=", i, "lte"); i += 2
            else
              emit(tokens, TokenKind::Lt, "<", i, "lt"); i += 1
            end
          when '>'
            if i + 1 < chars.size && chars[i + 1] == '='
              emit(tokens, TokenKind::Ge, ">=", i, "gte"); i += 2
            else
              emit(tokens, TokenKind::Gt, ">", i, "gt"); i += 1
            end
          when '!'
            if i + 1 < chars.size && chars[i + 1] == '='
              emit(tokens, TokenKind::Ne, "!=", i, "ne"); i += 2
            else
              emit(tokens, TokenKind::Bang, "!", i, "not"); i += 1
            end
          when '='
            if i + 1 < chars.size && chars[i + 1] == '='
              emit(tokens, TokenKind::Eq, "==", i, "eq"); i += 2
            else
              raise lexer_error(i, "=", "Unknown token '='")
            end
          when '|'
            if i + 1 < chars.size && chars[i + 1] == '|'
              emit(tokens, TokenKind::PipePipe, "||", i, "or"); i += 2
            else
              emit(tokens, TokenKind::Pipe, "|", i, "pipe"); i += 1
            end
          when '&'
            if i + 1 < chars.size && chars[i + 1] == '&'
              emit(tokens, TokenKind::AndAnd, "&&", i, "and"); i += 2
            else
              emit(tokens, TokenKind::Amp, "&", i, "expref"); i += 1
            end
          when '\'', '"'
            string, next_i = read_quoted(chars, i)
            # jmespath.py semantics: single-quoted is a STRING LITERAL
            # (`contains(@, 'ell')`), double-quoted is a QUOTED
            # IDENTIFIER (`"weird-key"` names a field) - different token
            # kinds, different parse results.
            if char == '\''
              emit(tokens, TokenKind::StringLit, string, i, "literal", string)
            else
              emit(tokens, TokenKind::QuotedIdent, string, i, "quoted_identifier", string)
            end
            i = next_i
          when '`'
            raw, next_i = read_raw(chars, i)
            emit(tokens, TokenKind::RawLit, raw, i, "literal", literal_token_value(raw))
            i = next_i
          when '-', '0'..'9'
            number, next_i = read_number(chars, i)
            emit(tokens, TokenKind::Number, number, i, "number", normalize_int_token(number))
            i = next_i
          else
            if char.ascii_letter? || char == '_'
              start = i
              while i < chars.size && (chars[i].ascii_alphanumeric? || chars[i] == '_')
                i += 1
              end
              text = chars[start...i].join
              emit(tokens, TokenKind::Identifier, text, start, "unquoted_identifier", text)
            else
              raise lexer_error(i, char.to_s, "Unknown token #{char}")
            end
          end
        end
        tokens << Token.new(TokenKind::Eof, "", chars.size, "eof", "")
        tokens
      end

      private def emit(tokens : Array(Token), kind : TokenKind, text : String, start : Int32,
                       jmes_type : String, jmes_value : String = text) : Nil
        tokens << Token.new(kind, text, start, jmes_type, jmes_value)
      end

      private def lexer_error(position : Int32, _value : String, message : String) : PlainError
        PlainError.new("Bad jmespath expression: #{message}:\n#{@input}\n#{" " * position}^")
      end

      private def read_quoted(chars, start) : {String, Int32}
        quote = chars[start]
        i = start + 1
        result = String::Builder.new
        if quote == '\''
          # jmespath.py's raw string literal only unescapes \' - every other
          # backslash stays as written.
          while i < chars.size && chars[i] != '\''
            if chars[i] == '\\'
              if i + 1 >= chars.size
                raise lexer_error(start, @input[start..], "Unclosed ' delimiter")
              end
              if chars[i + 1] == '\''
                result << '\''
              else
                result << '\\' << chars[i + 1]
              end
              i += 2
            else
              result << chars[i]
              i += 1
            end
          end
          raise lexer_error(start, @input[start..], "Unclosed ' delimiter") if i >= chars.size
          {result.to_s, i + 1}
        else
          while i < chars.size
            if chars[i] == '\\'
              i += 2
            elsif chars[i] == '"'
              break
            else
              i += 1
            end
          end
          raise lexer_error(start, @input[start..], "Unclosed \" delimiter") if i >= chars.size
          raw = chars[start..i].join
          begin
            {JSON.parse(raw).as_s, i + 1}
          rescue JSON::ParseException
            raise lexer_error(start, @input[start..], "Invalid \\escape")
          end
        end
      end

      private def read_raw(chars, start) : {String, Int32}
        i = start + 1
        result = String::Builder.new
        while i < chars.size && chars[i] != '`'
          if chars[i] == '\\'
            if i + 1 >= chars.size
              raise lexer_error(start, @input[start..], "Unclosed ` delimiter")
            end
            if chars[i + 1] == '`'
              result << '`'
            else
              result << '\\' << chars[i + 1]
            end
            i += 2
          else
            result << chars[i]
            i += 1
          end
        end
        raise lexer_error(start, @input[start..], "Unclosed ` delimiter") if i >= chars.size
        {result.to_s.strip, i + 1}
      end

      private def read_number(chars, start) : {String, Int32}
        i = start
        if chars[i] == '-'
          unless i + 1 < chars.size && chars[i + 1].ascii_number?
            raise lexer_error(i, "-", "Unknown token '-'")
          end
          i += 1
        end
        while i < chars.size && chars[i].ascii_number?
          i += 1
        end
        {chars[start...i].join, i}
      end

      private def normalize_int_token(text : String) : String
        negative = text.starts_with?('-')
        digits = negative ? text[1..] : text
        digits = digits.lstrip('0')
        digits = "0" if digits.empty?
        negative && digits != "0" ? "-#{digits}" : digits
      end

      private def literal_token_value(text : String) : String
        parsed = begin
          JSON.parse(text)
        rescue JSON::ParseException
          JSON.parse(text.to_json)
        end
        case v = parsed.raw
        when Nil    then "None"
        when Bool   then v ? "True" : "False"
        when String then v
        else             parsed.to_json
        end
      end
    end

    # ------------------------------------------------------------------
    # AST
    # ------------------------------------------------------------------
    abstract class Node; end

    class Current < Node; end

    class Field < Node
      getter name : String

      def initialize(@name : String); end
    end

    class Literal < Node
      getter value : JSON::Any

      def initialize(@value : JSON::Any); end
    end

    class SubExpression < Node
      getter left : Node, right : Node

      def initialize(@left : Node, @right : Node); end
    end

    class Index < Node
      getter left : Node, index : Int64

      def initialize(@left : Node, @index : Int64); end
    end

    class Slice < Node
      getter left : Node, start : Int64?, stop : Int64?, step : Int64

      def initialize(@left : Node, @start : Int64?, @stop : Int64?, @step : Int64); end
    end

    class Wildcard < Node
      getter left : Node?

      def initialize(@left : Node?); end
    end

    class Flatten < Node
      getter left : Node

      def initialize(@left : Node); end
    end

    class Filter < Node
      getter left : Node, condition : Node

      def initialize(@left : Node, @condition : Node); end
    end

    class MultiSelectList < Node
      getter left : Node?, items : Array(Node)

      def initialize(@left : Node?, @items : Array(Node)); end
    end

    class MultiSelectHash < Node
      getter left : Node?, entries : Array(Tuple(String, Node))

      def initialize(@left : Node?, @entries : Array(Tuple(String, Node))); end
    end

    class Pipe < Node
      getter left : Node, right : Node

      def initialize(@left : Node, @right : Node); end
    end

    class FunctionCall < Node
      getter name : String, args : Array(Node)

      def initialize(@name : String, @args : Array(Node)); end
    end

    class Comparison < Node
      getter op : String, left : Node, right : Node

      def initialize(@op : String, @left : Node, @right : Node); end
    end

    class AndOp < Node
      getter left : Node, right : Node

      def initialize(@left : Node, @right : Node); end
    end

    class OrOp < Node
      getter left : Node, right : Node

      def initialize(@left : Node, @right : Node); end
    end

    class NotOp < Node
      getter expr : Node

      def initialize(@expr : Node); end
    end

    class ExpRef < Node
      getter expr : Node

      def initialize(@expr : Node); end
    end

    # ------------------------------------------------------------------
    # Parser - recursive descent over the token stream, precedence per
    # the JMESPath grammar (pipe lowest, then or, then and, then unary).
    # ------------------------------------------------------------------
    class Parser
      def initialize(@tokens : Array(Token), @source : String); end

      def parse_expression : Node
        parse_pipe
      end

      def expect_end : Nil
        return if peek.kind == TokenKind::Eof
        token = peek
        parse_error_at(token, "Unexpected token: #{token.jmes_value}")
      end

      private def peek : Token
        @tokens[0]
      end

      private def peek_at(offset : Int32) : Token
        @tokens[offset]? || @tokens.last
      end

      private def advance : Token
        token = @tokens.shift
        token
      end

      private def accept(kind : TokenKind) : Token?
        return nil unless peek.kind == kind
        advance
      end

      private def expect(kind : TokenKind, jmes_type : String) : Token
        token = peek
        unless token.kind == kind
          incomplete_error if token.kind == TokenKind::Eof
          parse_error_at(token, "Expecting: #{jmes_type}, got: #{token.jmes_type}")
        end
        advance
        token
      end

      private def incomplete_error : NoReturn
        raise IncompleteExpressionError.new(JMESPath.incomplete_expression_detail(@source))
      end

      private def parse_error_at(token : Token, reason : String) : NoReturn
        parse_error_at(token.start, token.jmes_value, token.jmes_type, reason)
      end

      private def parse_error_at(position : Int32, value : String, jmes_type : String, reason : String) : NoReturn
        raise PlainError.new("#{reason}: Parse error at column #{position}, token \"#{value}\" (#{jmes_type.upcase}), for expression:\n\"#{@source}\"\n#{" " * (position + 1)}^")
      end

      private def parse_pipe : Node
        left = parse_or
        while accept(TokenKind::Pipe)
          left = Pipe.new(left, parse_or)
        end
        left
      end

      private def parse_or : Node
        left = parse_and
        while accept(TokenKind::PipePipe)
          left = OrOp.new(left, parse_and)
        end
        left
      end

      private def parse_and : Node
        left = parse_comparison
        while accept(TokenKind::AndAnd)
          left = AndOp.new(left, parse_comparison)
        end
        left
      end

      # Comparison operators bind tighter than &&/|| but looser than
      # field/pipe chains - `a.b == `1` && c < `2`` groups as
      # `((a.b == `1`) && (c < `2`))`.
      private def parse_comparison : Node
        left = parse_unary
        op = peek_comparison_op
        return left unless op

        advance
        Comparison.new(op, left, parse_unary)
      end

      private def peek_comparison_op : String?
        case peek.kind
        when TokenKind::Eq then "=="
        when TokenKind::Ne then "!="
        when TokenKind::Lt then "<"
        when TokenKind::Le then "<="
        when TokenKind::Gt then ">"
        when TokenKind::Ge then ">="
        end
      end

      private def parse_unary : Node
        if accept(TokenKind::Bang)
          return NotOp.new(parse_unary)
        end
        if accept(TokenKind::Amp)
          return ExpRef.new(parse_chain)
        end
        parse_chain
      end

      private def parse_chain : Node
        node = parse_primary
        loop do
          if accept(TokenKind::Dot)
            if accept(TokenKind::Star)
              node = Wildcard.new(node)
            elsif peek.kind == TokenKind::LBrace
              node = parse_multiselect_hash(node)
            elsif peek.kind == TokenKind::LBracket
              bracket = peek
              if bracket.jmes_type == "flatten" || bracket.jmes_type == "filter"
                parse_error_at(bracket, "Expecting: ['quoted_identifier', 'unquoted_identifier', 'lbracket', 'lbrace'], got: #{bracket.jmes_type}")
              end
              node = parse_multiselect_list(node)
            else
              token = peek
              case token.kind
              when TokenKind::Identifier, TokenKind::QuotedIdent
                advance
                if token.kind == TokenKind::QuotedIdent && peek.kind == TokenKind::LParen
                  parse_error_at(0, "(", "lparen", "Quoted identifier not allowed for function names.")
                end
                if token.kind == TokenKind::Identifier && peek.kind == TokenKind::LParen
                  # jmespath.py parses `expr.join('/', @)` as a chained
                  # function call: the '(' after a plain identifier turns
                  # it into a function name, and the left expression only
                  # supplies the value the function's `@` sees (ansible's
                  # json_query accepts this form; the JMESPath spec does
                  # not cover it).
                  node = SubExpression.new(node, FunctionCall.new(token.text, parse_function_args))
                else
                  node = SubExpression.new(node, Field.new(token.text))
                end
              else
                # jmespath.py reports EOF here as a ParseError (dot RHS),
                # not an IncompleteExpressionError.
                parse_error_at(token, "Expecting: ['quoted_identifier', 'unquoted_identifier', 'lbracket', 'lbrace'], got: #{token.jmes_type}")
              end
            end
          elsif peek.kind == TokenKind::LBracket
            node = parse_bracket(node)
          else
            break
          end
        end
        node
      end

      private def parse_primary : Node
        token = peek
        case token.kind
        when TokenKind::At
          advance
          Current.new
        when TokenKind::Star
          advance
          Wildcard.new(nil)
        when TokenKind::RawLit
          Literal.new(parse_raw_literal(advance.text))
        when TokenKind::LParen
          advance
          node = parse_expression
          expect(TokenKind::RParen, "rparen")
          node
        when TokenKind::LBracket
          parse_primary_bracket
        when TokenKind::LBrace
          parse_multiselect_hash(nil)
        when TokenKind::Identifier
          name = advance.text
          if peek.kind == TokenKind::LParen
            FunctionCall.new(name, parse_function_args)
          else
            Field.new(name)
          end
        when TokenKind::StringLit
          # Single-quoted in expression position: a string LITERAL
          # (jmespath.py's `literal` token). Double-quoted is a quoted
          # IDENTIFIER (below) - the two tokenize differently.
          Literal.new(JSON::Any.new(advance.text))
        when TokenKind::QuotedIdent
          name = advance.text
          if peek.kind == TokenKind::LParen
            parse_error_at(0, "(", "lparen", "Quoted identifier not allowed for function names.")
          end
          Field.new(name)
        when TokenKind::Number
          # jmespath.py has no nud for a number token: a bare `1` outside
          # an index/slice is a parse error, not a JSON literal.
          parse_error_at(token, "invalid token")
        else
          incomplete_error if token.kind == TokenKind::Eof
          parse_error_at(token, "invalid token")
        end
      end

      # Expression-initial '[': `[]`/`[*]`/`[?...]` are the flatten, wildcard
      # and filter forms applied to the current node; an index/slice applies
      # to the current node; anything else is a multi-select list.
      private def parse_primary_bracket : Node
        open = expect(TokenKind::LBracket, "lbracket")
        if open.jmes_type == "flatten"
          expect(TokenKind::RBracket, "rbracket")
          return Flatten.new(Current.new)
        elsif open.jmes_type == "filter"
          advance if peek.kind == TokenKind::Question
          condition = parse_expression
          expect(TokenKind::RBracket, "rbracket")
          return Filter.new(Current.new, condition)
        end
        case peek.kind
        when TokenKind::Number, TokenKind::Colon
          parse_slice_or_index(Current.new)
        when TokenKind::Star
          advance
          expect(TokenKind::RBracket, "rbracket")
          Wildcard.new(Current.new)
        else
          items = [] of Node
          items << parse_expression
          while peek.kind != TokenKind::RBracket
            expect(TokenKind::Comma, "comma")
            items << parse_expression
          end
          expect(TokenKind::RBracket, "rbracket")
          MultiSelectList.new(nil, items)
        end
      end

      # Parses everything a postfix `[` can introduce.
      private def parse_bracket(left : Node) : Node
        open = expect(TokenKind::LBracket, "lbracket")
        if open.jmes_type == "flatten"
          expect(TokenKind::RBracket, "rbracket")
          return Flatten.new(left)
        elsif open.jmes_type == "filter"
          advance if peek.kind == TokenKind::Question
          condition = parse_expression
          expect(TokenKind::RBracket, "rbracket")
          return Filter.new(left, condition)
        end
        case peek.kind
        when TokenKind::Number, TokenKind::Colon
          parse_slice_or_index(left)
        when TokenKind::Star
          advance
          expect(TokenKind::RBracket, "rbracket")
          Wildcard.new(left)
        else
          # jmespath.py's led_lbracket matches a star here, so a bare
          # multi-select list after an expression (`foo[a, b]`) is a parse
          # error; only a dot puts one after an expression.
          token = peek
          incomplete_error if token.kind == TokenKind::Eof
          parse_error_at(token, "Expecting: star, got: #{token.jmes_type}")
        end
      end

      # A multiselect hash may also appear after a dot - `assets[].{name:
      # name, url: browser_download_url}` is the canonical json_query
      # projection form (found by the hax0rbana_adam.firefox_geckodriver
      # round, issue #9).
      private def parse_multiselect_hash(left : Node?) : Node
        expect(TokenKind::LBrace, "lbrace")
        entries = [] of Tuple(String, Node)
        loop do
          key_token = expect_hash_key
          expect(TokenKind::Colon, "colon")
          entries << {key_token.text, parse_expression}
          if peek.kind == TokenKind::Comma
            advance
          else
            break
          end
        end
        expect(TokenKind::RBrace, "rbrace")
        MultiSelectHash.new(left, entries)
      end

      private def expect_hash_key : Token
        token = peek
        case token.kind
        when TokenKind::Identifier, TokenKind::QuotedIdent
          advance
        else
          incomplete_error if token.kind == TokenKind::Eof
          parse_error_at(token, "Expecting: ['quoted_identifier', 'unquoted_identifier'], got: #{token.jmes_type}")
        end
      end

      # Parses `(expr, expr, ...)` after a function name - shared by the
      # expression-initial and chained (`expr.join('/', @)`) forms.
      private def parse_function_args : Array(Node)
        expect(TokenKind::LParen, "lparen")
        args = [] of Node
        while peek.kind != TokenKind::RParen
          args << parse_expression
          advance if peek.kind == TokenKind::Comma
        end
        expect(TokenKind::RParen, "rparen")
        args
      end

      # After a dot only a comma-separated multiselect list is valid
      # (`foo.[a, b]`); jmespath.py rejects `.[]`, `.[0]` and `.[?...]`
      # there - those need a field between the dot and the bracket.
      private def parse_multiselect_list(left : Node?) : Node
        expect(TokenKind::LBracket, "lbracket")
        items = [] of Node
        loop do
          items << parse_expression
          if peek.kind == TokenKind::RBracket
            break
          else
            expect(TokenKind::Comma, "comma")
          end
        end
        expect(TokenKind::RBracket, "rbracket")
        MultiSelectList.new(left, items)
      end

      private def parse_slice_or_index(left : Node) : Node
        if peek.kind == TokenKind::Colon || peek_at(1).kind == TokenKind::Colon
          parts = [nil, nil, nil] of Int64?
          index = 0
          current = peek
          while current.kind != TokenKind::RBracket && index < 3
            if current.kind == TokenKind::Colon
              index += 1
              parse_error_at(current, "syntax error") if index == 3
              advance
            elsif current.kind == TokenKind::Number
              parts[index] = parse_number(current)
              advance
            else
              parse_error_at(current, "syntax error")
            end
            current = peek
          end
          expect(TokenKind::RBracket, "rbracket")
          Slice.new(left, parts[0], parts[1], parts[2] || 1_i64)
        else
          token = expect(TokenKind::Number, "number")
          index = parse_number(token)
          expect(TokenKind::RBracket, "rbracket")
          Index.new(left, index)
        end
      end

      private def parse_number(token : Token) : Int64
        token.text.to_i64? || parse_error_at(token, "invalid token")
      end

      private def parse_raw_literal(text : String) : JSON::Any
        JSON.parse(text)
      rescue
        # A raw literal that isn't valid JSON is treated as a string -
        # matches jmespath.py's lenient fallback for `` `bareword` ``.
        JSON.parse(text.to_json)
      end
    end

    # ------------------------------------------------------------------
    # Evaluator - returns (value, is_projection) pairs; a projection is
    # the spec's name for a value produced by a wildcard/flatten/filter,
    # where subsequent sub-expressions map over the elements instead of
    # treating the array as data.
    # ------------------------------------------------------------------
    class Evaluator
      struct Result
        getter value : JSON::Any
        getter tag : TagNode
        getter? projection : Bool

        def initialize(@value : JSON::Any, @tag : TagNode, @projection : Bool); end
      end

      # Arity per function, as jmespath.py's signature table declares it:
      # {count, variadic}. A variadic function's count is its minimum.
      FUNCTION_ARITY = {
        "abs" => {1, false}, "avg" => {1, false}, "ceil" => {1, false},
        "contains" => {2, false}, "ends_with" => {2, false}, "floor" => {1, false},
        "join" => {2, false}, "keys" => {1, false}, "length" => {1, false},
        "map" => {2, false}, "max" => {1, false}, "max_by" => {2, false},
        "merge" => {1, true}, "min" => {1, false}, "min_by" => {2, false},
        "not_null" => {1, true}, "reverse" => {1, false}, "sort" => {1, false},
        "sort_by" => {2, false}, "starts_with" => {2, false}, "sum" => {1, false},
        "to_array" => {1, false}, "to_number" => {1, false}, "to_string" => {1, false},
        "type" => {1, false}, "values" => {1, false},
      }

      def initialize; end

      def eval(node : Node, data : JSON::Any, tags : TagNode) : JSON::Any
        eval_node(node, data, tags, false).value
      end

      private def plain_result(value : JSON::Any, projection : Bool = false) : Result
        Result.new(value, TagNode.plain(value), projection)
      end

      private def eval_node(node : Node, data : JSON::Any, tags : TagNode, projection : Bool) : Result
        case node
        when Current
          Result.new(data, tags, false)
        when Literal
          plain_result(node.value)
        when Field
          eval_field(node.name, data, tags, projection)
        when SubExpression
          left_result = eval_node(node.left, data, tags, projection)
          if left_result.projection?
            eval_projection(node.right, left_result.value, left_result.tag)
          else
            eval_node(node.right, left_result.value, left_result.tag, false)
          end
        when Index
          base_result = eval_node(node.left, data, tags, projection)
          base = base_result.value
          if base_result.projection?
            values = [] of JSON::Any
            out_tags = [] of TagNode
            base.as_a.each_with_index do |element, index|
              if entry = index_entry(element, base_result.tag.at(index), node.index)
                values << entry[0]
                out_tags << entry[1]
              end
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          else
            entry = index_entry(base, base_result.tag, node.index)
            entry ? Result.new(entry[0], entry[1], false) : plain_result(NULL)
          end
        when Slice
          base_result = eval_node(node.left, data, tags, projection)
          base = base_result.value
          if base_result.projection?
            values = [] of JSON::Any
            out_tags = [] of TagNode
            base.as_a.each_with_index do |element, index|
              if entries = slice_entries(element, base_result.tag.at(index), node)
                values << JSON::Any.new(entries.map(&.[0]))
                out_tags << TagNode.new(false, items: entries.map(&.[1]))
              end
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          else
            if entries = slice_entries(base, base_result.tag, node)
              Result.new(JSON::Any.new(entries.map(&.[0])),
                TagNode.new(false, items: entries.map(&.[1])), false)
            else
              plain_result(NULL)
            end
          end
        when Wildcard
          base_result = if left = node.left
                          eval_node(left, data, tags, projection)
                        else
                          Result.new(data, tags, false)
                        end
          case raw = base_result.value.raw
          when Hash
            values = [] of JSON::Any
            out_tags = [] of TagNode
            raw.each do |key, item|
              values << item
              out_tags << base_result.tag.at_key(key)
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          when Array
            values = raw.dup
            out_tags = (0...raw.size).map { |index| base_result.tag.at(index) }
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          else
            plain_result(NULL)
          end
        when Flatten
          base_result = eval_node(node.left, data, tags, projection)
          case raw = base_result.value.raw
          when Array
            values = [] of JSON::Any
            out_tags = [] of TagNode
            raw.each_with_index do |element, index|
              element_tag = base_result.tag.at(index)
              if nested = element.raw.as?(Array)
                nested.each_with_index do |item, nested_index|
                  values << item
                  out_tags << element_tag.at(nested_index)
                end
              else
                values << element
                out_tags << element_tag
              end
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          else
            plain_result(NULL)
          end
        when Filter
          base_result = eval_node(node.left, data, tags, projection)
          case raw = base_result.value.raw
          when Array
            values = [] of JSON::Any
            out_tags = [] of TagNode
            raw.each_with_index do |element, index|
              element_tag = base_result.tag.at(index)
              if truthy(eval_node(node.condition, element, element_tag, false).value)
                values << element
                out_tags << element_tag
              end
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          when Hash
            values = [] of JSON::Any
            out_tags = [] of TagNode
            raw.each do |key, element|
              element_tag = base_result.tag.at_key(key)
              if truthy(eval_node(node.condition, element, element_tag, false).value)
                values << element
                out_tags << element_tag
              end
            end
            Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
          else
            plain_result(NULL)
          end
        when MultiSelectList
          data_local = data
          tags_local = tags
          if left = node.left
            base_result = eval_node(left, data, tags, projection)
            if base_result.projection?
              values = [] of JSON::Any
              out_tags = [] of TagNode
              base_result.value.as_a.each_with_index do |element, index|
                element_tag = base_result.tag.at(index)
                item_values = [] of JSON::Any
                item_tags = [] of TagNode
                node.items.each do |item|
                  result = eval_node(item, element, element_tag, false)
                  item_values << result.value
                  item_tags << result.tag
                end
                values << JSON::Any.new(item_values)
                out_tags << TagNode.new(false, items: item_tags)
              end
              return Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
            end
            data_local = base_result.value
            tags_local = base_result.tag
          end
          values = [] of JSON::Any
          out_tags = [] of TagNode
          node.items.each do |item|
            result = eval_node(item, data_local, tags_local, false)
            values << result.value
            out_tags << result.tag
          end
          Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), false)
        when MultiSelectHash
          data_local = data
          tags_local = tags
          if left = node.left
            base_result = eval_node(left, data, tags, projection)
            if base_result.projection?
              values = [] of JSON::Any
              out_tags = [] of TagNode
              base_result.value.as_a.each_with_index do |element, index|
                element_tag = base_result.tag.at(index)
                hash = Hash(String, JSON::Any).new
                fields = Hash(String, TagNode).new
                node.entries.each do |key, item|
                  result = eval_node(item, element, element_tag, false)
                  hash[key] = result.value
                  fields[key] = result.tag
                end
                values << JSON::Any.new(hash)
                out_tags << TagNode.new(false, fields: fields)
              end
              return Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
            end
            data_local = base_result.value
            tags_local = base_result.tag
          end
          hash = Hash(String, JSON::Any).new
          fields = Hash(String, TagNode).new
          node.entries.each do |key, item|
            result = eval_node(item, data_local, tags_local, false)
            hash[key] = result.value
            fields[key] = result.tag
          end
          Result.new(JSON::Any.new(hash), TagNode.new(false, fields: fields), false)
        when Pipe
          left = eval_node(node.left, data, tags, false)
          eval_node(node.right, left.value, left.tag, false)
        when Comparison
          left = eval_node(node.left, data, tags, projection).value
          right = eval_node(node.right, data, tags, projection).value
          plain_result(JSON::Any.new(compare(node.op, left, right)))
        when AndOp
          left = eval_node(node.left, data, tags, projection)
          if truthy(left.value)
            eval_node(node.right, data, tags, projection)
          else
            Result.new(left.value, left.tag, false)
          end
        when OrOp
          left = eval_node(node.left, data, tags, projection)
          if truthy(left.value)
            Result.new(left.value, left.tag, false)
          else
            eval_node(node.right, data, tags, projection)
          end
        when NotOp
          value = eval_node(node.expr, data, tags, projection).value
          plain_result(JSON::Any.new(!truthy(value)))
        when ExpRef
          # An expression reference only makes sense inside the
          # by/map/sort functions, which receive the node itself - a
          # bare `&expr` anywhere else evaluates to null.
          plain_result(NULL)
        when FunctionCall
          call_function(node, data, tags, projection)
        else
          raise Error.new("Invalid jmespath expression: unhandled node #{node.class}")
        end
      end

      private def eval_projection(right : Node, elements : JSON::Any, tags : TagNode) : Result
        values = [] of JSON::Any
        out_tags = [] of TagNode
        elements.as_a.each_with_index do |element, index|
          result = eval_node(right, element, tags.at(index), false)
          next if result.value.raw.nil?
          values << result.value
          out_tags << result.tag
        end
        Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), true)
      end

      private def eval_field(name : String, data : JSON::Any, tags : TagNode, projection : Bool) : Result
        case raw = data.raw
        when Hash
          if found = raw[name]?
            Result.new(found, tags.at_key(name), false)
          else
            plain_result(NULL)
          end
        when Array
          if projection
            eval_projection(Field.new(name), data, tags)
          else
            plain_result(NULL)
          end
        else
          plain_result(NULL)
        end
      end

      private def index_entry(data : JSON::Any, tags : TagNode, index : Int64) : Tuple(JSON::Any, TagNode)?
        return nil unless array = data.as_a?
        idx = index < 0 ? array.size + index : index
        return nil if idx < 0 || idx >= array.size
        {array[idx], tags.at(idx.to_i32)}
      end

      private def slice_indices(size : Int32, node : Slice) : Array(Int32)
        step = node.step
        return [] of Int32 if step == 0
        result = [] of Int32
        if step > 0
          start = (node.start || 0)
          start += size if start < 0
          stop = (node.stop || size)
          stop += size if stop < 0
          start = Math.max(0, start)
          stop = Math.min(size, stop)
          idx = start
          while idx < stop
            result << idx.to_i32
            idx += step
          end
        else
          start = node.start || size - 1
          start += size if start < 0
          # A negative step with no explicit stop walks down to index 0
          # inclusive - the sentinel -1 (outside any adjusted index).
          if s = node.stop
            stop = s < 0 ? s + size : s
          else
            stop = -1
          end
          start = Math.min(size - 1, start)
          idx = start
          while idx > stop
            result << idx.to_i32 if idx >= 0 && idx < size
            idx += step
          end
        end
        result
      end

      private def slice_entries(data : JSON::Any, tags : TagNode, node : Slice) : Array(Tuple(JSON::Any, TagNode))?
        return nil unless array = data.as_a?
        slice_indices(array.size, node).map do |index|
          {array[index], tags.at(index)}
        end
      end

      # JMESPath truthiness: false, null, empty string, empty array and
      # empty hash are falsy; everything else truthy.
      private def truthy(value : JSON::Any) : Bool
        case raw = value.raw
        when Nil, Bool then raw == true
        when String    then !raw.empty?
        when Array     then !raw.empty?
        when Hash      then !raw.empty?
        else                true
        end
      end

      private def compare(op : String, left : JSON::Any, right : JSON::Any) : Bool
        case op
        when "=="
          json_equal?(left, right)
        when "!="
          !json_equal?(left, right)
        else
          ordering = order(left, right)
          case op
          when "<"  then ordering < 0
          when "<=" then ordering <= 0
          when ">"  then ordering > 0
          when ">=" then ordering >= 0
          else           raise Error.new("Invalid jmespath expression: unknown comparison '#{op}'")
          end
        end
      end

      private def json_equal?(left : JSON::Any, right : JSON::Any) : Bool
        l = left.raw
        r = right.raw
        # jmespath.py's _is_special_number_case: at the TOP level a number
        # 0 or 1 never equals a bool, even though Python's 1 == True.
        if r.is_a?(Bool) && (l.is_a?(Int64) || l.is_a?(Float64)) && (l == 0 || l == 1)
          return false
        end
        if l.is_a?(Bool) && (r.is_a?(Int64) || r.is_a?(Float64)) && (r == 0 || r == 1)
          return false
        end
        python_equal?(left, right)
      end

      # Python's == on JSON values: numbers (and bools, which are ints in
      # Python) compare numerically and containers compare recursively. Used
      # inside containers and by contains()'s `search in subject`.
      private def python_equal?(left : JSON::Any, right : JSON::Any) : Bool
        l = left.raw
        r = right.raw
        if (ln = python_numeric_value(l)) && (rn = python_numeric_value(r))
          return ln == rn
        end
        if l.is_a?(String) && r.is_a?(String)
          return l == r
        end
        if l.nil? && r.nil?
          return true
        end
        if l.is_a?(Array) && r.is_a?(Array)
          return false unless l.size == r.size
          return l.zip(r).all? { |a, b| python_equal?(a, b) }
        end
        if l.is_a?(Hash) && r.is_a?(Hash)
          return false unless l.size == r.size
          return l.all? { |k, v| (rv = r[k]?) && python_equal?(v, rv) }
        end
        false
      end

      private def python_numeric_value(raw) : Float64?
        return raw ? 1.0 : 0.0 if raw.is_a?(Bool)
        return raw.to_f if raw.is_a?(Int64)
        return raw if raw.is_a?(Float64)
        nil
      end

      private def order(left : JSON::Any, right : JSON::Any) : Int32
        l = left.raw
        r = right.raw
        if l.is_a?(Int64) || l.is_a?(Float64)
          if r.is_a?(Int64) || r.is_a?(Float64)
            x = l.to_f
            y = r.to_f
            return x < y ? -1 : (x > y ? 1 : 0)
          end
        end
        if l.is_a?(String) && r.is_a?(String)
          return l < r ? -1 : (l > r ? 1 : 0)
        end
        raise Error.new("Invalid jmespath expression: cannot order #{describe(l)} and #{describe(r)}")
      end

      private def describe(raw) : String
        return "number" if raw.is_a?(String) && Krikri.bigint_digits(raw)
        case raw
        when Nil            then "null"
        when Bool           then "boolean"
        when String         then "string"
        when Array          then "array"
        when Hash           then "object"
        when Int64, Float64 then "number"
        else                     raw.class.to_s
        end
      end

      private def jmespath_type(raw, tagged : Bool) : String
        return "unknown" if tagged && !raw.nil? && !raw.is_a?(Bool)
        describe(raw)
      end

      private def call_function(node : FunctionCall, data : JSON::Any, tags : TagNode, projection : Bool) : Result
        name = node.name

        # The by/map functions take an expression reference (`&expr`),
        # which must NOT be evaluated - it is applied per element. All
        # other arguments evaluate eagerly.
        if {"sort_by", "min_by", "max_by", "map"}.includes?(name)
          return by_or_map(name, node, data, tags)
        end

        arg_results = node.args.map { |arg| eval_node(arg, data, tags, projection) }
        check_arity(name, arg_results.size)
        args = arg_results.map(&.value)
        arg_tags = arg_results.map(&.tag)
        first_tag = arg_tags[0]? || TagNode.new(false)
        value = NULL
        value_tag = TagNode.new(false)
        case name
        when "length"
          case raw = args[0]?.try(&.raw)
          when String then value = JSON::Any.new(raw.size.to_i64)
          when Array  then value = JSON::Any.new(raw.size.to_i64)
          when Hash   then value = JSON::Any.new(raw.size.to_i64)
          else             raise type_error("length", args[0]?, first_tag.tagged?, ["string", "array", "object"])
          end
        when "keys"
          hash = args[0]?.try(&.as_h?)
          raise type_error("keys", args[0]?, first_tag.tagged?, ["object"]) unless hash
          keys = hash.keys.map { |k| JSON::Any.new(k) }
          value = JSON::Any.new(keys)
          key_tag = first_tag.keys_tagged?
          value_tag = TagNode.new(false, items: keys.map { TagNode.new(key_tag) })
        when "values"
          hash = args[0]?.try(&.as_h?)
          raise type_error("values", args[0]?, first_tag.tagged?, ["object"]) unless hash
          value = JSON::Any.new(hash.values)
          value_tag = TagNode.new(false, items: hash.keys.map { |k| first_tag.at_key(k) })
        when "type"
          value = JSON::Any.new(describe(args[0]?.try(&.raw) || nil))
        when "not_null"
          args.each_with_index do |arg, index|
            next if arg.raw.nil?
            value = arg
            value_tag = arg_tags[index]
            break
          end
        when "to_string"
          arg = args[0]? || NULL
          raw = arg.raw
          if raw.is_a?(String) && !Krikri.bigint_digits(raw)
            value = JSON::Any.new(raw)
            # jmespath.py's _func_to_string returns the string argument
            # unchanged, so a tagged string stays tagged for a by-function
            # key check.
            value_tag = arg_tags[0]? || TagNode.new(false)
          else
            # jmespath.py: json.dumps(arg, separators=(',', ':'), default=str)
            # with Python's default ensure_ascii=True.
            value = JSON::Any.new(Krikri::PyDump.json(arg, compact: true))
          end
        when "to_number"
          arg = args[0]? || NULL
          value = to_number_value(arg)
          if (value.raw.is_a?(Int64) || value.raw.is_a?(Float64)) &&
             (arg.raw.is_a?(Int64) || arg.raw.is_a?(Float64))
            value_tag = arg_tags[0]? || TagNode.new(false)
          end
        when "to_array"
          arg = args[0]? || NULL
          if arg.raw.is_a?(Array)
            value = arg
            value_tag = arg_tags[0]? || TagNode.new(false)
          else
            value = JSON::Any.new([arg])
            value_tag = TagNode.new(false, items: [arg_tags[0]? || TagNode.new(false)])
          end
        when "abs"
          raw = args[0]?.try(&.raw)
          if (raw.is_a?(Int64) || raw.is_a?(Float64)) && !first_tag.tagged?
            value = JSON::Any.new(raw.abs)
          else
            raise type_error("abs", args[0]?, first_tag.tagged?, ["number"])
          end
        when "ceil"
          value = JSON::Any.new(number_arg(args[0]?, "ceil", first_tag).ceil.to_i64)
        when "floor"
          value = JSON::Any.new(number_arg(args[0]?, "floor", first_tag).floor.to_i64)
        when "avg"
          array = number_array_arg("avg", args[0]?, first_tag)
          if array.empty?
            value = NULL
          else
            total = 0.0
            array.each do |item|
              raw = item.raw
              if raw.is_a?(Int64)
                total += raw.to_f
              elsif raw.is_a?(Float64)
                total += raw
              end
            end
            value = JSON::Any.new(total / array.size)
          end
        when "sum"
          array = number_array_arg("sum", args[0]?, first_tag)
          total_int = 0_i64
          total_float = 0.0
          has_float = false
          array.each do |item|
            raw = item.raw
            if raw.is_a?(Int64)
              if has_float
                total_float += raw.to_f
              else
                total_int += raw
              end
            elsif raw.is_a?(Float64)
              unless has_float
                total_float = total_int.to_f
                has_float = true
              end
              total_float += raw
            end
          end
          value = JSON::Any.new(has_float ? total_float : total_int)
        when "min", "max"
          result = sorted_min_max(name, args[0]?, first_tag)
          return result
        when "join"
          separator = string_arg(args[0]?, "join", arg_tags[0]? || TagNode.new(false))
          array = string_array_arg("join", args[1]?, arg_tags[1]? || TagNode.new(false))
          value = JSON::Any.new(array.map(&.as_s).join(separator))
        when "reverse"
          raw = args[0]?.try(&.raw)
          if raw.is_a?(String)
            value = JSON::Any.new(raw.reverse)
          elsif raw.is_a?(Array)
            items = raw
            value = JSON::Any.new(items.reverse)
            value_tag = TagNode.new(false, items: (0...items.size).to_a.reverse.map { |i| first_tag.at(i) })
          else
            raise type_error("reverse", args[0]?, first_tag.tagged?, ["array", "string"])
          end
        when "sort"
          array = args[0]?.try(&.as_a?)
          raise type_error("sort", args[0]?, first_tag.tagged?, ["array-string", "array-number"]) unless array
          check_subtypes("sort", array, first_tag, ["array-string", "array-number"])
          indices = order_indexed(array)
          value = JSON::Any.new(indices.map { |index| array[index] })
          value_tag = TagNode.new(false, items: indices.map { |index| first_tag.at(index) })
        when "contains"
          subject = args[0]?
          needle = args[1]? || NULL
          case raw = subject.try(&.raw)
          when String
            # jmespath.py does `search in subject` unchecked, so a
            # non-string needle raises Python's TypeError, which the
            # plugin wraps; never coerce the needle.
            unless needle.raw.is_a?(String)
              needle_tag = arg_tags[1]? || TagNode.new(false)
              raise PythonError.new("'in <string>' requires string as left operand, not #{python_type_name(needle.raw, needle_tag.tagged?)}")
            end
            value = JSON::Any.new(raw.includes?(needle.as_s))
          when Array
            value = JSON::Any.new(raw.any? { |item| python_equal?(item, needle) })
          else
            raise type_error("contains", subject, first_tag.tagged?, ["array", "string"])
          end
        when "starts_with"
          prefix = string_arg(args[0]?, "starts_with", arg_tags[0]? || TagNode.new(false))
          suffix = string_arg(args[1]?, "starts_with", arg_tags[1]? || TagNode.new(false))
          value = JSON::Any.new(prefix.starts_with?(suffix))
        when "ends_with"
          prefix = string_arg(args[0]?, "ends_with", arg_tags[0]? || TagNode.new(false))
          suffix = string_arg(args[1]?, "ends_with", arg_tags[1]? || TagNode.new(false))
          value = JSON::Any.new(prefix.ends_with?(suffix))
        when "merge"
          result = merge_objects(args, arg_tags)
          return result
        else
          raise PlainError.new("Unknown function: #{name}()")
        end
        Result.new(value, value_tag, false)
      end

      private def by_or_map(name : String, node : FunctionCall, data : JSON::Any, tags : TagNode) : Result
        check_arity(name, node.args.size)
        # map(&expr, list) takes the reference FIRST, then the list; the
        # by/sort_by family takes the list first, then the reference. The
        # signature check runs in that same order.
        if name == "map"
          ref, ref_value, ref_tag = expref_or_value(node.args[0], data, tags)
          list_node = node.args[1]
          list_result = eval_node(list_node, data, tags, false)
          raise type_error("map", ref_value, ref_tag.tagged?, ["expref"]) unless ref
          array = list_result.value.as_a? || raise type_error("map", list_result.value, list_result.tag.tagged?, ["array"])
          values = [] of JSON::Any
          out_tags = [] of TagNode
          array.each_with_index do |element, index|
            result = eval_node(ref.expr, element, list_result.tag.at(index), false)
            values << result.value
            out_tags << result.tag
          end
          return Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), false)
        end

        list_node = node.args[0]
        list_result = eval_node(list_node, data, tags, false)
        ref, ref_value, ref_tag = expref_or_value(node.args[1], data, tags)
        array = list_result.value.as_a? || raise type_error(name, list_result.value, list_result.tag.tagged?, ["array"])
        raise type_error(name, ref_value, ref_tag.tagged?, ["expref"]) unless ref

        expr = ref.expr
        key = ->(element : JSON::Any, element_tag : TagNode) { eval_node(expr, element, element_tag, false) }
        case name
        when "sort_by"
          indices = sort_by_keys(array, list_result.tag, key)
          values = indices.map { |index| array[index] }
          out_tags = indices.map { |index| list_result.tag.at(index) }
          Result.new(JSON::Any.new(values), TagNode.new(false, items: out_tags), false)
        else # min_by, max_by
          by_extreme(name, array, list_result.tag, key)
        end
      end

      private def expref_or_value(node : Node, data : JSON::Any, tags : TagNode) : Tuple(ExpRef?, JSON::Any?, TagNode)
        if node.is_a?(ExpRef)
          {node, nil, TagNode.new(false)}
        else
          result = eval_node(node, data, tags, false)
          {nil, result.value, result.tag}
        end
      end

      # jmespath.py's sort_by: the first key fixes the type every later key
      # must have, and a key that is neither a number nor a string fails on
      # the first element (reported with that element as the value).
      private def sort_by_keys(array : Array(JSON::Any), tags : TagNode, key : Proc(JSON::Any, TagNode, Result)) : Array(Int32)
        return [] of Int32 if array.empty?
        keys = array.map_with_index do |element, index|
          key.call(element, tags.at(index))
        end
        required = jmespath_type(keys[0].value.raw, keys[0].tag.tagged?)
        unless required == "number" || required == "string"
          raise PlainError.new("In function sort_by(), invalid type for value: #{python_str(array[0].raw)}, expected one of: ['string', 'number'], received: \"#{required}\"")
        end
        keys.each do |key_result|
          found = jmespath_type(key_result.value.raw, key_result.tag.tagged?)
          next if found == required
          raise PlainError.new("In function sort_by(), invalid type for value: #{python_str(key_result.value.raw)}, expected one of: ['#{required}'], received: \"#{found}\"")
        end
        order_indexed(keys.map(&.value))
      end

      # jmespath.py's min_by/max_by: every key must be a number or a string,
      # and the first extreme element wins a tie, as Python's max()/min() do.
      private def by_extreme(name : String, array : Array(JSON::Any), tags : TagNode, key : Proc(JSON::Any, TagNode, Result)) : Result
        keys = array.map_with_index do |element, index|
          key_result = key.call(element, tags.at(index))
          found = jmespath_type(key_result.value.raw, key_result.tag.tagged?)
          unless found == "number" || found == "string"
            raise PlainError.new("In function #{name}(), invalid type for value: #{python_str(key_result.value.raw)}, expected one of: ['number', 'string'], received: \"#{found}\"")
          end
          key_result.value
        end
        return Result.new(NULL, TagNode.new(false), false) if array.empty?
        best = 0
        (1...keys.size).each do |index|
          ordering = order(keys[index], keys[best])
          best = index if (name == "max_by" && ordering > 0) || (name == "min_by" && ordering < 0)
        end
        Result.new(array[best], tags.at(best), false)
      end

      # Indexes of *keys* in ascending key order; equal keys keep their
      # original order, as Python's sorted() does.
      private def order_indexed(keys : Array(JSON::Any)) : Array(Int32)
        (0...keys.size).to_a.sort do |x, y|
          ordering = order(keys[x], keys[y])
          ordering == 0 ? x <=> y : ordering
        end
      end

      # jmespath.py's max/min: the argument is type-checked as an array of
      # numbers or of strings, then the first extreme element is returned.
      private def sorted_min_max(name : String, value : JSON::Any?, tags : TagNode) : Result
        array = value.try(&.as_a?)
        raise type_error(name, value, tags.tagged?, ["array-number", "array-string"]) unless array
        check_subtypes(name, array, tags, ["array-number", "array-string"])
        return Result.new(NULL, TagNode.new(false), false) if array.empty?
        best = 0
        (1...array.size).each do |index|
          ordering = order(array[index], array[best])
          best = index if (name == "max" && ordering > 0) || (name == "min" && ordering < 0)
        end
        Result.new(array[best], tags.at(best), false)
      end

      # jmespath.py's dynamic subtype check for sort/max/min: the first
      # element picks the group (strings or numbers), and every element must
      # be in it. The reported type is the Python class name, not the
      # jmespath type, so a tagged element names its _Ansible class.
      private def check_subtypes(name : String, array : Array(JSON::Any), tags : TagNode, expected : Array(String))
        return if array.empty?
        first = python_type_name(array[0].raw, tags.at(0).tagged?)
        group = STRING_TYPE_NAMES.includes?(first) ? STRING_TYPE_NAMES : (NUMBER_TYPE_NAMES.includes?(first) ? NUMBER_TYPE_NAMES : nil)
        raise subtype_error(name, array[0], first, expected) unless group
        array.each_with_index do |element, index|
          actual = python_type_name(element.raw, tags.at(index).tagged?)
          raise subtype_error(name, element, actual, expected) unless group.includes?(actual)
        end
      end

      private def subtype_error(name : String, element : JSON::Any, actual : String, expected : Array(String)) : Error
        PlainError.new("In function #{name}(), invalid type for value: #{python_str(element.raw)}, expected one of: #{expected_list(expected)}, received: \"#{actual}\"")
      end

      # jmespath.py's check of a function's argument count, run after the
      # arguments are evaluated (so an argument's own error comes first).
      private def check_arity(name : String, count : Int32)
        return unless arity = FUNCTION_ARITY[name]?
        expected, variadic = arity
        if variadic && count < expected
          raise PlainError.new("Expected at least #{expected} #{pluralize_argument(expected)} for function #{name}(), received #{count}")
        elsif !variadic && count != expected
          raise PlainError.new("Expected #{expected} #{pluralize_argument(expected)} for function #{name}(), received #{count}")
        end
      end

      private def pluralize_argument(count : Int32) : String
        count == 1 ? "argument" : "arguments"
      end

      private def number_arg(value : JSON::Any?, what : String, tags : TagNode) : Float64
        raw = value.try(&.raw)
        if (raw.is_a?(Int64) || raw.is_a?(Float64)) && !tags.tagged?
          raw.to_f
        else
          raise type_error(what, value, tags.tagged?, ["number"])
        end
      end

      private def number_array_arg(name : String, value : JSON::Any?, tags : TagNode) : Array(JSON::Any)
        array = value.try(&.as_a?)
        raise type_error(name, value, tags.tagged?, ["array-number"]) unless array
        array.each_with_index do |element, index|
          raw = element.raw
          element_tag = tags.at(index).tagged?
          next if (raw.is_a?(Int64) || raw.is_a?(Float64)) && !element_tag
          raise subtype_error(name, element, python_type_name(raw, element_tag), ["array-number"])
        end
        array
      end

      private def string_array_arg(name : String, value : JSON::Any?, tags : TagNode) : Array(JSON::Any)
        array = value.try(&.as_a?)
        raise type_error(name, value, tags.tagged?, ["array-string"]) unless array
        array.each_with_index do |element, index|
          next if element.raw.is_a?(String)
          raise subtype_error(name, element, python_type_name(element.raw, tags.at(index).tagged?), ["array-string"])
        end
        array
      end

      private def merge_objects(args : Array(JSON::Any), arg_tags : Array(TagNode)) : Result
        first = args[0]? || NULL
        first_tag = arg_tags[0]? || TagNode.new(false)
        merged = first.as_h? || raise type_error("merge", first, first_tag.tagged?, ["object"])
        result = merged.dup
        fields = Hash(String, TagNode).new
        merged.each_key { |key| fields[key] = first_tag.at_key(key) }
        args.each_with_index do |arg, index|
          next if index == 0
          arg_tag = arg_tags[index]? || TagNode.new(false)
          case raw = arg.raw
          when Hash
            raw.each do |key, item|
              result[key] = item
              fields[key] = arg_tag.at_key(key)
            end
          when String
            unless raw.empty?
              raise PythonError.new("dictionary update sequence element #0 has length 1; 2 is required")
            end
          when Array
            raw.each_with_index do |element, pair_index|
              pair = element.as_a?
              unless pair
                raise PythonError.new("cannot convert dictionary update sequence element ##{pair_index} to a sequence")
              end
              unless pair.size == 2
                raise PythonError.new("dictionary update sequence element ##{pair_index} has length #{pair.size}; 2 is required")
              end
              key = pair[0].as_s? || raise PythonError.new("JSON objects require string keys")
              result[key] = pair[1]
              fields[key] = arg_tag.at(pair_index).at(1)
            end
          else
            raise PythonError.new("'#{python_type_name(raw, false)}' object is not iterable")
          end
        end
        Result.new(JSON::Any.new(result), TagNode.new(false, fields: fields, keys_tagged: first_tag.keys_tagged?), false)
      end

      # jmespath.py's JMESPathTypeError text, with the value spelled the
      # way Python's str() spells it (the real exception interpolates the
      # raw value, so strings print bare and None/True keep that case).
      private def type_error(function_name : String, value : JSON::Any?, tagged : Bool, expected : Array(String)) : Error
        PlainError.new("In function #{function_name}(), invalid type for value: #{python_str(value.try(&.raw))}, expected one of: #{expected_list(expected)}, received: \"#{received_type(value.try(&.raw), tagged)}\"")
      end

      # The jmespath type jmespath.py names for a value in its messages.
      # Ansible's tagged values are not in its type map, so they read as
      # "unknown"; null and booleans are never tagged.
      private def received_type(raw, tagged : Bool) : String
        tagged && !raw.nil? && !raw.is_a?(Bool) ? "unknown" : describe(raw)
      end

      private def expected_list(expected : Array(String)) : String
        "[#{expected.map { |type| "'#{type}'" }.join(", ")}]"
      end

      STRING_TYPE_NAMES = ["str", "_AnsibleTaggedStr"]
      NUMBER_TYPE_NAMES = ["int", "float"]

      private def python_str(raw) : String
        case raw
        when Nil    then "None"
        when Bool   then raw ? "True" : "False"
        when String then raw
        when Array  then "[#{raw.map { |item| python_repr(item.raw) }.join(", ")}]"
        when Hash   then "{#{raw.map { |k, v| "#{python_repr(k)}: #{python_repr(v.raw)}" }.join(", ")}}"
        when Int64  then raw.to_s
        when Float64
          return "nan" if raw.nan?
          return "inf" if raw.infinite? && raw > 0
          return "-inf" if raw.infinite?
          raw.to_s
        else raw.inspect
        end
      end

      private def python_repr(raw) : String
        case raw
        when String then raw.inspect.gsub('"', "'")
        when Array  then "[#{raw.map { |item| python_repr(item.raw) }.join(", ")}]"
        when Hash   then "{#{raw.map { |k, v| "#{python_repr(k)}: #{python_repr(v.raw)}" }.join(", ")}}"
        else             python_str(raw)
        end
      end

      # The Python class name jmespath.py's messages print for a value
      # (type(value).__name__): an ansible-tagged value carries its _Ansible*
      # class, a plain one the builtin name.
      private def python_type_name(raw, tagged : Bool) : String
        case raw
        when String  then tagged ? "_AnsibleTaggedStr" : "str"
        when Bool    then "bool"
        when Array   then tagged ? "_AnsibleLazyTemplateList" : "list"
        when Hash    then tagged ? "_AnsibleLazyTemplateDict" : "dict"
        when Nil     then "NoneType"
        when Int64   then tagged ? "_AnsibleTaggedInt" : "int"
        when Float64 then tagged ? "_AnsibleTaggedFloat" : "float"
        else              raw.class.to_s
        end
      end

      # jmespath.py's _func_to_number: bool/list/dict/null become null,
      # numbers pass through, and strings go through Python's int()
      # then float() - so '012', ' 12 ', '1_000', '1e3' and 'nan' parse,
      # while 'true', '[1,2]' and '0x10' do not (never JSON.parse).
      private def to_number_value(value : JSON::Any?) : JSON::Any
        return NULL unless value
        case raw = value.raw
        when Int64, Float64 then value
        when String
          return value if Krikri.bigint_digits(raw)
          python_number(raw) || NULL
        else NULL
        end
      end

      private def python_number(text : String) : JSON::Any?
        stripped = text.strip
        digits = "\\d(?:_?\\d)*"
        is_int = stripped =~ /\A[+-]?#{digits}\z/
        is_float = stripped =~ /\A[+-]?(?:(?:#{digits})(?:\.(?:#{digits})?)?|\.#{digits})(?:[eE][+-]?#{digits})?\z/ ||
                   stripped =~ /\A[+-]?(?:inf|infinity|nan)\z/i
        return nil unless is_int || is_float
        cleaned = stripped.gsub("_", "")
        if is_int
          digits = normalize_decimal_digits(cleaned)
          if parsed = digits.to_i64?
            return JSON::Any.new(parsed)
          end
          return JSON::Any.new(Krikri.bigint_sentinel(digits))
        end
        begin
          JSON::Any.new(cleaned.to_f64)
        rescue ArgumentError
          nil
        end
      end

      # Python int()'s canonical decimal spelling: optional sign, leading
      # zeros dropped, zero without a sign.
      private def normalize_decimal_digits(text : String) : String
        negative = text.starts_with?('-')
        digits = text.lstrip("+-")
        digits = digits.lstrip('0')
        digits = "0" if digits.empty?
        negative && digits != "0" ? "-#{digits}" : digits
      end

      # jmespath.py's string-argument type check: a non-string argument is
      # a task-failing JMESPathTypeError, never a silent coercion or a
      # cast crash.
      private def string_arg(value : JSON::Any?, what : String, tags : TagNode) : String
        if string = value.try(&.as_s?)
          string
        else
          raise type_error(what, value, tags.tagged?, ["string"])
        end
      end
    end
  end
end
