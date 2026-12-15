require "krikri-jinja/krikri_jinja"

module Krikri
  # The value a FALSE else-less inline conditional (`{{ X if false }}`)
  # yields in Jinja2: the environment-independent BASE Undefined carrying
  # only Jinja's own "no else section" reason (jinja2/compiler.py's
  # cond_expr_undefined). Ansible treats it unlike the marker an unresolved
  # name or a missing attribute produces: its `default` filter does not
  # coalesce it, a converting filter fails with that filter's plugin
  # wrapper, and variable storage refuses it (issue #2916, live-verified
  # against ansible-core 2.21.6).
  #
  # The engine has no separate class for the value, so it is recognized by
  # the shape only it has: a NON-strict Undefined that is not chainable and
  # carries no name. A missing NAME always carries the name (JinjaVarResolver)
  # and an attribute/key miss carries a hint. An engine release that does add
  # a dedicated class carries the same reason as its hint, which is why the
  # hint prefix is checked first.
  module NoElseUndefined
    # jinja2's cond_expr_undefined reason, whose tail is
    # "evaluated to false and no else section was defined.".
    HINT_PREFIX = "the inline if-expression on line "

    # The reason text for the value found on *line*.
    def self.hint(line : Int32) : String
      "#{HINT_PREFIX}#{line} evaluated to false and no else section was defined."
    end

    # True when *message* is Jinja's no-else reason (an engine that attaches
    # it as the value's hint says so instead of leaving it nameless).
    def self.hint?(message : String) : Bool
      message.starts_with?(HINT_PREFIX)
    end

    # True when *value* is the false else-less inline conditional's value.
    def self.marker?(value : KrikriJinja::Undefined?) : Bool
      return false unless value
      return true if (hint = value.hint) && hint?(hint)
      !value.strict? && !value.chainable && value.name.nil? && value.hint.nil?
    end

    # The message the engine raises when something READS the value, which
    # is not the value itself: only a genuine name miss names a variable,
    # and this shape has none.
    BASE_UNDEFINED_READ = "'missing' is undefined"

    # True when *message* is the engine reading the value above rather than
    # some other undefined flowing through the same filter.
    def self.read_message?(message : String) : Bool
      hint?(message) || message == BASE_UNDEFINED_READ
    end
  end
end
