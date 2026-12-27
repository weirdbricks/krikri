require "krikri-jinja/krikri_jinja"

# Jinja's wording for an EXPRESSION compile failure. ansible-core compiles
# `var:`/`that:` arguments as expressions, so a parse failure there reaches
# the task as "Syntax error in expression: <jinja's message>". The engine
# words the message itself; the one thing it leaves out is the location
# suffix Jinja appends when the lexer fails on the very first token, which
# happens before `compile_expression` starts rewriting tracebacks
# (live-verified vs 2.21.6 on `that: "'abc"`).
module Krikri
  module JinjaSyntaxText
    def self.detail(error : KrikriJinja::TemplateError, source : String) : String
      # Real compiles the stripped expression, so offsets count from there.
      first = KrikriJinja::Lexer.new(source.lstrip).expression_tokens.first?
      first && first.type.error? ? "#{first.value}\n  line 1" : error.raw_message
    end
  end
end
