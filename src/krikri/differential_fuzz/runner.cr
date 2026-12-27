require "json"
require "../variable_substitutor"

module Krikri::DifferentialFuzz
  enum Status
    Agree
    BothErrored
    OneErrored
    Mismatch
  end

  class Outcome
    getter expr : String, status : Status
    getter hand_value : String?, jinja_value : String?
    getter hand_error : String?, jinja_error : String?
    getter known_name : String?

    def initialize(@expr : String, @status : Status, @hand_value : String? = nil,
                   @jinja_value : String? = nil, @hand_error : String? = nil,
                   @jinja_error : String? = nil, @known_name : String? = nil)
    end

    def error_class(text : String?) : String
      text ? text.split(":").first? || text : "-"
    end

    # A shrink-friendly identity of the disagreement: error CLASS only
    # (messages embed the expression text, which changes as the tree
    # shrinks), plus the exact rendered pair for a value mismatch.
    def signature : String
      case status
      when .both_errored?
        "botherr|#{error_class(hand_error)}|#{error_class(jinja_error)}"
      when .one_errored?
        "oneerr|#{error_class(hand_error)}|#{error_class(jinja_error)}"
      when .mismatch?
        "mis|#{hand_value}|#{jinja_value}"
      else
        "ok"
      end
    end

    def disagreement? : Bool
      status.one_errored? || status.mismatch?
    end

    def describe(io : IO) : Nil
      io << "expression: " << expr << '\n'
      io << "kind:       " << status
      io << " [known: " << known_name << ']' if known_name
      io << '\n'
      io << "hand-rolled: " << (hand_error || hand_value) << '\n'
      io << "krikri-jinja: " << (jinja_error || jinja_value) << '\n'
    end
  end

  # Runs the SAME generated expression through both evaluators and
  # compares them at the JSON-compact string level:
  #
  # - hand-rolled side: `ExpressionEvaluator#evaluate` (the entry point
  #   `VarSubstitutor#substitute` uses for a plain `{{ }}` span; lenient,
  #   "undefined" sentinel).
  # - krikri-jinja side: `JinjaRenderer#evaluate_value!` (the delegation
  #   target, raw structured JSON::Any) rendered through the SAME
  #   `VariableLookup#format_value` convention the hand-rolled side uses
  #   for its own structured results, so container/bool/float spellings
  #   are compared under one convention instead of flooding on format.
  #
  # Agreement: identical strings, OR both sides parse as numbers and are
  # numerically equal (int-vs-float spellings like "3" vs "3.0" are
  # formatting, not semantics). Both sides raising on the same input is
  # agreement on invalid input. One side raising while the other returns
  # a value, or differing values, is a disagreement - either a real bug
  # or a documented deliberate limit, for the caller to classify.
  class Runner
    # Disagreement shapes already triaged against Jinja2 3.1.6 and
    # this codebase's own conventions, reported as known differences
    # instead of findings. Each predicate is kept as tight as the class it
    # describes so a NEW divergence in the same neighborhood still
    # surfaces; the unfiltered strict view is always available via
    # `bin/differential_fuzz` output. Details live in KNOWN_MISSING.md's
    # differential-harness entry.
    #
    # 2026-09-27: the three originally-triaged classes were FIXED (strict
    # ordering-comparison operand classes, strict `*`/`/`/`//` operand
    # classes plus Python repeat semantics, unary-minus strictness, and
    # the undefined-ternary sentinel unification - see KNOWN_MISSING.md's
    # git history) and their predicates were REMOVED, so a regression in
    # any of them now surfaces as a finding again. What remains is the
    # deliberately-scoped-down residual leniency, split into three tight
    # message/shape families.
    private record KnownDifference, name : String, matches : Proc(Outcome, Bool)

    # Jinja error messages meaning "a FILTER received an operand/value of
    # the wrong type" - the FilterEngine's per-filter argument leniency
    # (`| sum` on strings, `| list` on a scalar, `| abs` on a string,
    # `| length` on a bool, `| first` on an empty sequence, ...), which
    # the hand-rolled side answers leniently. Deliberately out of scope
    # for the strictness fixes (per-filter argument validation is its own
    # project).
    FILTER_OPERAND_LENIENCE = [
      /has no length/, /has no len\(\)/, /is not iterable/, /unhashable type/,
      /'[<>]' not supported between instances of/,
      /cannot convert .+ to list/,
      /expects a number/, /No first item/, /No last item/,
      /sequence was empty/, /unsupported operand type\(s\) for \+/,
      /dictsort expects/, /is not callable/, /cannot interpret the precision/,
      /expects a mapping/,
    ]

    # Whether *expr* is a nested/compound shape rather than a bare
    # comparison: ternary conditions, `and`/`or` value selectors, `is`
    # tests, `not`-prefixed conditions, or filter-piped operands. Those
    # route through fallback evaluators (ConditionalEvaluator, the
    # heuristic `not (...)`/lookup fallbacks) whose comparison handling
    # is still class-lenient.
    def self.nested_condition_shape?(expr : String) : Bool
      stripped = expr.strip
      stripped.includes?(" if ") || stripped.includes?(" and ") || stripped.includes?(" or ") ||
        stripped.includes?(" is ") || stripped.starts_with?("not ") ||
        stripped.starts_with?("(") || stripped.includes?("|")
    end

    KNOWN_DIFFERENCES = [
      # RESIDUAL after the 2026-09-27 out-of-range fix (krikri-jinja
      # v0.4.21 now raises like Ansible for an out-of-range
      # list/tuple index, an integer subscript of a None base, and any
      # chain off those strict failures): a bracket-indexed expression
      # whose BASE is itself undefined (`missing_var[9]`,
      # `dict.missing_attr[0]`). The hand-rolled side hard-fails like
      # Ansible; the engine deliberately keeps the chain off a
      # lenient undefined LENIENT, because that chain is the documented
      # load-bearing shape for `x | default(other.thing.y)` - a strict
      # chain would fail that real-Ansible-working idiom.
      KnownDifference.new("hand-strict-undefined-base-index", ->(o : Outcome) {
        o.status.one_errored? && (o.hand_error || "").includes?("None has no element") &&
        o.jinja_value == "undefined" && o.expr.includes?("[")
      }),
      # Filter-operand leniency (see FILTER_OPERAND_LENIENCE above).
      KnownDifference.new("hand-lenient-filter-operand", ->(o : Outcome) {
        if o.status.one_errored? && o.hand_value.is_a?(String) &&
           (error = o.jinja_error).is_a?(String)
          FILTER_OPERAND_LENIENCE.any? { |pattern| error.matches?(pattern) }
        else
          false
        end
      }),
      # split's separator type gate (issue #2724): an `is` TEST in
      # argument position resolves to null on the hand-rolled side, so it
      # falls into the no-separator split while real (and the engine)
      # raise "must be str or None, not bool".
      KnownDifference.new("hand-split-separator-type", ->(o : Outcome) {
        o.status.one_errored? && o.hand_value.is_a?(String) &&
        (error = o.jinja_error).is_a?(String) && error.includes?("must be str or None")
      }),
      # Remaining "cannot compare" leniency, split by shape:
      # - nested/compound shapes (see nested_condition_shape?): the
      #   fallback evaluators are still class-lenient there;
      # - bare Bool-vs-String and numeric-String-vs-number orderings: the
      #   codebase's documented string-heavy-pipeline leniency (module
      #   stdout values are strings; `"7" < 10` compares numerically on
      #   purpose). KNOWN HOLE, documented honestly: a regression of the
      #   2026-09-27 fixes for non-numeric-string-vs-number and
      #   bool-vs-non-numeric-string orderings produces the same jinja
      #   message and would be masked by this predicate - the
      #   container/None-vs-anything regression classes produce DIFFERENT
      #   messages (Hash/Array/Nil/Undefined in the compare error) and
      #   still surface as findings.
      KnownDifference.new("hand-lenient-nested-or-string-comparison", ->(o : Outcome) {
        if o.status.one_errored? && o.hand_value.is_a?(String) &&
           (error = o.jinja_error).is_a?(String) &&
           (error.includes?("cannot compare") || error.includes?("has no element"))
          # Nested/compound shapes (ternary conditions, `and`/`or` value
          # selectors, `is` tests, `not (...)` fallbacks, filter-piped
          # operands - see nested_condition_shape?) route through fallback
          # evaluators that are still class-lenient, for comparison-type
          # errors AND for the engine's out-of-range subscript failure
          # (a `| replace(x, list[0])` argument, a `not (list[9])` wrap).
          if Runner.nested_condition_shape?(o.expr)
            true
          else
            # Bare comparisons: only the deliberate string-heavy-pipeline
            # leniencies. KNOWN HOLE, documented honestly: a regression of
            # the 2026-09-27 fixes for non-numeric-string-vs-number and
            # bool-vs-non-numeric-string orderings produces the same jinja
            # message and would be masked by this predicate - the
            # container/None-vs-anything regression classes produce
            # DIFFERENT messages (Hash/Array/Nil/Undefined in the compare
            # error) and still surface as findings.
            error.matches?(/cannot compare (String and (Int64|Float64)|(Int64|Float64) and String|Bool and String|String and Bool)/)
          end
        else
          false
        end
      }),
      # Constructs the heuristic parser does not implement or answers
      # through its plain-lookup fallback, where the engine raises:
      # `not (...)` wrapped around an unimplemented inner construct,
      # unary-minus-with-subscript corner shapes, generator-built
      # malformed syntax, and bare-callable attribute references
      # (`str.count`). The hand side answers "undefined"/a fallback value
      # where Jinja2 raises. (`%` modulo used to belong here too, until
      # issue #967 implemented it in split_top_level_mult_div.)
      KnownDifference.new("hand-lenient-unimplemented-construct", ->(o : Outcome) {
        if o.status.one_errored? && o.hand_value.is_a?(String) &&
           (error = o.jinja_error).is_a?(String)
          /unsupported operand|cannot negate|not all arguments converted/.matches?(error) ||
          /integer division|division by zero/.matches?(error) ||
          /chunk after expression|expected token|unexpected '/.matches?(error) ||
          /' is undefined|is undefined'/.matches?(error) ||
          /has no attribute|not JSON-compatible/.matches?(error) ||
          /Cast from .+ to String failed/.matches?(error)
        else
          false
        end
      }),
    ]

    getter vars : Hash(String, JSON::Any)

    # When false, triaged known differences are reported as findings too
    # (the unfiltered strict view).
    property? classify_known_differences : Bool = true

    def initialize(@vars : Hash(String, JSON::Any) = Fixtures.build)
      @evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(@vars)
      @renderer = Krikri::VariableSubstitutor::JinjaRenderer.new(@vars)
      @lookup = Krikri::VariableSubstitutor::VariableLookup.new(@vars)
    end

    def run(expr : String) : Outcome
      hand_value : String? = nil
      hand_error : String? = nil
      jinja_value : String? = nil
      jinja_error : String? = nil
      begin
        hand_value = @evaluator.evaluate(expr)
      rescue e
        hand_error = "#{e.class.name}: #{e.message}"
      end
      begin
        value = @renderer.evaluate_value!(expr)
        jinja_value = value ? @lookup.format_value(value) : "undefined"
      rescue e
        jinja_error = "#{e.class.name}: #{e.message}"
      end
      status = classify(hand_value, hand_error, jinja_value, jinja_error)
      outcome = Outcome.new(expr, status, hand_value, jinja_value, hand_error, jinja_error)
      if outcome.disagreement? && classify_known_differences? && (known = known_difference(outcome))
        Outcome.new(expr, status, hand_value, jinja_value, hand_error, jinja_error, known)
      else
        outcome
      end
    end

    private def known_difference(outcome : Outcome) : String?
      KNOWN_DIFFERENCES.find(&.matches.call(outcome)).try(&.name)
    end

    private def classify(hand_value : String?, hand_error : String?, jinja_value : String?, jinja_error : String?) : Status
      if hand_error && jinja_error
        Status::BothErrored
      elsif hand_error || jinja_error
        Status::OneErrored
      elsif agree?(hand_value || "", jinja_value || "")
        Status::Agree
      else
        Status::Mismatch
      end
    end

    private def agree?(hand : String, jinja : String) : Bool
      return true if normalize(hand) == normalize(jinja)
      hand_f = hand.to_f?
      jinja_f = jinja.to_f?
      !hand_f.nil? && !jinja_f.nil? && hand_f == jinja_f
    end

    # Object addresses in leaked reprs (a lazy generator rendered into
    # text, e.g. `list | unique ~ 'x'`) differ run to run; the leak itself
    # is identical on both sides, so addresses are not semantic.
    private def normalize(text : String) : String
      # Case-insensitive on purpose: a leaked repr piped through `| upper`
      # (`list | reverse | upper`) capitalizes the "0X..." prefix and hex
      # digits too.
      text.gsub(/0[xX][0-9a-fA-F]+/, "0xX")
    end
  end

  # Greedy subtree shrinker: repeatedly tries collapsing each subtree to
  # one of its direct children or a minimal literal, keeping any change
  # that reproduces the SAME disagreement signature. Bounded trials so a
  # stubborn case can't spin.
  class Shrinker
    MINIMAL_LITERALS = [
      Literal.new(JSON::Any.new(0_i64)),
      Literal.new(JSON::Any.new(1_i64)),
      Literal.new(JSON::Any.new("x")),
      Literal.new(JSON::Any.new(true)),
      Literal.new(JSON::Any.new(nil)),
    ] of Node

    def initialize(@runner : Runner, @max_trials : Int32 = 600)
    end

    def shrink(node : Node, signature : String) : Node
      current = node
      trials = 0
      loop do
        replacement = find_reduction(current, signature, trials)
        break if replacement.nil?
        current = replacement
        trials += 1
        break if trials >= @max_trials
      end
      current
    end

    private def find_reduction(current : Node, signature : String, trials : Int32) : Node?
      return nil if trials >= @max_trials
      targets = [] of Node
      current.each_node { |subtree| targets << subtree }
      targets.each do |target|
        candidates = target.children.map { |child| child.as Node } + MINIMAL_LITERALS
        candidates.each do |candidate|
          trial = current.replace(target, candidate)
          next if trial.to_expr == current.to_expr
          outcome = @runner.run(trial.to_expr)
          return trial if outcome.signature == signature
          trials += 1
          return nil if trials >= @max_trials
        end
      end
      nil
    end
  end
end
