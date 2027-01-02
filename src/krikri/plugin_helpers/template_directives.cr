require "krikri-jinja/krikri_jinja"
require "../unicode_names_data"

module Krikri
  module PluginHelpers
    # ansible-core's `#jinja2:` template-override header parser and its
    # TemplateOverrides-to-LexerOptions overlay. Shared by the template
    # action plugin and both lookup('template') engines so the accepted
    # fields and validation wording stay one implementation (issue #3744).
    module TemplateDirectives
      PREFIX = "#jinja2:"

      # TemplateOverrides' dataclass field declaration order. Its post-init
      # validator walks the fields in this order, so a header with several
      # wrong-typed values reports the first field in this list no matter
      # which order the header listed the pairs in (issue #2467:
      # billyrayvalentine.squid's lstrip_blocks/trim_blocks header names
      # trim_blocks because that field comes first).
      FIELDS = {
        "block_start_string", "block_end_string",
        "variable_start_string", "variable_end_string",
        "comment_start_string", "comment_end_string",
        "line_statement_prefix", "line_comment_prefix",
        "trim_blocks", "lstrip_blocks",
        "newline_sequence", "keep_trailing_newline",
      }

      # The single-character escapes CPython's unicode-escape codec decodes.
      SIMPLE_ESCAPES = {
        '\\' => "\\",
        '\'' => "'",
        '"'  => "\"",
        'a'  => "\a",
        'b'  => "\b",
        'f'  => "\f",
        'n'  => "\n",
        'r'  => "\r",
        't'  => "\t",
        'v'  => "\v",
      }

      # The literal_eval ValueError's text with the unmatchable address
      # placeholder (real embeds a per-process <ast.Name object at 0x...>).
      MALFORMED_LITERAL = "malformed node or string on line 1: <ast.Name object at 0x000000000000>"

      # ast.literal_eval parses its argument as a Python expression first, so
      # text that does not parse at all raises SyntaxError with this text
      # instead of the ValueError above.
      INVALID_SYNTAX = "invalid syntax (<unknown>, line 1)"

      class Error < Exception
      end

      # One parsed `#jinja2:` header; every field is nil when the header did
      # not name it, so the caller layers it over its own base options.
      struct Directive
        getter? present : Bool
        getter block_start_string : String?
        getter block_end_string : String?
        getter variable_start_string : String?
        getter variable_end_string : String?
        getter comment_start_string : String?
        getter comment_end_string : String?
        getter line_statement_prefix : String?
        getter line_comment_prefix : String?
        getter trim_blocks : Bool?
        getter lstrip_blocks : Bool?
        getter newline_sequence : String?
        getter keep_trailing_newline : Bool?

        def initialize(@present : Bool = false,
                       @block_start_string : String? = nil,
                       @block_end_string : String? = nil,
                       @variable_start_string : String? = nil,
                       @variable_end_string : String? = nil,
                       @comment_start_string : String? = nil,
                       @comment_end_string : String? = nil,
                       @line_statement_prefix : String? = nil,
                       @line_comment_prefix : String? = nil,
                       @trim_blocks : Bool? = nil,
                       @lstrip_blocks : Bool? = nil,
                       @newline_sequence : String? = nil,
                       @keep_trailing_newline : Bool? = nil)
        end
      end

      # Parses a leading `#jinja2: key:value, key2:value2` directive line
      # (only recognized at the template's literal start, matching
      # Ansible) into the full TemplateOverrides field set, and returns the
      # template content with that line removed. Every failure Ansible's
      # TemplateOverrides._extract_template_overrides raises - missing
      # newline, empty pair, missing separator, unknown key, ast.literal_eval
      # failure, or dataclass type validation - raises Error carrying the
      # bare detail text. No directive line at all returns an absent
      # directive and the template unchanged.
      #
      # The VALUE goes through Ansible's own pipeline: ast.literal_eval on
      # the raw text (each pair as it is read), then TemplateOverrides'
      # dataclass post-init type validation in field declaration order - so
      # a quoted string where a bool is required dies with
      # "TemplateOverrides.trim_blocks must be <class 'bool'> instead of
      # <class 'str'>" (the quoted-`"true"` header apolloclark.packetbeat's
      # packetbeat-6.6.yml carries, round 1500121).
      def self.parse(template : String) : {Directive, String}
        unless template.starts_with?(PREFIX)
          return {Directive.new, template}
        end

        eol = template.index('\n')
        unless eol
          raise error("Missing newline after '#{PREFIX}' override.")
        end

        line = template[PREFIX.size...eol].chomp('\r')
        rest = template[(eol + 1)..]
        literals = Hash(String, String).new
        pairs = line.empty? ? [""] : line.split(',')
        pairs.each do |pair|
          if pair.strip.empty?
            raise error("Empty '#{PREFIX}' override pair not allowed.")
          end
          unless pair.includes?(':')
            raise error("Missing key-value separator `:` in '#{PREFIX}' override pair #{python_repr_string(pair)}.")
          end
          key, _, value = pair.partition(':')
          key = key.strip
          unless FIELDS.includes?(key)
            raise error("Invalid '#{PREFIX}' override key #{python_repr_string(key)}.")
          end
          literals[key] = literal!(value.strip)
        end

        directive = Directive.new(
          present: true,
          block_start_string: string_field("block_start_string", literals),
          block_end_string: string_field("block_end_string", literals),
          variable_start_string: string_field("variable_start_string", literals),
          variable_end_string: string_field("variable_end_string", literals),
          comment_start_string: string_field("comment_start_string", literals),
          comment_end_string: string_field("comment_end_string", literals),
          line_statement_prefix: string_field("line_statement_prefix", literals, allow_none: true),
          line_comment_prefix: string_field("line_comment_prefix", literals, allow_none: true),
          trim_blocks: bool_field("trim_blocks", literals),
          lstrip_blocks: bool_field("lstrip_blocks", literals),
          newline_sequence: newline_sequence_field(literals),
          keep_trailing_newline: bool_field("keep_trailing_newline", literals)
        )
        {directive, rest}
      end

      # Reads only a valid `newline_sequence` out of the header without
      # validating the rest of it, so a render can decide whether to protect
      # variable-value newlines before the directive parser runs. Any
      # malformed header renders nil here and is reported by #parse.
      def self.peek_newline_sequence(template : String) : String?
        return nil unless template.starts_with?(PREFIX)
        eol = template.index('\n')
        return nil unless eol
        line = template[PREFIX.size...eol].chomp('\r')
        result : String? = nil
        line.split(',').each do |pair|
          key, sep, value = pair.partition(':')
          next if sep.empty? || key.strip != "newline_sequence"
          raw = value.strip
          next unless python_literal_kind(raw) == "str"
          seq = begin
            parse_literal_value(raw)
          rescue Error
            next
          end
          result = seq if ["\n", "\r\n", "\r"].includes?(seq)
        end
        result
      end

      # ast.literal_eval for a directive's scalar values: quoted strings
      # and True/False booleans.
      def self.parse_literal_value(raw : String) : String
        return raw unless quoted_literal?(raw)
        decode_quote_escapes(raw[1...-1])
      end

      private def self.quoted_literal?(raw : String) : Bool
        raw.size >= 2 &&
          ((raw.starts_with?('"') && raw.ends_with?('"')) ||
            (raw.starts_with?('\'') && raw.ends_with?('\'')))
      end

      # ast.literal_eval accepts Python's case-insensitive b/br/rb prefixes;
      # TemplateOverrides validation reports their result as <class 'bytes'>.
      private def self.bytes_literal?(raw : String) : Bool
        match = raw.match(/\A(?:[bB][rR]?|[rR][bB])/)
        return false unless match
        quoted_literal?(raw[match[0].size..])
      end

      # CPython's unicode-escape decoding of a quoted literal's interior,
      # which ast.literal_eval runs on every `#jinja2:` string value. A
      # `\x41` header delimiter is the single character A, not the four
      # characters Jinja would otherwise take as the opener. An escape
      # Python does not recognize keeps its backslash; a truncated or
      # invalid numeric/named escape is a SyntaxError, worded as CPython
      # words it (ast.literal_eval reports `<unknown>, line 1`).
      private def self.decode_quote_escapes(body : String) : String
        chars = body.chars
        String.build do |io|
          i = 0
          while i < chars.size
            if chars[i] != '\\'
              io << chars[i]
              i += 1
              next
            end
            decoded, i = decode_quote_escape(chars, i)
            io << decoded
          end
        end
      end

      private def self.decode_quote_escape(chars : Array(Char), index : Int32) : {String, Int32}
        if index + 1 >= chars.size
          raise error("unterminated string literal (detected at line 1); perhaps you escaped the end quote? (<unknown>, line 1)")
        end
        marker = chars[index + 1]
        if simple = SIMPLE_ESCAPES[marker]?
          return {simple, index + 2}
        end
        case marker
        when '\n' then {"", index + 2}
        when '\r'
          {chars[index + 2]? == '\n' ? "" : "\\\r", chars[index + 2]? == '\n' ? index + 3 : index + 2}
        when '0'..'7' then octal_escape(chars, index)
        when 'x'      then hex_escape(chars, index, 2, "truncated \\xXX escape")
        when 'u'      then hex_escape(chars, index, 4, "truncated \\uXXXX escape")
        when 'U'      then hex_escape(chars, index, 8, "truncated \\UXXXXXXXX escape")
        when 'N'      then named_escape(chars, index)
        else               {"\\" + marker, index + 2}
        end
      end

      private def self.octal_escape(chars : Array(Char), start : Int32) : {String, Int32}
        value = 0
        index = start + 1
        digits = 0
        while index < chars.size && digits < 3 && chars[index] >= '0' && chars[index] <= '7'
          value = value * 8 + (chars[index].ord - '0'.ord)
          index += 1
          digits += 1
        end
        {value.unsafe_chr.to_s, index}
      end

      private def self.hex_escape(chars : Array(Char), start : Int32, digits : Int32,
                                  reason : String) : {String, Int32}
        value = 0
        index = start + 2
        consumed = 0
        while consumed < digits
          raise_escape(start, index, reason) if index >= chars.size
          digit = hex_digit(chars[index])
          raise_escape(start, index, reason) unless digit
          value = value * 16 + digit
          index += 1
          consumed += 1
        end
        raise_escape(start, index, "illegal Unicode character") if value > 0x10FFFF
        {value.unsafe_chr.to_s, index}
      end

      private def self.hex_digit(char : Char) : Int32?
        case char
        when '0'..'9' then char.ord - '0'.ord
        when 'a'..'f' then char.ord - 'a'.ord + 10
        when 'A'..'F' then char.ord - 'A'.ord + 10
        end
      end

      private def self.named_escape(chars : Array(Char), start : Int32) : {String, Int32}
        if start + 2 >= chars.size || chars[start + 2] != '{'
          raise_escape(start, start + 2, "malformed \\N character escape")
        end
        close = (start + 3...chars.size).find { |position| chars[position] == '}' }
        raise_escape(start, chars.size, "malformed \\N character escape") if close.nil?
        close = close.as(Int32)
        raise_escape(start, close, "malformed \\N character escape") if close == start + 3
        name = chars[(start + 3)...close].join
        codepoint = Krikri::UnicodeNames.lookup(name)
        raise_escape(start, close + 1, "unknown Unicode character name") unless codepoint
        {codepoint.unsafe_chr.to_s, close + 1}
      end

      private def self.raise_escape(start : Int32, stop : Int32, reason : String) : NoReturn
        position = stop <= start + 1 ? "position #{start}" : "position #{start}-#{stop - 1}"
        raise error("(unicode error) 'unicodeescape' codec can't decode bytes in #{position}: #{reason} (<unknown>, line 1)")
      end

      # Jinja2's line_statement_prefix / line_comment_prefix prose is lexed
      # by the Jinja combiner: ansible overlays both TemplateOverrides
      # fields onto its Jinja environment, so a `#jinja2:` header naming a
      # prefix makes `# for ...` lines real statements. krikri-jinja's
      # LexerOptions has no such fields, so rewrite the prefixed lines into
      # the ordinary block/comment syntax it does understand before parsing.
      def self.apply_line_prefixes(content : String, directive : Directive,
                                   options : KrikriJinja::LexerOptions) : String
        statement_prefix = prefix_or_nil(directive.line_statement_prefix)
        comment_prefix = prefix_or_nil(directive.line_comment_prefix)
        return content unless statement_prefix || comment_prefix
        LinePrefixRewriter.new(content, statement_prefix, comment_prefix, options).rewrite
      end

      private def self.prefix_or_nil(prefix : String?) : String?
        prefix && !prefix.empty? ? prefix : nil
      end

      # The mutable overlay the header is merged into before building
      # KrikriJinja::LexerOptions.
      private struct ResolvedLexerOptions
        property block_start : String
        property block_end : String
        property var_start : String
        property var_end : String
        property comment_start : String
        property comment_end : String
        property? trim_blocks : Bool
        property? lstrip_blocks : Bool
        property? keep_trailing_newline : Bool

        def initialize(@block_start : String, @block_end : String,
                       @var_start : String, @var_end : String,
                       @comment_start : String, @comment_end : String,
                       @trim_blocks : Bool, @lstrip_blocks : Bool,
                       @keep_trailing_newline : Bool)
        end

        def overlay(directive : Directive) : Nil
          if value = directive.block_start_string
            @block_start = value
          end
          if value = directive.block_end_string
            @block_end = value
          end
          if value = directive.variable_start_string
            @var_start = value
          end
          if value = directive.variable_end_string
            @var_end = value
          end
          if value = directive.comment_start_string
            @comment_start = value
          end
          if value = directive.comment_end_string
            @comment_end = value
          end
          unless (value = directive.trim_blocks).nil?
            @trim_blocks = value
          end
          unless (value = directive.lstrip_blocks).nil?
            @lstrip_blocks = value
          end
          unless (value = directive.keep_trailing_newline).nil?
            @keep_trailing_newline = value
          end
        end
      end

      # The TemplateOverrides-equivalent LexerOptions for an `#jinja2:` header
      # over a base set of option texts (task params or lookup kwargs).
      # trim_blocks defaults true (AnsibleEnvironment's override),
      # lstrip_blocks false; the header's fields replace the base for the
      # keys it names.
      def self.lexer_options(option_texts : Hash(String, String),
                             directive : Directive) : KrikriJinja::LexerOptions
        resolved = base_lexer_options(option_texts)
        resolved.overlay(directive)
        if detail = distinct_start_strings_error(resolved.block_start, resolved.var_start, resolved.comment_start)
          raise error(detail)
        end
        KrikriJinja::LexerOptions.new(
          block_start: resolved.block_start, block_end: resolved.block_end,
          var_start: resolved.var_start, var_end: resolved.var_end,
          comment_start: resolved.comment_start, comment_end: resolved.comment_end,
          trim_blocks: resolved.trim_blocks?, lstrip_blocks: resolved.lstrip_blocks?,
          keep_trailing_newline: resolved.keep_trailing_newline?
        )
      end

      # Ansible's Templar.from_kwargs raises this bare ValueError when it
      # merges the task-param override set, before the template body or its
      # is_possibly_template gate is consulted - so even plain content dies
      # with it (live-verified vs 2.21.6). The `#jinja2:` header path wraps
      # the same wording as a template syntax error instead.
      def self.distinct_start_strings_error(block_start : String, variable_start : String,
                                            comment_start : String) : String?
        return nil if [block_start, variable_start, comment_start].uniq.size == 3
        "Block, variable and comment start strings must be different."
      end

      private def self.base_lexer_options(option_texts : Hash(String, String)) : ResolvedLexerOptions
        ResolvedLexerOptions.new(
          block_start: option_texts["block_start_string"]? || "{%",
          block_end: option_texts["block_end_string"]? || "%}",
          var_start: option_texts["variable_start_string"]? || "{{",
          var_end: option_texts["variable_end_string"]? || "}}",
          comment_start: option_texts["comment_start_string"]? || "{#",
          comment_end: option_texts["comment_end_string"]? || "#}",
          trim_blocks: option_bool(option_texts["trim_blocks"]?, default: true),
          lstrip_blocks: option_bool(option_texts["lstrip_blocks"]?, default: false),
          keep_trailing_newline: option_bool(option_texts["keep_trailing_newline"]?, default: false)
        )
      end

      private def self.option_bool(raw : String?, default : Bool) : Bool
        return default unless raw
        token = raw.strip.downcase
        return true if %w[y yes on 1 true t].includes?(token)
        return false if %w[n no off 0 false f].includes?(token)
        false
      end

      private def self.error(detail : String) : Error
        Error.new(detail)
      end

      # ast.literal_eval's own failure, raised while the header is still being
      # read - see #parse for why that pass comes before dataclass validation.
      private def self.literal!(raw : String) : String
        kind = python_literal_kind(raw)
        if kind == "str"
          parse_literal_value(raw)
          return raw
        end
        return raw if kind
        raise error(INVALID_SYNTAX) unless python_expression_syntax_valid?(raw)
        raise error(MALFORMED_LITERAL)
      end

      # ast.literal_eval parses the text as a Python expression before
      # converting the AST: not valid Python is SyntaxError, while a valid
      # non-literal expression (a bare name like `true`, or `1+2`) is the
      # ValueError MALFORMED_LITERAL. Ansible surfaces both texts unchanged,
      # so a header value like `True+` must report invalid syntax.
      private def self.python_expression_syntax_valid?(raw : String) : Bool
        tokens = PythonExpressionSyntax.tokenize(raw)
        return false unless tokens
        PythonExpressionSyntax.valid?(tokens)
      end

      private def self.string_field(key : String, literals : Hash(String, String), allow_none : Bool = false) : String?
        raw = literals[key]?
        return nil unless raw
        kind = python_literal_kind(raw)
        return parse_literal_value(raw) if kind == "str"
        return nil if allow_none && kind == "NoneType"
        expected = allow_none ? "<class 'str'> or <class 'NoneType'>" : "<class 'str'>"
        raise error("TemplateOverrides.#{key} must be #{expected} instead of <class '#{kind}'>")
      end

      private def self.bool_field(key : String, literals : Hash(String, String)) : Bool?
        raw = literals[key]?
        raw ? bool!(key, raw) : nil
      end

      private def self.bool!(key : String, raw : String) : Bool
        case kind = python_literal_kind(raw)
        when "bool"
          raw == "True"
        when nil
          raise error(MALFORMED_LITERAL)
        else
          raise error("TemplateOverrides.#{key} must be <class 'bool'> instead of <class '#{kind}'>")
        end
      end

      private def self.newline_sequence_field(literals : Hash(String, String)) : String?
        raw = literals["newline_sequence"]?
        return nil unless raw
        kind = python_literal_kind(raw)
        if kind == "str"
          value = parse_literal_value(raw)
          return value if ["\n", "\r\n", "\r"].includes?(value)
        end
        repr = kind == "str" ? python_repr_string(parse_literal_value(raw)) : raw
        raise error("TemplateOverrides.newline_sequence must be one of ('\\n', '\\r\\n', '\\r') instead of #{repr}")
      end

      # Python's repr() of a string, for the header error messages that embed
      # {pair!r} / {key!r}.
      private def self.python_repr_string(value : String) : String
        quote = value.includes?('\'') && !value.includes?('"') ? '"' : '\''
        String.build do |io|
          io << quote
          value.each_char do |char|
            case char
            when '\\'  then io << "\\\\"
            when '\n'  then io << "\\n"
            when '\r'  then io << "\\r"
            when '\t'  then io << "\\t"
            when quote then io << '\\' << quote
            else            io << char
            end
          end
          io << quote
        end
      end

      # ast.literal_eval's accepted scalar shapes, by the Python TYPE NAME
      # the dataclass validator would report (dict/list/tuple included for
      # completeness - a container value fails the bool check the same way).
      private def self.python_literal_kind(raw : String) : String?
        return "bool" if raw == "True" || raw == "False"
        return "NoneType" if raw == "None"
        return "bytes" if bytes_literal?(raw)
        return "str" if quoted_literal?(raw)
        if container = container_literal_kind(raw)
          return container
        end
        return "int" if integer_literal?(raw)
        return "float" if float_literal?(raw)
        nil
      end

      # ast.literal_eval folds Python's base-prefixed and underscore-separated
      # integer forms into int constants just like decimal digits, so the
      # dataclass bool check reports <class 'int'> for them too.
      private def self.integer_literal?(raw : String) : Bool
        raw.matches?(/\A[+-]?(?:\d(?:_?\d)*|0[xX]_?[0-9a-fA-F](?:_?[0-9a-fA-F])*|0[oO]_?[0-7](?:_?[0-7])*|0[bB]_?[01](?:_?[01])*)\z/)
      end

      private def self.container_literal_kind(raw : String) : String?
        return nil if raw.size < 2
        case {raw[0], raw[-1]}
        when {'{', '}'} then "dict"
        when {'[', ']'} then "list"
        when {'(', ')'} then "tuple"
        end
      end

      private def self.float_literal?(raw : String) : Bool
        raw.matches?(/\A[+-]?(\d+\.\d*|\.\d+)([eE][+-]?\d+)?\z/) ||
          raw.matches?(/\A[+-]?\d+[eE][+-]?\d+\z/)
      end

      # One root-level opener candidate at the current scan position.
      private struct LinePrefixMatch
        getter kind : Symbol
        getter length : Int32
        getter priority : Int32
        getter opener : String
        getter body_start : Int32
        getter marker : Char?

        def initialize(@kind : Symbol, @length : Int32, @priority : Int32,
                       @opener : String, @body_start : Int32, @marker : Char? = nil)
        end
      end

      # Walks a template at root level and rewrites line-prefixed syntax,
      # leaving ordinary tags and raw blocks byte-for-byte intact. Mirrors
      # Jinja2's lexer rules: a line statement starts at a line beginning
      # after optional spaces/tabs/vertical-tab, and its end rule consumes
      # whitespace through the last newline (leaving the next line's indent);
      # a line comment starts
      # at a line beginning or after a non-whitespace character, consumes
      # its optional horizontal indent and text, and leaves the newline.
      private class LinePrefixRewriter
        @content : String
        @statement_prefix : String?
        @comment_prefix : String?
        @options : KrikriJinja::LexerOptions

        def initialize(@content : String, @statement_prefix : String?,
                       @comment_prefix : String?, @options : KrikriJinja::LexerOptions)
        end

        def rewrite : String
          io = String::Builder.new
          i = 0
          while i < @content.size
            if match = match_at(i)
              i = apply(match, io, i)
            else
              io << @content[i]
              i += 1
            end
          end
          io.to_s
        end

        private def match_at(i : Int32) : LinePrefixMatch?
          matches = [] of LinePrefixMatch
          if tag = tag_match_at(i)
            matches << tag
          end
          if statement = statement_match_at(i)
            matches << statement
          end
          if comment = comment_match_at(i)
            matches << comment
          end
          matches.max_by? { |match| {match.length, match.priority} }
        end

        # Jinja sorts its root regex alternatives by configured opener length
        # (descending) then token name, so keep the same tie-break.
        private def tag_match_at(i : Int32) : LinePrefixMatch?
          matches = [] of LinePrefixMatch
          add_tag_match(matches, i, @options.var_start, :var, 5)
          add_tag_match(matches, i, @options.block_start, :block, 1)
          add_tag_match(matches, i, @options.comment_start, :comment, 2)
          matches.max_by? { |match| {match.length, match.priority} }
        end

        private def add_tag_match(matches : Array(LinePrefixMatch), i : Int32,
                                  opener : String, kind : Symbol, priority : Int32) : Nil
          return if opener.empty?
          return unless @content[i, opener.size]? == opener
          body_start = i + opener.size
          if (ch = @content[body_start]?) && (ch == '-' || ch == '+')
            body_start += 1
          end
          matches << LinePrefixMatch.new(kind, opener.size, priority, opener, body_start)
        end

        private def statement_match_at(i : Int32) : LinePrefixMatch?
          return nil unless (prefix = @statement_prefix) && line_start?(i)
          j = i
          while (ch = @content[j]?) && (ch == ' ' || ch == '\t' || ch == '\v')
            j += 1
          end
          return nil unless @content[j, prefix.size]? == prefix
          k = j + prefix.size
          marker : Char? = nil
          if (ch = @content[k]?) && (ch == '-' || ch == '+')
            marker = ch
            k += 1
          end
          LinePrefixMatch.new(:line_statement, prefix.size, 4, prefix, k, marker)
        end

        private def comment_match_at(i : Int32) : LinePrefixMatch?
          return nil unless (prefix = @comment_prefix) && comment_anchor?(i)
          j = i
          while (ch = @content[j]?) && ch.whitespace? && ch != '\r' && ch != '\n'
            j += 1
          end
          return nil unless @content[j, prefix.size]? == prefix
          LinePrefixMatch.new(:line_comment, prefix.size, 3, prefix, j + prefix.size)
        end

        private def line_start?(i : Int32) : Bool
          return true if i.zero?
          prev = @content[i - 1]?
          prev == '\n' || prev == '\r'
        end

        private def comment_anchor?(i : Int32) : Bool
          return true if line_start?(i)
          prev = @content[i - 1]?
          prev ? !prev.whitespace? : true
        end

        private def apply(match : LinePrefixMatch, io : String::Builder, i : Int32) : Int32
          case match.kind
          when :line_statement then apply_line_statement(match, io)
          when :line_comment   then apply_line_comment(match)
          else                      apply_tag(match, io, i)
          end
        end

        # Jinja tokenizes the body with tag rules, so a string literal may span
        # raw line breaks, and ends only where its `\s*(\n|$)` rule matches at
        # a token boundary: that consumes through the last newline in the
        # whitespace run (leaving the next line's indent as data), or all
        # trailing whitespace to EOF.
        private def apply_line_statement(match : LinePrefixMatch, io : String::Builder) : Int32
          body_end, next_pos = line_statement_end_from(match.body_start)
          body = @content[match.body_start...body_end]
          io << @options.block_start
          if marker = match.marker
            io << marker
          end
          io << body
          # Line statements consume their own trailing whitespace above; `+`
          # stops trim_blocks from also eating a newline produced by the next
          # line (e.g. the surviving newline of a line comment).
          io << " +"
          io << @options.block_end
          next_pos
        end

        private def line_statement_end_from(pos : Int32) : {Int32, Int32}
          p = pos
          while p < @content.size
            ch = @content[p]
            if ch.whitespace?
              q = p
              last_newline_end = nil
              while (wc = @content[q]?) && wc.whitespace?
                last_newline_end = q + 1 if wc == '\n'
                q += 1
              end
              return {p, @content.size} if q == @content.size
              if newline_end = last_newline_end
                return {p, newline_end}
              end
              p = q
            elsif ch == '\'' || ch == '"'
              p = scan_string_literal(p) || p + 1
            else
              p += 1
            end
          end
          {p, p}
        end

        private def scan_string_literal(start : Int32) : Int32?
          quote = @content[start]
          p = start + 1
          while p < @content.size
            ch = @content[p]
            if ch == '\\'
              p += 2
            elsif ch == quote
              return p + 1
            else
              p += 1
            end
          end
          nil
        end

        private def apply_line_comment(match : LinePrefixMatch) : Int32
          line_end_from(match.body_start)
        end

        private def apply_tag(match : LinePrefixMatch, io : String::Builder, i : Int32) : Int32
          close_idx, right_strip, plus_right = scan_tag(match)
          unless close_idx
            io << @content[i..]
            return @content.size
          end
          tag_end = right_strip ? close_idx + 1 + closer_for(match.opener).size : close_idx + closer_for(match.opener).size
          if match.kind == :block && raw_tag_word?(tag_body(match, close_idx, plus_right), "raw")
            return apply_raw_block(io, i, tag_end)
          end
          after = right_strip ? consume_whitespace_from(tag_end) : tag_end
          io << @content[i...after]
          after
        end

        private def scan_tag(match : LinePrefixMatch)
          closer = closer_for(match.opener)
          comment = match.kind == :comment
          KrikriJinja::Lexer.scan_tag_end(@content, match.body_start, closer, comment)
        end

        private def tag_body(match : LinePrefixMatch, close_idx : Int32, plus_right : Bool) : String
          body = @content[match.body_start...close_idx]
          plus_right && body.ends_with?('+') ? body.rchop : body
        end

        private def closer_for(opener : String) : String
          if opener == @options.var_start
            @options.var_end
          elsif opener == @options.block_start
            @options.block_end
          else
            @options.comment_end
          end
        end

        private def raw_tag_word?(body : String, word : String) : Bool
          body.strip.gsub(/[-\s]/, "") == word
        end

        private def apply_raw_block(io : String::Builder, i : Int32, opener_end : Int32) : Int32
          found = raw_block_end(opener_end)
          unless found
            io << @content[i..]
            return @content.size
          end
          raw_end, end_right_strip = found
          after = end_right_strip ? consume_whitespace_from(raw_end) : raw_end
          io << @content[i...after]
          after
        end

        private def raw_block_end(from : Int32) : {Int32, Bool}?
          p = from
          while open = @content.index(@options.block_start, p)
            body_start = open + @options.block_start.size
            if (ch = @content[body_start]?) && (ch == '-' || ch == '+')
              body_start += 1
            end
            close_idx, right_strip, plus_right = begin
              KrikriJinja::Lexer.scan_tag_end(@content, body_start, @options.block_end)
            end
            return nil unless close_idx
            tag_end = right_strip ? close_idx + 1 + @options.block_end.size : close_idx + @options.block_end.size
            body = @content[body_start...close_idx]
            body = body.rchop if plus_right && body.ends_with?('+')
            return {tag_end, right_strip} if raw_tag_word?(body, "endraw")
            p = tag_end
          end
          nil
        end

        private def line_end_from(pos : Int32) : Int32
          p = pos
          while p < @content.size
            ch = @content[p]
            break if ch == '\n' || ch == '\r'
            p += 1
          end
          p
        end

        private def consume_whitespace_from(pos : Int32) : Int32
          p = pos
          while (ch = @content[p]?) && ch.whitespace?
            p += 1
          end
          p
        end
      end

      private enum PyTokenKind
        Name
        Number
        String
        Op
      end

      private struct PyToken
        getter kind : PyTokenKind
        getter text : String

        def initialize(@kind : PyTokenKind, @text : String)
        end
      end

      # Enough of CPython's expression lexer/parser to tell a SyntaxError
      # from a ValueError: the header values are one-line Python expressions,
      # so a tokenizer plus a recursive-descent validator covers the shapes
      # ast.literal_eval would either reject at parse or convert-and-reject.
      private class PythonExpressionSyntax
        KEYWORDS = Set{
          "False", "None", "True", "and", "as", "assert", "async", "await",
          "break", "class", "continue", "def", "del", "elif", "else", "except",
          "finally", "for", "from", "global", "if", "import", "in", "is",
          "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try",
          "while", "with", "yield",
        }
        NON_ATOM_KEYWORDS = KEYWORDS - Set{"True", "False", "None"}
        PREFIX_CHARS      = "rRbBuUfF"
        OPERATORS         = ["**", "//", "<<", ">>", "<=", ">=", "==", "!=", ":=", "...",
                             "+", "-", "*", "/", "%", "@", "&", "|", "^", "~", "<", ">",
                             "=", "(", ")", "[", "]", "{", "}", ",", ":", "."]
        BINARY_OPERATORS = {
          "or"  => {1, false, 1},
          "and" => {2, false, 1},
          "in"  => {4, false, 1},
          "is"  => {4, false, 1},
          "<"   => {4, false, 1},
          ">"   => {4, false, 1},
          "<="  => {4, false, 1},
          ">="  => {4, false, 1},
          "=="  => {4, false, 1},
          "!="  => {4, false, 1},
          "|"   => {5, false, 1},
          "^"   => {6, false, 1},
          "&"   => {7, false, 1},
          "<<"  => {8, false, 1},
          ">>"  => {8, false, 1},
          "+"   => {9, false, 1},
          "-"   => {9, false, 1},
          "*"   => {10, false, 1},
          "/"   => {10, false, 1},
          "//"  => {10, false, 1},
          "%"   => {10, false, 1},
          "@"   => {10, false, 1},
          "**"  => {12, true, 1},
          ":="  => {0, true, 1},
        }

        getter tokens : Array(PyToken)

        def self.tokenize(text : String) : Array(PyToken)?
          scanner = new(text)
          scanner.scan_all ? scanner.tokens : nil
        end

        def self.valid?(tokens : Array(PyToken)) : Bool
          new("", tokens).parse_program
        end

        def initialize(@text : String, tokens : Array(PyToken)? = nil)
          @tokens = tokens || [] of PyToken
          @index = 0
          @pos = 0
        end

        def scan_all : Bool
          while @index < @text.size
            return false unless scan_one_token
          end
          true
        end

        private def scan_one_token : Bool
          char = @text[@index]
          if char.whitespace?
            @index += 1
            true
          elsif char == '#'
            @index = @text.size
            true
          elsif (prefix_len = string_prefix_length(@index)) > 0
            scan_string(prefix_len)
          elsif quote_char?(char)
            scan_string(0)
          elsif char.ascii_number? || (char == '.' && digit_at?(@index + 1))
            scan_number
          elsif identifier_start?(char)
            scan_name
            true
          elsif (operator = match_operator)
            @tokens << PyToken.new(PyTokenKind::Op, operator)
            @index += operator.size
            true
          else
            false
          end
        end

        def parse_program : Bool
          return false if at_end?
          return false unless parse_test_or_star
          while op?(",")
            @pos += 1
            break if at_end?
            return false unless parse_test_or_star
          end
          at_end?
        end

        private def string_prefix_length(index : Int32) : Int32
          first = @text[index]?
          return 0 unless first && PREFIX_CHARS.includes?(first)
          return 1 if quote_at?(index + 1)
          second = @text[index + 1]?
          if second && PREFIX_CHARS.includes?(second) && quote_at?(index + 2) &&
             valid_prefix?("#{first}#{second}".downcase)
            return 2
          end
          0
        end

        private def valid_prefix?(prefix : String) : Bool
          ["r", "u", "b", "f", "br", "rb", "fr", "rf"].includes?(prefix)
        end

        private def scan_string(prefix_len : Int32) : Bool
          start = @index
          @index += prefix_len
          quote = @text[@index]?
          return false unless quote && quote_char?(quote)
          if triple_quote_at?(@index, quote)
            @index += 3
            return false unless scan_triple_string_body(quote)
          else
            @index += 1
            return false unless scan_single_string_body(quote)
          end
          @tokens << PyToken.new(PyTokenKind::String, @text[start...@index])
          true
        end

        private def scan_single_string_body(quote : Char) : Bool
          while @index < @text.size
            char = @text[@index]
            if char == '\\'
              return false if @index + 1 >= @text.size
              @index += 2
            elsif char == quote
              @index += 1
              return true
            elsif char == '\n' || char == '\r'
              return false
            else
              @index += 1
            end
          end
          false
        end

        private def scan_triple_string_body(quote : Char) : Bool
          while @index < @text.size
            char = @text[@index]
            if char == '\\'
              return false if @index + 1 >= @text.size
              @index += 2
            elsif char == quote && triple_quote_at?(@index, quote)
              @index += 3
              return true
            else
              @index += 1
            end
          end
          false
        end

        private def triple_quote_at?(index : Int32, quote : Char) : Bool
          @text[index]? == quote && @text[index + 1]? == quote &&
            @text[index + 2]? == quote
        end

        private def quote_char?(char : Char) : Bool
          char == '\'' || char == '"'
        end

        private def quote_at?(index : Int32) : Bool
          char = @text[index]?
          !char.nil? && quote_char?(char)
        end

        private def scan_name : Nil
          start = @index
          @index += 1
          while (char = @text[@index]?) && identifier_continue?(char)
            @index += 1
          end
          @tokens << PyToken.new(PyTokenKind::Name, @text[start...@index])
        end

        private def scan_number : Bool
          start = @index
          return false unless scan_number_body
          @tokens << PyToken.new(PyTokenKind::Number, @text[start...@index])
          true
        end

        private def scan_number_body : Bool
          if @text[@index] == '0' && (marker = @text[@index + 1]?) &&
             ['x', 'X', 'o', 'O', 'b', 'B'].includes?(marker)
            return scan_based_integer(marker)
          end
          return false unless scan_decimal_number
          if (suffix = @text[@index]?) && (suffix == 'j' || suffix == 'J')
            @index += 1
          end
          return false if identifier_continue_at?(@index)
          return false if @text[@index]? == '.'
          true
        end

        private def scan_based_integer(marker : Char) : Bool
          base = case marker.downcase
                 when 'x' then 16
                 when 'o' then 8
                 else          2
                 end
          @index += 2
          return false unless consume_digits_in_base(base)
          if (suffix = @text[@index]?) && (suffix == 'j' || suffix == 'J')
            @index += 1
          end
          return false if identifier_continue_at?(@index)
          return false if @text[@index]? == '.'
          true
        end

        private def scan_decimal_number : Bool
          int_digits = consume_digits_in_base(10)
          has_dot = scan_decimal_point(int_digits)
          return false if !int_digits && !has_dot
          scan_exponent
        end

        private def scan_decimal_point(int_digits : Bool) : Bool
          return false unless @text[@index]? == '.'
          return false if !int_digits && !digit_at?(@index + 1)
          @index += 1
          consume_digits_in_base(10)
          true
        end

        private def scan_exponent : Bool
          exp = @text[@index]?
          return true unless exp == 'e' || exp == 'E'
          @index += 1
          if (sign = @text[@index]?) && (sign == '+' || sign == '-')
            @index += 1
          end
          consume_digits_in_base(10)
        end

        private def consume_digits_in_base(base : Int32) : Bool
          count = 0
          while (char = @text[@index]?)
            if digit_in_base?(char, base)
              count += 1
              @index += 1
            elsif char == '_' && count > 0 && digit_in_base_at?(@index + 1, base)
              @index += 1
            else
              break
            end
          end
          count > 0
        end

        private def digit_in_base_at?(index : Int32, base : Int32) : Bool
          char = @text[index]?
          !char.nil? && digit_in_base?(char, base)
        end

        private def digit_in_base?(char : Char, base : Int32) : Bool
          value = case char
                  when '0'..'9' then char.ord - '0'.ord
                  when 'a'..'f' then char.ord - 'a'.ord + 10
                  when 'A'..'F' then char.ord - 'A'.ord + 10
                  else               return false
                  end
          value < base
        end

        private def digit_at?(index : Int32) : Bool
          char = @text[index]?
          !char.nil? && char.ascii_number?
        end

        private def identifier_start?(char : Char) : Bool
          char.ascii_letter? || char == '_' || char.ord > 127
        end

        private def identifier_continue?(char : Char) : Bool
          identifier_start?(char) || char.ascii_number?
        end

        private def identifier_continue_at?(index : Int32) : Bool
          char = @text[index]?
          !char.nil? && identifier_continue?(char)
        end

        private def match_operator : String?
          OPERATORS.each do |operator|
            return operator if @text[@index, operator.size]? == operator
          end
          nil
        end

        private def current : PyToken?
          @tokens[@pos]?
        end

        private def at_end? : Bool
          @pos >= @tokens.size
        end

        private def name_at?(index : Int32, text : String) : Bool
          tok = @tokens[index]?
          !tok.nil? && tok.kind == PyTokenKind::Name && tok.text == text
        end

        private def name?(text : String) : Bool
          name_at?(@pos, text)
        end

        private def op_at?(index : Int32, text : String) : Bool
          tok = @tokens[index]?
          !tok.nil? && tok.kind == PyTokenKind::Op && tok.text == text
        end

        private def op?(text : String) : Bool
          op_at?(@pos, text)
        end

        private def plain_name_at? : Bool
          tok = current
          !tok.nil? && tok.kind == PyTokenKind::Name &&
            !KEYWORDS.includes?(tok.text)
        end

        private def parse_test_or_star : Bool
          if op?("*")
            @pos += 1
            return parse_expr(0)
          end
          parse_test
        end

        private def parse_test : Bool
          return parse_lambda if name?("lambda")
          return false unless parse_expr(0)
          if name?("if")
            @pos += 1
            return false unless parse_expr(0)
            return false unless name?("else")
            @pos += 1
            return parse_test
          end
          true
        end

        private def parse_lambda : Bool
          @pos += 1
          return parse_lambda_body if op?(":")
          loop do
            return false if at_end?
            return parse_lambda_body if op?(":")
            return false unless parse_lambda_parameter
            if op?(",")
              @pos += 1
              next
            end
            return parse_lambda_body if op?(":")
            false
          end
        end

        private def parse_lambda_parameter : Bool
          if op?("/")
            @pos += 1
          elsif op?("*") || op?("**")
            @pos += 1
            return false unless plain_name_at?
            @pos += 1
          else
            return false unless plain_name_at?
            @pos += 1
          end
          if op?("=")
            @pos += 1
            return false unless parse_test
          end
          true
        end

        private def parse_lambda_body : Bool
          return false unless op?(":")
          @pos += 1
          parse_test
        end

        private def parse_expr(min_prec : Int32) : Bool
          return false unless parse_unary
          loop do
            info = binary_operator
            break unless info
            prec, right_assoc, count = info
            break if prec < min_prec
            @pos += count
            next_min = right_assoc ? prec : prec + 1
            return false unless parse_expr(next_min)
          end
          true
        end

        private def binary_operator : {Int32, Bool, Int32}?
          tok = current
          return nil unless tok
          text = tok.text
          if text == "is" && name_at?(@pos + 1, "not")
            return {4, false, 2}
          end
          if text == "not"
            return {4, false, 2} if name_at?(@pos + 1, "in")
            return nil
          end
          BINARY_OPERATORS[text]?
        end

        private def parse_unary : Bool
          if name?("not")
            @pos += 1
            return parse_expr(3)
          end
          if name?("await")
            @pos += 1
            return parse_expr(11)
          end
          if op?("+") || op?("-") || op?("~")
            @pos += 1
            return parse_expr(11)
          end
          parse_postfix_atom
        end

        private def parse_postfix_atom : Bool
          return false unless parse_atom
          loop do
            if op?(".")
              @pos += 1
              return false unless plain_name_at?
              @pos += 1
            elsif op?("(")
              return false unless parse_arguments(true)
            elsif op?("[")
              return false unless parse_subscript
            else
              break
            end
          end
          true
        end

        private def parse_atom : Bool
          tok = current
          return false unless tok
          case tok.kind
          when PyTokenKind::Name
            return false if NON_ATOM_KEYWORDS.includes?(tok.text)
            @pos += 1
            true
          when PyTokenKind::Number
            @pos += 1
            true
          when PyTokenKind::String
            @pos += 1
            skip_adjacent_strings
            true
          when PyTokenKind::Op
            case tok.text
            when "("   then parse_arguments(false)
            when "["   then parse_list_display
            when "{"   then parse_brace_display
            when "..." then @pos += 1; true
            else            false
            end
          else
            false
          end
        end

        private def skip_adjacent_strings : Nil
          loop do
            nxt = current
            break unless nxt && nxt.kind == PyTokenKind::String
            @pos += 1
          end
        end

        private def parse_arguments(allow_kwargs : Bool) : Bool
          @pos += 1
          if op?(")")
            @pos += 1
            return true
          end
          loop do
            return false unless parse_argument(allow_kwargs)
            if name?("for")
              return false unless parse_comprehension
              return false unless op?(")")
              @pos += 1
              return true
            end
            if op?(",")
              @pos += 1
              if op?(")")
                @pos += 1
                return true
              end
              next
            end
            return false unless op?(")")
            @pos += 1
            return true
          end
        end

        private def parse_argument(allow_kwargs : Bool) : Bool
          if op?("*") || op?("**")
            @pos += 1
            return parse_test
          end
          if allow_kwargs && plain_name_at? && op_at?(@pos + 1, "=")
            @pos += 2
            return parse_test
          end
          parse_test
        end

        private def parse_list_display : Bool
          @pos += 1
          if op?("]")
            @pos += 1
            return true
          end
          loop do
            return false unless parse_starred_test
            if name?("for")
              return false unless parse_comprehension
              return false unless op?("]")
              @pos += 1
              return true
            end
            if op?(",")
              @pos += 1
              if op?("]")
                @pos += 1
                return true
              end
              next
            end
            return false unless op?("]")
            @pos += 1
            return true
          end
        end

        private def parse_starred_test : Bool
          if op?("*")
            @pos += 1
          end
          parse_test
        end

        private def parse_brace_display : Bool
          @pos += 1
          if op?("}")
            @pos += 1
            return true
          end
          loop do
            return false unless parse_brace_item
            return finish_comprehension_or_close("}") if name?("for")
            if op?(",")
              @pos += 1
              if op?("}")
                @pos += 1
                return true
              end
              next
            end
            return close_if("}")
          end
        end

        private def parse_brace_item : Bool
          if op?("**")
            @pos += 1
            return parse_test
          end
          starred = op?("*")
          @pos += 1 if starred
          return false unless parse_test
          if !starred && op?(":")
            @pos += 1
            return parse_test
          end
          true
        end

        private def finish_comprehension_or_close(closer : String) : Bool
          return false unless parse_comprehension
          close_if(closer)
        end

        private def close_if(text : String) : Bool
          return false unless op?(text)
          @pos += 1
          true
        end

        private def parse_comprehension : Bool
          saw_for = false
          loop do
            if name?("for")
              saw_for = true
              @pos += 1
              return false unless parse_for_target
              return false unless name?("in")
              @pos += 1
              return false unless parse_expr(0)
            elsif name?("if")
              return false unless saw_for
              @pos += 1
              return false unless parse_expr(0)
            else
              break
            end
          end
          saw_for
        end

        private def parse_for_target : Bool
          return false unless parse_target_item
          while op?(",")
            @pos += 1
            return true if name?("in")
            return false unless parse_target_item
          end
          true
        end

        private def parse_target_item : Bool
          @pos += 1 if op?("*")
          return parse_bracket_target if op?("(") || op?("[")
          return false unless plain_name_at?
          @pos += 1
          parse_target_postfix
        end

        private def parse_bracket_target : Bool
          opener = op?("(") ? "(" : "["
          closer = opener == "(" ? ")" : "]"
          @pos += 1
          if op?(closer)
            @pos += 1
            return true
          end
          return false unless parse_for_target
          close_if(closer)
        end

        private def parse_target_postfix : Bool
          loop do
            if op?(".")
              @pos += 1
              return false unless plain_name_at?
              @pos += 1
            elsif op?("[")
              return false unless parse_subscript
            else
              return true
            end
          end
        end

        private def parse_subscript : Bool
          @pos += 1
          return false if op?("]")
          loop do
            return false unless parse_subscript_item
            if op?(",")
              @pos += 1
              if op?("]")
                @pos += 1
                return true
              end
              next
            end
            return close_if("]")
          end
        end

        private def parse_subscript_item : Bool
          if op?(":")
            @pos += 1
            return parse_subscript_slice_tail
          end
          @pos += 1 if op?("*")
          return false unless parse_test
          return true unless op?(":")
          @pos += 1
          parse_subscript_slice_tail
        end

        private def parse_subscript_slice_tail : Bool
          unless op?(":") || op?(",") || op?("]")
            return false unless parse_test
          end
          if op?(":")
            @pos += 1
            unless op?(",") || op?("]")
              return false unless parse_test
            end
          end
          true
        end
      end
    end
  end
end
