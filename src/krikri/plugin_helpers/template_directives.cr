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
        if [resolved.block_start, resolved.var_start, resolved.comment_start].uniq.size != 3
          raise error("Block, variable and comment start strings must be different.")
        end
        KrikriJinja::LexerOptions.new(
          block_start: resolved.block_start, block_end: resolved.block_end,
          var_start: resolved.var_start, var_end: resolved.var_end,
          comment_start: resolved.comment_start, comment_end: resolved.comment_end,
          trim_blocks: resolved.trim_blocks?, lstrip_blocks: resolved.lstrip_blocks?,
          keep_trailing_newline: resolved.keep_trailing_newline?
        )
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
        return "int" if raw.matches?(/\A[+-]?\d+\z/)
        return "float" if float_literal?(raw)
        nil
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
    end
  end
end
