# ansible-core words every Jinja COMPILE failure "Syntax error in
# template: <jinja's own message>": Templar catches the TemplateSyntaxError
# and re-raises it through AnsibleError with that prefix, so the same text
# reaches a task's [ERROR] block, the `<<< caused by >>>` chain and the
# fatal msg.
#
# krikri raises the same failure from several layers - the hand-rolled
# evaluator, the executor (task args, loop sources, when:/changed_when:/
# failed_when:, var definitions) and the template action plugin - and each
# layer then carries, compares, strips and re-raises its text. Spelling the
# prefix at every one of those points is what made this wording diverge
# three separate times (#119 loop source, #871 failed_when:, #335/#827
# braced when:) plus #2467's TemplateOverrides report: each fix found only
# the call site the round happened to hit. This module is the single place
# the prefix is spelled, and every emitter, comparer and stripper now goes
# through it.
module Krikri
  module TemplateSyntaxErrorText
    PREFIX = "Syntax error in template: "

    # The prefix-less form of the same wording (no colon) - a raise site
    # whose exception carries no message at all still has to name the
    # failure class, and real's TemplateSyntaxError always has one.
    BARE = "Syntax error in template"

    # The one place the prefix is spelled: every emitter wraps its own
    # jinja-side detail with this. A name only reached while rendering (an
    # unknown test in a branch) already carries its runtime wording, which
    # real never calls a syntax error.
    def self.wrap(detail : String) : String
      return detail if detail.starts_with?("Error rendering template: ")
      PREFIX + detail
    end

    def self.prefixed?(message : String) : Bool
      message.starts_with?(PREFIX)
    end

    # The jinja-side detail of an already-prefixed message, unchanged for a
    # message that carries no prefix.
    def self.detail(message : String) : String
      message.lchop(PREFIX)
    end

    # The FILTER name an already-prefixed compile failure names, nil for
    # every other message: Jinja words an unresolvable filter "No filter
    # named 'x'." at compile time, which is what makes it a syntax-error
    # class failure rather than a runtime one.
    def self.unknown_filter_name(message : String) : String?
      return nil unless prefixed?(message)
      detail(message).match(/\ANo filter named '(.+)'\.\z/).try(&.[1])
    end

    # The TEST name the same wording names ("No test named 'x'.").
    def self.unknown_test_name(message : String) : String?
      return nil unless prefixed?(message)
      detail(message).match(/\ANo test named '(.+)'\.\z/).try(&.[1])
    end

    # Translate a krikri-jinja PARSER error message into Jinja2's own
    # wording for the same template syntax error, or nil when the message
    # is not a parser shape this surface knows. *source* is the template
    # or span text being compiled, used to name the innermost unclosed
    # block tag when the engine only reports the expected end tags.
    # Live-verified vs ansible-core 2.21.6 (OT-001/OT-002):
    #   {{ 1 + }}             -> unexpected 'end of print statement'
    #   {% if true %}unclosed -> Unexpected end of template. Jinja was
    #     looking for the following tags: 'elif' or 'else' or 'endif'. The
    #     innermost block that needs to be closed is 'if'.
    def self.template_parse_detail(raw_message : String, source : String? = nil) : String?
      if raw_message == "unexpected token VarEnd"
        return "unexpected 'end of print statement'"
      end
      # krikri-jinja v1.3.1 rejects postfix `.`/`[` directly after a bare
      # filter or test chain (UD-026); Jinja2 words the same compile
      # failure as the unexpected token where the print statement should
      # have ended.
      if matched = raw_message.match(/\Aunexpected token "([^"]+)" after (?:filter|test) expression\z/)
        return "expected token 'end of print statement', got '#{matched[1]}'"
      end
      if matched = raw_message.match(/\Aunexpected end of template, expected one of (.+)\z/)
        tags = matched[1].split(", ").map(&.strip).reject(&.empty?)
        return nil if tags.empty?
        quoted = tags.map { |tag| "'#{tag}'" }
        listed = quoted.join(" or ")
        innermost = innermost_open_block_tag(tags, source)
        return "Unexpected end of template. Jinja was looking for the following tags: #{listed}. The innermost block that needs to be closed is '#{innermost}'."
      end
      nil
    end

    # Expected end-tag name -> the opening block tag it closes. An if-chain
    # expects 'elif'/'else'/'endif'; the other pairs name themselves.
    INNERMOST_BLOCK_TAG = {
      "elif"      => "if",
      "endif"     => "if",
      "endfor"    => "for",
      "endblock"  => "block",
      "endmacro"  => "macro",
      "endfilter" => "filter",
      "endcall"   => "call",
      "endwith"   => "with",
      "endtrans"  => "trans",
      "endraw"    => "raw",
    }

    # The block tag Jinja names as the innermost unclosed one for an
    # "unexpected end of template" error. The expected end-tag list
    # usually names it directly; otherwise scan *source* for the open/close
    # tag stack and take its top.
    private def self.innermost_open_block_tag(expected : Array(String), source : String?) : String
      expected.each do |tag|
        if mapped = INNERMOST_BLOCK_TAG[tag]?
          return mapped
        end
      end
      open_block_tag_stack(source).last? || "if"
    end

    private def self.open_block_tag_stack(source : String?) : Array(String)
      stack = [] of String
      return stack unless src = source
      src.scan(/\{%-?\s*(if|for|block|macro|filter|call|with|trans|raw|endif|endfor|endblock|endmacro|endfilter|endcall|endwith|endtrans|endraw)\b/) do |matched|
        tag = matched[1].to_s
        if tag.starts_with?("end")
          stack.pop unless stack.empty?
        elsif stack.last? != "raw"
          stack << tag
        end
      end
      stack
    end
  end
end
