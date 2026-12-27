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
  end
end
