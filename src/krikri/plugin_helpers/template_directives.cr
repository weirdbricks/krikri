require "krikri-jinja/krikri_jinja"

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

      # The literal_eval ValueError's text with the unmatchable address
      # placeholder (real embeds a per-process <ast.Name object at 0x...>).
      MALFORMED_LITERAL = "malformed node or string on line 1: <ast.Name object at 0x000000000000>"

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
          seq = parse_literal_value(raw)
          result = seq if ["\n", "\r\n", "\r"].includes?(seq)
        end
        result
      end

      # ast.literal_eval for a directive's scalar values: quoted strings
      # (basic Python escapes) and True/False booleans.
      def self.parse_literal_value(raw : String) : String
        return raw unless quoted_literal?(raw)
        decode_quote_escapes(raw[1...-1])
      end

      private def self.quoted_literal?(raw : String) : Bool
        raw.size >= 2 &&
          ((raw.starts_with?('"') && raw.ends_with?('"')) ||
            (raw.starts_with?('\'') && raw.ends_with?('\'')))
      end

      private def self.decode_quote_escapes(body : String) : String
        out = String::Builder.new
        i = 0
        while i < body.size
          char = body[i]
          if char == '\\' && i + 1 < body.size
            i += 1
            out << decode_quote_escape(body[i])
          else
            out << char
          end
          i += 1
        end
        out.to_s
      end

      private def self.decode_quote_escape(char : Char) : Char
        case char
        when 'n'  then '\n'
        when 'r'  then '\r'
        when 't'  then '\t'
        when '\\' then '\\'
        when '"'  then '"'
        when '\'' then '\''
        else           char
        end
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
        return raw if python_literal_kind(raw)
        raise error(MALFORMED_LITERAL)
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
      # after optional spaces/tabs/vertical-tab, and consumes all trailing
      # whitespace (including following blank lines); a line comment starts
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

        # Jinja's line-statement end rule consumes `\s*(\n|$)` greedily, so
        # emitted output drops the whole line ending and any blank lines after.
        private def apply_line_statement(match : LinePrefixMatch, io : String::Builder) : Int32
          line_end = line_end_from(match.body_start)
          body = @content[match.body_start...line_end]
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
          consume_whitespace_from(line_end)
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
    end
  end
end
