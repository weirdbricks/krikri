# Jinja's own wording for an EXPRESSION compile failure, translated from
# the engine's token names. ansible-core compiles `var:`/`that:` arguments
# as expressions, so a parse failure there reaches the task as
# "Syntax error in expression: <jinja's message>" - and the engine's
# parser words its refusals differently ("unexpected token after
# expression" is Jinja's "chunk after expression", "unexpected token
# VarEnd" is "unexpected 'end of template'", ...). The translation is
# keyed on the raw source too, because a couple of Jinja spellings depend
# on the expression's own shape (an unclosed paren reports a different
# token than a stray one). Shared by assert:'s `that:` chain and debug:'s
# `var:` evaluation, the two places ansible compiles an expression.
module Krikri
  module JinjaSyntaxText
    def self.detail(detail : String, raw : String) : String
      end_of_template_detail(detail) || token_detail(detail, raw)
    end

    # Jinja's own spelling of the engine's parser token names.
    private def self.token_detail(detail : String, raw : String) : String
      case detail
      when "unexpected token VarEnd"
        raw.includes?("(") && !raw.includes?(")") ? "unexpected end of template, expected ')'." : "unexpected 'end of template'"
      when /^unclosed/
        "unexpected char \"'\" at 0\n  line 1"
      when "unexpected token after expression"
        raw.rstrip.ends_with?(")") && raw.count("(") < raw.count(")") ? "unexpected ')'" : "chunk after expression"
      when /^unexpected character (.+)\z/
        bad_char_detail($1, raw)
      when /^expected test name after 'is'/
        "unexpected end of template, expected 'name'."
      when /^expected "(.+?)", got ".*"/
        unexpected_token_detail($1)
      when /^unexpected "(.*)"\z/
        %(unexpected '#{$1}')
      else
        detail
      end
    end

    # A parser that ran off the end names the token it wanted in the
    # engine's own form (`expected ")", got "}}"`); Jinja words the same
    # failure "unexpected end of template, expected ')'.".
    private def self.end_of_template_detail(detail : String) : String?
      match = detail.match(/\Aexpected "(.+?)", got "(?:\}\}|)"\z/m) || return nil
      "unexpected end of template, expected '#{match[1]}'."
    end

    private def self.bad_char_detail(ch : String, raw : String) : String
      at = bad_char_offset(raw, ch)
      at.zero? ? "unexpected char #{ch} at 0\n  line 1" : "unexpected char #{ch} at #{at}"
    end

    private def self.unexpected_token_detail(tok : String) : String
      if tok == "}}" || tok == "}"
        "unexpected end of template, expected ')'."
      elsif tok == ")"
        "unexpected ')'"
      else
        %(unexpected '#{tok}')
      end
    end

    # The offset Jinja's lexer reports for a bad character: the first
    # occurrence outside a string literal (a quote in the text is what
    # makes Jinja append its line-1 suffix at offset 0 - the unterminated
    # string probe).
    private def self.bad_char_offset(raw : String, quoted_ch : String) : Int32
      ch = quoted_ch.strip("'\"")
      return 0 if ch.empty?
      in_squote = false
      in_dquote = false
      raw.each_char_with_index do |cur, idx|
        if cur == '\'' && !in_dquote
          in_squote = !in_squote
        elsif cur == '"' && !in_squote
          in_dquote = !in_dquote
        elsif cur.to_s == ch && !in_squote && !in_dquote
          return idx
        end
      end
      raw.index(ch) || 0
    end
  end
end
