require "./jinja_syntax_text"
require "./undefined_variable_error"
require "json"
require "./expression_failure"
require "./lookup_replay"
require "./ansible_config"
require "./python_re_error"
require "./attribute_miss_wording"
require "./unsafe_values"
require "./test_precedence"
require "./plugin_failure"
require "./unknown_filter"
require "./engine_plugin_argument_error"
require "krikri-jinja/krikri_jinja"
require "./jinja_host_context"
require "./variable_substitutor/filter_engine"
require "./variable_substitutor/quote_scan_state"
require "./variable_substitutor/variable_lookup"
require "./variable_substitutor/expression_evaluator"
require "./variable_substitutor/jinja_renderer"
require "./vault"
require "./timing_profile"
require "./debug_messages"
require "./unicode_names_data"
require "./task_executor/result_display"

module Krikri
  # ConditionalEvaluator - Evaluates Ansible when: conditions
  # Supports:
  # - Equality: ==, !=
  # - Comparison: <, >, <=, >=
  # - Boolean: and, or, not
  # - Membership: in
  # - Existence: is defined, is not defined
  # - Truthiness: bare variable names

  # A FILTER plugin's runtime failure - same wrapper shape as the test
  # plugin one ("The filter plugin '<fqcn>' failed: <cause>").
  class FilterPluginError < ExpressionFailure
    getter cause_text : String

    # The chain record real prints AFTER its wrapper line, when the plugin's
    # own Python exception carried the offending value as its `obj`: ansible's
    # SourceContext then renders an `Origin: <unknown>` block holding that
    # value's str(), so the failure chains one level deeper than the plain
    # filter failure every other raise here produces (nil, issue #2487).
    getter cause_record : String?

    def initialize(message : String, @cause_text : String, @cause_record : String? = nil)
      super(message)
    end
  end

  # The TemplateError twin of FilterPluginError for a filter plugin failure.
  # krikri-jinja re-raises TemplateError subclasses untouched but wraps any
  # other exception in a plain TemplateError, so this type carries the cause
  # text/record (plus structured Origin/help pieces) across the engine call;
  # every surface converts it back via PluginFailure.filter_plugin_error or
  # reports its structured fields directly (issue #3606).
  class FilterPluginTemplateError < KrikriJinja::TemplateError
    getter cause_text : String
    getter cause_record : String?
    getter cause_origin : String?
    getter cause_help : String?

    def initialize(message : String, @cause_text : String, @cause_record : String? = nil,
                   @cause_origin : String? = nil, @cause_help : String? = nil)
      super(message, 0)
    end
  end

  # The test-plugin twin of FilterPluginTemplateError: a non-strict render
  # (a template FILE) still has to carry the Origin block and help text an
  # offending test argument attaches to its plugin failure (issue #3921).
  class TestPluginTemplateError < KrikriJinja::TemplateError
    getter cause_text : String
    getter cause_record : String?
    getter cause_origin : String?
    getter cause_help : String?

    def initialize(message : String, @cause_text : String, @cause_record : String? = nil,
                   @cause_origin : String? = nil, @cause_help : String? = nil)
      super(message, 0)
    end
  end

  # A TEST PLUGIN's runtime failure: ansible-core wraps it as
  # "The test plugin '<fqcn>' failed: <cause>" (issue #1365). Only a cause
  # raised inside the plugin's own `except` gets a separate innermost stanza;
  # a validation error stays on the wrapper line (cause_text nil).
  class TestPluginError < ExpressionFailure
    getter cause_text : String?
    getter cause_record : String?

    def initialize(message : String, @cause_text : String? = nil, @cause_record : String? = nil)
      super(message)
    end

    # The engine re-wraps a test plugin failure in a `{% %}` block tag as a
    # runtime TemplateError; recover the plugin's own wording so the task fails
    # exactly as for a `{{ }}` test failure (issue #2439).
    def self.executed_detail(message : String?) : String?
      text = message.try(&.sub(/\Aline \d+: /, ""))
      return nil unless text
      return nil unless text.starts_with?("The test plugin '")
      text
    end
  end

  module ConditionalEvaluator
    # Precompiled regular expressions for condition parsing.
    # Eliminates runtime regex compilation in hot `when:` and test paths.
    # `version_compare` is Ansible's older alias for the `version`
    # test; accept it here so the quoted operator argument (`'>='`) is
    # not mistaken for a top-level comparison operator (misparse
    # hard-failed the common `x is version_compare(min, '>=')` idiom).
    REGEX_VERSION_TEST    = /\A(.+?)\s+is\s+(version|version_compare)\(/
    REGEX_SUBSET_TEST     = /^(.+?)\s+is\s+(not\s+)?(issubset|issuperset|subset|superset|contains)\((.+)\)\s*$/
    REGEX_SAME_FILE_TEST  = /^(.+?)\s+is\s+(not\s+)?(?:is_)?same_file\((.+)\)\s*$/
    REGEX_GENERIC_IS_TEST = /\bis\s+(not\s+)?\w/
    REGEX_BARE_CALL       = /\A\w+\s*\(.*\)\z/
    # The whole-expression bare `lookup('env', LITERAL)`: its lineage origin
    # is the tagged "<environment variable 'LITERAL'>" -
    # the only lookup origin shape this engine emits in strict-conditional
    # error wording (both quote styles accept either arg spelling; the
    # arg group is picked by which capture matched).
    REGEX_ENV_LOOKUP_ORIGIN = /\Alookup\s*\(\s*['"]env['"]\s*,\s*'([^']*)'\s*\)\z|\Alookup\s*\(\s*['"]env['"]\s*,\s*"([^"]*)"\s*\)\z/

    # Process-wide compiled regex cache for dynamic `is match(...)`/`is search(...)`
    # patterns. No Mutex: krikri runs on one OS thread and there is no fiber switch
    # (IO/channel/mutex/sleep/yield) between lookup and store, so check-then-set
    # cannot interleave. If preview_mt/more workers are ever enabled, add a Mutex.
    # Bounded: when full the cache is emptied, never exceeding REGEX_CACHE_LIMIT.
    REGEX_CACHE_LIMIT = 512
    @@compiled_regex_cache = Hash(String, Regex).new

    def self.cached_regex(pattern : String, anchored : Bool, options : Regex::Options = Regex::Options::None) : Regex
      # Python's re.match only ever anchors the START of the subject, even
      # under re.M - an outer `^` would be reinterpreted as "any line
      # start" by the multiline flag, so the wrap has to be `\A`.
      source = anchored ? "\\A(?:#{pattern})" : pattern
      # Ignorecase/multiline are part of the compiled artifact, so a
      # flagged search must not reuse the bare pattern's regex.
      key = options.value == 0 ? source : "#{options.value}:#{source}"
      if (cached = @@compiled_regex_cache[key]?)
        return cached
      end
      # Compile BEFORE storing: a pattern that fails to compile raises here
      # and caches nothing, so the next call with the same pattern compiles
      # again and raises the same error.
      regex = Regex.new(source, options)
      @@compiled_regex_cache.clear if @@compiled_regex_cache.size >= REGEX_CACHE_LIMIT
      @@compiled_regex_cache[key] = regex
      regex
    end

    # Test-only: how many compiled patterns the cache holds right now.
    def self.compiled_regex_cache_size_for_test : Int32
      @@compiled_regex_cache.size
    end

    # Translate a PCRE2 pattern-compile failure into Python's re.error wording.
    # For an unterminated `[` and an unclosed `(` PCRE2 reports the END instead of
    # the offending `[`/outermost `(` (Python's choice), so relocate by scanning:
    # escapes skipped, a `]` right after `[` is a literal member, class contents
    # ignored for the paren scan. Wrap-only failures in the anchored `is match`
    # key (`\A(?:...`) shift offsets by 3.
    private def self.raise_regex_test_error(test_name : String, pattern : String, wrapped_error : Exception, anchored : Bool) : NoReturn
      error = begin
        Regex.new(pattern)
        wrapped_error
      rescue e : Regex::Error | ArgumentError
        e
      end
      raw = error.message || ""
      # The anchored `is match` cache key compiles `\A(?:<pattern>)`, so a
      # failure PCRE2 reported for the WRAP alone has its offset shifted by
      # the prefix's 3 characters.
      shift = anchored && error.same?(wrapped_error) ? -3 : 0
      # Unknown PCRE2 wording: surface it raw rather than guess.
      version_test_fail(test_name, PythonReError.message(pattern, raw, shift) || raw)
    end

    # Raised only from the `strict:` path (changed_when:/failed_when:) when the
    # condition's own value is a genuine None/null rather than a real boolean
    # operator's result. Ansible requires a literal boolean there; None raises
    # the ConditionalBooleanError wording instead of reading as false.
    class ConditionalBooleanError < Exception
      # The canonical non-boolean conditional failure, built here so sentence,
      # reported Python truthiness and native type name never drift apart.
      # *origin_clause* is the already-quoted ` at '...'` lineage clause (empty
      # when untracked).
      def self.for_result(python_truthy : Bool, native_type : String, origin_clause : String = "") : ConditionalBooleanError
        new("Conditional result (#{python_truthy ? "True" : "False"}) was derived from value of type '#{native_type}'#{origin_clause}. " \
            "Conditionals must have a boolean result.")
      end

      # The other way a conditional fails its type requirements: the result
      # is the omit sentinel, which real rejects before any type check.
      def self.omit_scalar : ConditionalBooleanError
        new("A template was resolved to an Omit scalar.")
      end
    end

    # ansible-core 2.21's label for a conditional-evaluation failure, naming
    # the clause that raised it: "A 'when' expression failed", "A
    # 'changed_when' expression failed", "An 'until' expression failed".
    # Every when:/until:/changed_when:/failed_when: emitter prefixes its
    # detail with this one label, so the block, the caused-by stanza and the
    # fatal msg can never disagree about which clause failed.
    def self.conditional_clause_label(clause_key : String) : String
      "#{clause_key == "until" ? "An" : "A"} '#{clause_key}' expression failed"
    end

    # The wrapper prefixes ansible puts around a conditional failure DETAIL.
    # The expression-render one lives at its own single place in
    # debug_messages; the other two are spelled here so the shared wording
    # table below is the only place an emitter decides between them.
    CONDITIONAL_EVALUATION_PREFIX = "Error while evaluating conditional: "
    TEMPLATE_RENDER_PREFIX        = "Error rendering template: "

    # Shared wording for a conditional clause's failure detail (when:/until:/
    # changed_when:/failed_when:/assert:/constructed groups:), so emitters cannot
    # drift. *render_phase* marks a template-render failure (real's
    # Templar.template wording); *template_origin* marks an operand TypeError
    # that killed a variable's own value, also worded as a template render.
    def self.conditional_failure_detail(ex : Exception, clause : String,
                                        render_phase : Bool = false,
                                        template_origin : Bool = false) : String
      case ex
      when ConditionalEvaluator::TemplateDelimiterError,
           ConditionalEvaluator::UntrustedExpressionError,
           ConditionalEvaluator::ConditionalBooleanError,
           Krikri::FilterPluginError,
           Krikri::TestPluginError,
           Krikri::LookupPluginError
        ex.message.to_s
      when Krikri::FilterPluginTemplateError
        ex.raw_message
      when PythonLookupRunner::LookupError, Krikri::PipeLookupError, Krikri::FirstFoundLookupError
        message = ex.message.to_s
        message.starts_with?("The lookup plugin '") ? message : "#{CONDITIONAL_EVALUATION_PREFIX}#{message}"
      when VariableSubstitutor::FilterEngine::FilterFailureError
        message = ex.message.to_s
        message.starts_with?("The filter plugin '") ? message : "#{CONDITIONAL_EVALUATION_PREFIX}#{message}"
      when VariableSubstitutor::FilterEngine::UnknownFilterError,
           VariableSubstitutor::UnknownTestError
        message = ex.message.to_s
        # A filter/test name passed to a filter argument (map/select/...) is
        # reported by the OUTER filter plugin's wrapper, not as a compile-time
        # "No filter named" syntax error. Keep any already-wrapped message
        # bare instead of reclassifying it.
        if message.starts_with?("The filter plugin '") || message.starts_with?("The test plugin '")
          message
        elsif render_phase
          TemplateSyntaxErrorText.wrap(message)
        else
          expression_syntax_error(message, clause)
        end
      when RenderExpressionError
        message = ex.message.to_s.lchop(Krikri::EXPRESSION_RENDER_PREFIX)
        prefix = render_phase && all_template_conditional?(clause.strip) ? TEMPLATE_RENDER_PREFIX : Krikri::EXPRESSION_RENDER_PREFIX
        "#{prefix}#{message}"
      when ConditionalEvaluator::OrderingTypeError
        "#{Krikri::EXPRESSION_RENDER_PREFIX}#{ex.message}"
      else
        message = ex.message.to_s
        if PlusMinusOperandError.operand_type_message?(message)
          if render_phase || template_origin
            "#{TEMPLATE_RENDER_PREFIX}#{message}"
          else
            "#{Krikri::EXPRESSION_RENDER_PREFIX}#{message}"
          end
        else
          "#{CONDITIONAL_EVALUATION_PREFIX}#{message}"
        end
      end
    end

    # Raised only when *raise_undefined* is true and a BARE or DOTTED reference
    # resolves to nothing - only a direct lookup reaching evaluate_value's
    # "not found" exit. Filter/function chains and `is <test>` keep the lenient
    # "undefined" sentinel: this evaluator's grammar gaps produce the same
    # sentinel for unrelated reasons. *raise_undefined* is independent of
    # *strict* (the final-result type check).
    class UndefinedVariableError < Krikri::UndefinedVariableError
      def initialize(message : String? = nil, blamed_name : String? = nil)
        super(message || "", blamed_name)
      end
    end

    # An ordering comparison between a string and a number: Python raises
    # TypeError and ansible fails the task (issue #219). assert:/when: frame it
    # as an expression render error; a module argument as a template error.
    # Carries the failing `{{ }}` span for the chain's innermost Origin.
    class OrderingTypeError < Exception
      include TemplatedOriginSpan
    end

    # Raised (before any substitution) when a conditional expression
    # carries template delimiters - Ansible's own failure class for an
    # expression Jinja cannot parse (see #template_delimiter_error). The
    # message is the fully composed "Syntax error in expression. ..." text.
    class TemplateDelimiterError < Exception
    end

    # Raised when a conditional-expression string literal carries an escape
    # sequence Python's unicode-escape codec rejects. Jinja lexes expression
    # literals with that codec, so real fails the clause at compile time with
    # "Syntax error in expression: <detail>". Subclasses UnknownTestError so
    # every path that already words a compile-time expression error handles it.
    class StringEscapeError < VariableSubstitutor::UnknownTestError
    end

    # Ansible's TemplateTrustCheckFailedError wording verbatim: templating
    # a multi-part conditional (see #multi_span_template_conditional?)
    # yields a string carrying no trusted tag, and its templar refuses to
    # evaluate an untrusted expression before parsing it.
    UNTRUSTED_EXPRESSION_MESSAGE = "Encountered untrusted template or expression."

    # The same error class's _default_help_text, which real prints as the
    # trailing paragraph of the chain block (never as part of the reported
    # msg).
    UNTRUSTED_EXPRESSION_HELP =
      "Templates and expressions must be defined by trusted sources such as playbooks or roles, " \
      "not untrusted sources such as module results."

    # Raised for the shape #multi_span_template_conditional? classifies.
    class UntrustedExpressionError < Exception
    end

    # Whether the conditional clause *raw*, written under the keyword
    # *clause_key* (when:/until:/changed_when:/failed_when:/assert that:),
    # is a `!unsafe`-tagged string whose expression ansible-core's
    # templating trust check refuses before compiling it (issue #2949).
    def self.untrusted_conditional?(clause_key : String, raw : String, vars : Hash(String, JSON::Any)) : Bool
      UnsafeValues.tagged_string_under?(clause_key, raw) || untrusted_indirection?(raw, vars)
    end

    # A whole-`{{ }}` clause is rendered and a string result is then
    # evaluated as an expression, which the same trust check refuses when the
    # string came from untrusted data (issue #2967).
    private def self.untrusted_indirection?(raw : String, vars : Hash(String, JSON::Any)) : Bool
      clause = raw.strip
      return false unless all_template_conditional?(clause)
      inner = VarSubstitutor.whole_span_expression(clause)
      texts = untrusted_texts(inner, vars)
      return false if texts.empty? || Krikri.probe_has_side_effecting_call?(inner, vars)

      rendered = begin
        VariableSubstitutor::JinjaRenderer.new(vars, decode: true).evaluate_value!(inner).try(&.as_s?)
      rescue
        # The ordinary evaluation that follows reports the render failure.
        nil
      end
      return false unless rendered
      texts.any? { |text| rendered.includes?(text) }
    end

    REGEX_REFERENCE_PATH = /(?<![\w.'"])[A-Za-z_]\w*(?:\.\w+|\[\d+\]|\['\w+'\]|\["\w+"\])*/

    # The non-empty untrusted strings *expr* reads: a `!unsafe` variable, a
    # string inside a registered module result, or either behind a variable
    # that is itself a template. Trust is deliberately under-reported - a
    # copy made by set_fact: is not followed - because refusing a trusted
    # expression would fail a task real runs.
    private def self.untrusted_texts(expr : String, vars : Hash(String, JSON::Any), depth : Int32 = 0) : Array(String)
      texts = [] of String
      return texts if depth > 5
      expr.scan(REGEX_REFERENCE_PATH) do |match|
        segments = match[0].scan(/\w+/).map(&.[0])
        value = vars[segments.first]?
        segments.skip(1).each do |segment|
          value = case container = value.try(&.raw)
                  when Hash  then container[segment]?
                  when Array then segment.to_i?.try { |index| container[index]? }
                  end
        end
        next unless text = value.try(&.as_s?)
        next if text.empty?
        if text.includes?("{{")
          texts.concat(untrusted_texts(text, vars, depth + 1))
        elsif registered_result?(vars, segments.first) ||
              (!UnsafeValues.native_value?(text) &&
              UnsafeValues.unsafe_for?(segments.reverse_each.find { |segment| !segment.to_i? }, text))
          texts << text
        end
      end
      texts
    end

    # set_fact: names share the registry, but only a module result is
    # untrusted whatever it holds.
    private def self.registered_result?(vars : Hash(String, JSON::Any), name : String) : Bool
      VarSubstitutor.unsafe_root?(vars, name) && !!vars[name]?.try(&.as_h?).try(&.has_key?("changed"))
    end

    # Delimiters anywhere but at both ENDS compile as a raw Jinja EXPRESSION,
    # so a balanced `{{ ... }}` outside a string literal is a TemplateSyntaxError.
    # Returns nil for whole-template conditionals, multi-span shapes (see
    # #multi_span_template_conditional?, consulted first), and `{{ }}` inside
    # string literals. A balanced `{{` dies expecting `:`; unclosed runs off the end.
    def self.template_delimiter_error(condition : String) : String?
      stripped = condition.strip
      return nil if all_template_conditional?(stripped)
      start = outside_quotes_open_braces_index(stripped)
      return nil unless start

      suffix = stripped.index("}}", start) ? "expected token ':', got '}'" : "unexpected end of template, expected ':'."
      "Syntax error in expression. Template delimiters are not supported in expressions: #{suffix}"
    end

    # Real compiles a conditional before evaluating any operand: the wording
    # for one Jinja's parser refuses, or nil. A clause that is wholly a
    # template is compiled as one; other delimiter shapes have their own
    # errors (#template_delimiter_error).
    def self.compile_error(condition : String) : String?
      stripped = condition.strip
      if all_template_conditional?(stripped) || (stripped.starts_with?("{%") && stripped.ends_with?("%}"))
        begin
          KrikriJinja::Parser.parse(stripped)
          nil
        rescue e : KrikriJinja::TemplateError
          TemplateSyntaxErrorText.wrap(e.raw_message) if e.kind.syntax?
        end
      elsif !stripped.starts_with?("#jinja2:") && !stripped.includes?("{{") && !stripped.includes?("{%") && !stripped.includes?("{#")
        begin
          KrikriJinja.parse_expression(stripped)
          nil
        rescue e : KrikriJinja::TemplateError
          expression_syntax_error(JinjaSyntaxText.detail(e, stripped), stripped) if e.kind.syntax?
        end
      end
    end

    # Bare-expression compilation (constructed compose/keyed_groups via
    # Templar.evaluate_expression) never takes the conditional all-template
    # path, so even one whole `{{ }}` is the same delimiter error (issue #2807).
    # Same parse tail as #template_delimiter_error, without its all-template
    # exclusion. `{% %}`/`{# #}` get the sentence alone (message not emulated).
    def self.expression_template_delimiter_error(expression : String) : String?
      stripped = expression.strip
      if start = outside_quotes_open_braces_index(stripped)
        suffix = stripped.index("}}", start) ? "expected token ':', got '}'" : "unexpected end of template, expected ':'."
        return "Syntax error in expression. Template delimiters are not supported in expressions: #{suffix}"
      end
      if stripped.includes?("{%") || stripped.includes?("{#")
        return "Syntax error in expression. Template delimiters are not supported in expressions"
      end
      nil
    end

    # create_template_error appends the delimiter sentence to EVERY syntax
    # error whose raw expression merely contains a template start string
    # (is_possibly_template: `{{`/`{%`/`{#` or a leading `#jinja2:`), without
    # skipping string literals (issue #1907). concat_message drops the trailing
    # period, so it ends "in expressions: <cause>", not "expressions.:".
    def self.expression_syntax_error(message : String, expression : String) : String
      clause = if expression.starts_with?("#jinja2:") || expression.includes?("{{") ||
                  expression.includes?("{%") || expression.includes?("{#")
                 " Template delimiters are not supported in expressions."
               else
                 ""
               end
      "Syntax error in expression.#{clause}".rstrip(". ") + ": #{message}"
    end

    # Ansible rejects an empty conditional outright, on the raw clause and on
    # the all-template render's result (issue #2171).
    EMPTY_CONDITIONAL_MESSAGE = "Empty conditional expressions are not allowed."

    # Real's wording for a conditional that is neither a string nor a bare
    # boolean: _normalize_and_evaluate_conditional refuses a list, dict,
    # number or datetime before compiling anything (incl. a constructed
    # `groups:` entry, where a list of conditions is not expanded either).
    NON_STRING_CONDITIONAL_MESSAGE = "Conditional expressions must be strings."

    def self.empty_conditional?(conditional : String) : Bool
      conditional.strip.empty?
    end

    # Ansible's all-template detection: delimiters wrap the WHOLE conditional
    # with no inner `{{` breaking the span. The changed_when:/failed_when:
    # render phase also uses this shape to pick "Error rendering template:"
    # over the embedded span's "Error rendering expression:".
    def self.all_template_conditional?(conditional : String) : Bool
      conditional.size > 4 &&
        conditional.starts_with?("{{") && conditional.ends_with?("}}") &&
        !conditional[2...-2].includes?("{{")
    end

    # Embedded `{{ }}` spans render only around the WHOLE clause's constants:
    # delimiters elsewhere already raise the delimiter error, so remaining spans
    # are string constants, left verbatim once ALLOW_EMBEDDED_TEMPLATES is off
    # (issue #2948). The whole-template shape is unaffected.
    def self.render_embedded_constants?(conditional : String) : Bool
      all_template_conditional?(conditional.strip) || AnsibleConfig.embedded_templates_enabled?
    end

    # A whole-template conditional rendered to the unresolved-lookup sentinel
    # must report the missing name it came from, not a variable literally
    # called "undefined".
    def self.raise_templated_undefined_condition(clause : String, substituted : String, vars : Hash(String, JSON::Any)) : Nil
      return unless substituted == "undefined" && all_template_conditional?(clause.strip)
      if failure = Krikri.strict_undefined_probe_failure(VarSubstitutor.whole_span_expression(clause), vars)
        raise UndefinedVariableError.new(failure.message, failure.blamed_name)
      end
    end

    # Whether *conditional* carries a quoted string literal ('...' or
    # "...") whose own value contains a complete `{{ }}` span. Only spans
    # fully inside one quoted region count: a `{{` at the conditional's
    # edges is the whole-span form, and an unterminated `{{` inside a
    # string (a literal brace pair, not a template) is not a span at all.
    def self.quoted_template_constant?(conditional : String) : Bool
      quote : Char? = nil
      open_template = false
      idx = 0
      while idx < conditional.size
        ch = conditional[idx]
        if quote
          if ch == '\\'
            idx += 2
            next
          end
          if ch == quote
            quote = nil
            open_template = false
          elsif ch == '{' && conditional[idx + 1]? == '{'
            open_template = true
            idx += 1
          elsif open_template && ch == '}' && conditional[idx + 1]? == '}'
            return true
          end
        elsif ch == '\'' || ch == '"'
          quote = ch
        end
        idx += 1
      end
      false
    end

    # Whether evaluating *conditional* reaches a quoted template constant.
    # Real ansible emits the warning from Jinja's runtime _access_const
    # while evaluating the expression, so an operand short-circuited away
    # (`rc > 0 or "... {{ v }}" not in x` with rc > 0) or an unselected
    # ternary arm never warns there (issue #2972).
    def self.reaches_embedded_template_constant?(conditional : String, vars : Hash(String, JSON::Any)) : Bool
      condition = normalize_condition_whitespace(conditional).strip
      condition = unwrap_all_outer_parens(condition)
      return false if condition.empty?

      if ternary = split_ternary(condition)
        then_part = ternary[0]
        test = ternary[1].strip
        else_part = ternary[2]
        return true if reaches_embedded_template_constant?(test, vars)
        return true if Krikri.probe_has_side_effecting_call?(test, vars)
        chosen = begin
          evaluate(test, vars, false, false)
        rescue
          return false
        end
        branch = chosen ? then_part : else_part
        return reaches_embedded_template_constant?(branch, vars)
      end

      {" or ", " and "}.each do |operator|
        next unless condition.includes?(operator)
        parts = split_by_operator(condition, operator)
        next unless split_progressed?(parts, condition)
        is_or = operator == " or "
        short_circuit_deciding_operand(parts, is_or) do |part|
          return true if reaches_embedded_template_constant?(part, vars)
          return true if Krikri.probe_has_side_effecting_call?(part, vars)
          if content = quoted_string_literal(part)
            !content.empty?
          else
            begin
              VarSubstitutor.suppress_eager_scope_deprecations do
                Krikri::ResultDisplay.suppress_container_read_deprecation do
                  evaluate(part.strip, vars, false, false)
                end
              end
            rescue
              return false
            end
          end
        end
        return false
      end

      # Python/Jinja's `not` binds tighter than `and`/`or`, so it is only
      # peeled off a single operand after the chain splits above.
      return reaches_embedded_template_constant?(condition[3..-1], vars) if condition.starts_with?("not(")
      return reaches_embedded_template_constant?(condition[4..-1], vars) if condition.starts_with?("not ")

      quoted_template_constant?(condition)
    end

    # The first line of ansible-core's conditional-as-template deprecation
    # (_engine.py's _CONDITIONAL_AS_TEMPLATE_MSG display block); the
    # clause's Origin follows it. Shared so the executor's when:/assert:
    # path and the inventory plugins' constructed `groups:` path cannot
    # drift.
    DELIMITERS_DEPRECATION_HEADER = "[DEPRECATION WARNING]: Conditionals should not be surrounded by templating delimiters such as {{ }} or {% %}. This feature will be removed from ansible-core version 2.23.\n"

    # The all-template arm of Templar.evaluate_conditional: one whole `{{ }}`
    # span is templated first. A non-string result IS the value (deprecation,
    # then the bool check - #on_non_string runs before it); a string result is
    # re-evaluated as an expression (issue #2812).
    def self.evaluate_all_template(condition : String, vars : Hash(String, JSON::Any),
                                   raise_undefined : Bool = false, & : -> Nil) : Bool
      inner = VarSubstitutor.whole_span_expression(condition)
      rendered = VariableSubstitutor::JinjaRenderer.new(vars, decode: true).evaluate_value!(inner)
      if rendered.nil?
        # Real's render raises AnsibleUndefinedVariable, which the
        # conditional wrapper reframes as "Error while evaluating
        # conditional"; the lenient (strict: false) caller skips the host.
        if raise_undefined
          name = inner.match(/\A\s*([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1]) || inner
          blamed = Krikri.undefined_fallback_blamed_name(inner, vars) || name
          raise UndefinedVariableError.new("'#{name}' is undefined", blamed)
        end
        return false
      end
      if text = rendered.as_s?
        # A BIGINT_SENTINEL string is a Python int, not template text to
        # re-evaluate: it reaches the non-string bool gate like any int.
        if digits = Krikri.bigint_digits(text)
          yield
          raise ConditionalBooleanError.for_result(bigint_truthy?(digits), "int")
        end
        return evaluate(text, vars, raise_undefined: raise_undefined)
      end
      yield
      raw = rendered.raw
      return raw if raw.is_a?(Bool)
      raise ConditionalBooleanError.for_result(python_truthy?(rendered), native_conditional_type_name(rendered))
    end

    # Python's native_type_name() for the value a whole-template conditional
    # rendered to - the type slot of the broken-conditional message. String
    # renders never reach it (they are re-evaluated as expressions).
    private def self.native_conditional_type_name(value : JSON::Any) : String
      case value.raw
      when Nil                     then "NoneType"
      when Bool                    then "bool"
      when Int64, Int32            then "int"
      when Float64                 then "float"
      when Array(JSON::Any)        then "list"
      when Hash(String, JSON::Any) then "dict"
      when String                  then Krikri.bigint_digits(value.as_s) ? "int" : "str"
      else                              "str"
      end
    end

    # Every starts-and-ends-with-delimiters conditional that is NOT one whole
    # template: real renders then trust-checks (UntrustedExpressionError,
    # undefined-reference winning; issue #1826). Test BEFORE
    # #template_delimiter_error. `{# #}`-only renders empty - excluded.
    def self.multi_span_template_conditional?(conditional : String) : Bool
      stripped = conditional.strip
      return false if all_template_conditional?(stripped)
      starts = stripped.starts_with?("{{") || stripped.starts_with?("{%")
      ends = stripped.ends_with?("}}") || stripped.ends_with?("%}")
      starts && ends
    end

    # Index of the first `{{` outside any single- or double-quoted span,
    # or nil. Quote-aware because a `{{ }}` inside a string literal is a
    # const template Jinja parses without complaint.
    private def self.outside_quotes_open_braces_index(str : String) : Int32?
      quote : Char? = nil
      escaped = false
      chars = str.chars
      i = 0
      while i < chars.size
        char = chars[i]
        if quote
          if escaped
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == quote
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '{' && chars[i + 1]? == '{'
          return i
        end
        i += 1
      end
      nil
    end

    # Whether the WHOLE condition is one `is defined`-family test (optionally
    # over a filter chain). The strict-undefined probe declines this shape:
    # real never fails a conditional on it (issue #730); the is-defined
    # handlers below answer leniently instead.
    def self.whole_condition_is_defined_test?(condition : String) : Bool
      stripped = condition.strip
      return false unless stripped.ends_with?(" is defined") ||
                          stripped.ends_with?(" is not defined") ||
                          stripped.ends_with?(" is undefined") ||
                          stripped.ends_with?(" is not undefined")
      # A compound (top-level and/or) condition keeps the probe - its
      # non-tolerated arms can still be strict failures in real Ansible.
      no_strings = stripped.gsub(/'[^']*'|"[^"]*"/, " ")
      !no_strings.includes?(" and ") && !no_strings.includes?(" or ")
    end

    # Names a conditional MENTIONS, in appearance order. Jinja resolves every
    # loaded name before any operator runs - even one in a short-circuited
    # arm - so this list lets the executor trip the fact reads Jinja2 would.
    # Empty when the engine's parser rejects the text (lenient grammar accepts
    # shapes Jinja does not; those reads still warn on resolution).
    def self.referenced_names(condition : String) : Array(String)
      expr = KrikriJinja.default_engine.parsed_expression(condition)
      names = [] of String
      collect_expr_names(expr, names)
      names
    rescue
      [] of String
    end

    # #referenced_names for an ALREADY-PARSED expression - the renderer
    # paths that hold the node they are about to evaluate (see
    # VarSubstitutor.emit_expression_fact_deprecations).
    def self.referenced_names_in(expr : KrikriJinja::Nodes::ExprNode) : Array(String)
      names = [] of String
      collect_expr_names(expr, names)
      names
    end

    # Whether an expression uses a variable as a WHOLE VALUE (bare name,
    # filter/test target) rather than a `.attr`/`[key]` receiver. Ansible
    # finalizes every leaf of a whole-value container in one operation whose
    # audit context keeps only the first fact access (issue #1827).
    def self.whole_value_use?(expr : KrikriJinja::Nodes::ExprNode) : Bool
      whole_value_use?(expr, false)
    end

    private def self.whole_value_use?(expr : KrikriJinja::Nodes::ExprNode, subscripted : Bool) : Bool
      case expr
      when KrikriJinja::Nodes::NameNode
        !subscripted && !expr.name.empty?
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.any? { |item| whole_value_use?(item, false) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.any? { |key| whole_value_use?(key, false) } ||
          expr.values.any? { |value| whole_value_use?(value, false) }
      when KrikriJinja::Nodes::BinOpNode
        whole_value_use?(expr.left, false) || whole_value_use?(expr.right, false)
      when KrikriJinja::Nodes::UnaryOpNode
        whole_value_use?(expr.operand, false)
      when KrikriJinja::Nodes::CompareNode
        whole_value_use?(expr.left, false) ||
          expr.comparators.any? { |comparator| whole_value_use?(comparator, false) }
      when KrikriJinja::Nodes::CondExprNode
        whole_value_use?(expr.test, false) ||
          whole_value_use?(expr.truthy, false) ||
          expr.falsy.try { |falsy| whole_value_use?(falsy, false) } || false
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        whole_value_use?(expr.target, false) ||
          expr.args.any? { |arg| whole_value_use?(arg, false) } ||
          expr.kwargs.any? { |kwarg| whole_value_use?(kwarg[1], false) }
      when KrikriJinja::Nodes::GetattrNode
        whole_value_use?(expr.obj, true)
      when KrikriJinja::Nodes::GetitemNode
        whole_value_use?(expr.obj, true) || whole_value_use?(expr.key, false)
      when KrikriJinja::Nodes::SliceNode
        whole_value_use?(expr.obj, true) ||
          expr.start.try { |start| whole_value_use?(start, false) } ||
          expr.stop.try { |stop| whole_value_use?(stop, false) } ||
          expr.step.try { |step| whole_value_use?(step, false) } || false
      when KrikriJinja::Nodes::CallExprNode
        whole_value_use?(expr.func, true) ||
          expr.args.any? { |arg| whole_value_use?(arg, false) } ||
          expr.kwargs.any? { |kwarg| whole_value_use?(kwarg[1], false) }
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.any? { |part| whole_value_use?(part, false) }
      else
        false
      end
    end

    # Top-level fact reads made by fetching a value out of a `hostvars[...]`
    # entry: the tagged fact value comes back with the entry, so the access
    # trips the deprecation even when only tested or sized. Callers cannot
    # always tell a dead arm/loop body, so they over-approximate. Only the
    # FIRST key after the host can be named statically; a dynamic-key chain
    # stays silent.
    def self.hostvars_fact_reads_in(expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : Array(String)
      return [] of String unless vars.has_key?("hostvars")
      reads = [] of String
      collect_hostvars_fact_reads(expr, vars, reads)
      reads.uniq!
      reads
    end

    # #hostvars_fact_reads_in for a whole expression's source text; empty
    # when the engine's parser rejects it (this evaluator's lenient
    # grammar accepts shapes jinja2 does not).
    def self.hostvars_fact_reads(condition : String, vars : Hash(String, JSON::Any)) : Array(String)
      expr = KrikriJinja.default_engine.parsed_expression(condition)
      hostvars_fact_reads_in(expr, vars)
    rescue
      [] of String
    end

    # Walks *expr*, returning how many chain links from the `hostvars` name
    # this node sits at: 1 for the name, 2 for the fetched host entry, 3
    # for the first key read out of it. Only depth 2's key can be a
    # tagged fact - a deeper subscript reads a plain container the tag
    # never touched (`hostvars[h]['ansible_facts']['distribution']` stays
    # silent).
    private def self.collect_hostvars_fact_reads(expr : KrikriJinja::Nodes::ExprNode,
                                                 vars : Hash(String, JSON::Any),
                                                 reads : Array(String)) : Int32
      case expr
      when KrikriJinja::Nodes::NameNode
        expr.name == "hostvars" ? 1 : 0
      when KrikriJinja::Nodes::GetitemNode
        depth = collect_hostvars_fact_reads(expr.obj, vars, reads)
        if depth == 2 && hostvars_entry_reached?(expr.obj, vars)
          key = expr.key.as?(KrikriJinja::Nodes::ConstNode).try(&.value)
          reads << key if key.is_a?(String) && hostvars_fact_name?(key, vars)
        end
        collect_hostvars_fact_reads(expr.key, vars, reads)
        depth.zero? || depth >= 3 ? 0 : depth + 1
      when KrikriJinja::Nodes::GetattrNode
        depth = collect_hostvars_fact_reads(expr.obj, vars, reads)
        if depth == 2 && hostvars_entry_reached?(expr.obj, vars) && hostvars_fact_name?(expr.attr, vars)
          reads << expr.attr
        end
        depth.zero? || depth >= 3 ? 0 : depth + 1
      when KrikriJinja::Nodes::FilterNode
        # `map('extract', hostvars, <key>)` reads through the FILTER (plain argument,
        # not a subscript) - real warns all the same (issue #2273).
        if name = hostvars_extract_fact_name(expr, vars)
          reads << name
        end
        collect_hostvars_fact_reads_nested(expr, vars, reads)
        0
      when KrikriJinja::Nodes::CallExprNode
        # `hostvars.get(<host>)` funnels through `__getitem__` (issue #2337), so a
        # first key read out of its result deprecates like the subscript spelling.
        # Depth 2 is the fetched host entry.
        collect_hostvars_fact_reads_nested(expr, vars, reads)
        hostvars_get_call?(expr) ? 2 : 0
      when KrikriJinja::Nodes::ConstNode
        0
      else
        collect_hostvars_fact_reads_nested(expr, vars, reads)
        0
      end
    end

    # Whether *expr* is a `hostvars.get(<host>[, <default>])` invocation -
    # the Mapping accessor spelling of a hostvars entry fetch.
    private def self.hostvars_get_call?(expr : KrikriJinja::Nodes::CallExprNode) : Bool
      func = expr.func.as?(KrikriJinja::Nodes::GetattrNode)
      return false unless func && func.attr == "get"
      receiver = func.obj.as?(KrikriJinja::Nodes::NameNode)
      !receiver.nil? && receiver.name == "hostvars"
    end

    # The top-level fact a `map('extract', hostvars, <key>)` / `x | extract(...)`
    # reads, nil otherwise. `<key>` is the first morekeys entry (or first list
    # element), so a deeper path still names only the tagged top-level fact.
    # Reading the host entry itself touches no key and warns about nothing.
    private def self.hostvars_extract_fact_name(expr : KrikriJinja::Nodes::FilterNode,
                                                vars : Hash(String, JSON::Any)) : String?
      container, key = case expr.name
                       when "map"
                         # map's first argument NAMES the filter it applies,
                         # and the rest are that filter's own arguments.
                         selector = expr.args[0]?
                         return nil unless selector.is_a?(KrikriJinja::Nodes::ConstNode) && selector.value == "extract"
                         {expr.args[1]?, expr.args[2]?}
                       when "extract"
                         {expr.args[0]?, expr.args[1]?}
                       else
                         return nil
                       end
      return nil unless container.is_a?(KrikriJinja::Nodes::NameNode) && container.name == "hostvars"
      key = key.items.first? if key.is_a?(KrikriJinja::Nodes::ListExprNode) || key.is_a?(KrikriJinja::Nodes::TupleExprNode)
      name = key.as?(KrikriJinja::Nodes::ConstNode).try(&.value)
      name.is_a?(String) && hostvars_fact_name?(name, vars) ? name : nil
    end

    # Whether the hostvars entry can be known to exist. An unknown host hands
    # back an undefined Marker, so no tagged fact is read and nothing warns
    # (issue #1826-class shape). A dynamic key keeps the over-approximation.
    private def self.hostvars_entry_reached?(entry_expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : Bool
      hosts = vars["hostvars"]?.try(&.as_h?)
      return true unless hosts
      host = if entry_expr.is_a?(KrikriJinja::Nodes::GetitemNode)
               hostvars_entry_name(entry_expr.key, vars)
             elsif entry_expr.is_a?(KrikriJinja::Nodes::GetattrNode)
               entry_expr.attr
             elsif entry_expr.is_a?(KrikriJinja::Nodes::CallExprNode) && hostvars_get_call?(entry_expr)
               # `hostvars.get(<host>)`: a host the inventory lacks hands
               # back the undefined marker (Mapping.get only swallows a
               # KeyError, which HostVars never raises), so no entry and
               # no tagged fact - same rule as the subscript spelling.
               entry_expr.args.first?.try { |arg| hostvars_entry_name(arg, vars) }
             end
      return true unless host
      # get_host() creates the implicit hosts on demand, so they answer
      # even when the inventory never listed them.
      return true if host == "localhost" || host == "127.0.0.1" || host == "::1"
      hosts.has_key?(host)
    end

    # The host name a `hostvars[...]` subscript names, when its key is a
    # literal or a plain variable holding a string; nil otherwise.
    private def self.hostvars_entry_name(key_expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : String?
      if key_expr.is_a?(KrikriJinja::Nodes::ConstNode)
        key_expr.value.as?(String)
      elsif key_expr.is_a?(KrikriJinja::Nodes::NameNode)
        vars[key_expr.name]?.try(&.as_s?)
      end
    end

    private def self.collect_hostvars_fact_reads_nested(expr : KrikriJinja::Nodes::ExprNode,
                                                        vars : Hash(String, JSON::Any),
                                                        reads : Array(String)) : Nil
      case expr
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.each { |item| collect_hostvars_fact_reads(item, vars, reads) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.each { |key| collect_hostvars_fact_reads(key, vars, reads) }
        expr.values.each { |value| collect_hostvars_fact_reads(value, vars, reads) }
      when KrikriJinja::Nodes::BinOpNode
        collect_hostvars_fact_reads(expr.left, vars, reads)
        collect_hostvars_fact_reads(expr.right, vars, reads)
      when KrikriJinja::Nodes::UnaryOpNode
        collect_hostvars_fact_reads(expr.operand, vars, reads)
      when KrikriJinja::Nodes::CompareNode
        collect_hostvars_fact_reads(expr.left, vars, reads)
        expr.comparators.each { |comparator| collect_hostvars_fact_reads(comparator, vars, reads) }
      when KrikriJinja::Nodes::CondExprNode
        collect_hostvars_fact_reads(expr.test, vars, reads)
        collect_hostvars_fact_reads(expr.truthy, vars, reads)
        expr.falsy.try { |falsy| collect_hostvars_fact_reads(falsy, vars, reads) }
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        collect_hostvars_fact_reads(expr.target, vars, reads)
        expr.args.each { |arg| collect_hostvars_fact_reads(arg, vars, reads) }
        expr.kwargs.each { |kwarg| collect_hostvars_fact_reads(kwarg[1], vars, reads) }
      when KrikriJinja::Nodes::SliceNode
        collect_hostvars_fact_reads(expr.obj, vars, reads)
        expr.start.try { |start| collect_hostvars_fact_reads(start, vars, reads) }
        expr.stop.try { |stop| collect_hostvars_fact_reads(stop, vars, reads) }
        expr.step.try { |step| collect_hostvars_fact_reads(step, vars, reads) }
      when KrikriJinja::Nodes::CallExprNode
        collect_hostvars_fact_reads(expr.func, vars, reads)
        expr.args.each { |arg| collect_hostvars_fact_reads(arg, vars, reads) }
        expr.kwargs.each { |kwarg| collect_hostvars_fact_reads(kwarg[1], vars, reads) }
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.each { |part| collect_hostvars_fact_reads(part, vars, reads) }
      end
    end

    # Whether *name* reads as an injected top-level fact through ANY
    # hostvars entry: the entry being read is usually a dynamic
    # expression, and every gathered host carries the same setup facts,
    # so any entry answers for the deprecation (the read warns whichever
    # host it names). Falls back to the reading scope for a hostvars
    # entry the scope does not carry.
    private def self.hostvars_fact_name?(name : String, vars : Hash(String, JSON::Any)) : Bool
      if hosts = vars["hostvars"]?.try(&.as_h?)
        hosts.each_value do |entry|
          return true if VarSubstitutor.top_level_fact_name?(name, entry.as_h? || vars)
        end
      end
      VarSubstitutor.top_level_fact_name?(name, vars)
    end

    private def self.collect_expr_names(expr : KrikriJinja::Nodes::ExprNode, names : Array(String)) : Nil
      case expr
      when KrikriJinja::Nodes::NameNode
        names << expr.name
      when KrikriJinja::Nodes::ListExprNode, KrikriJinja::Nodes::TupleExprNode
        expr.items.each { |item| collect_expr_names(item, names) }
      when KrikriJinja::Nodes::DictExprNode
        expr.keys.each { |key| collect_expr_names(key, names) }
        expr.values.each { |value| collect_expr_names(value, names) }
      when KrikriJinja::Nodes::BinOpNode
        collect_expr_names(expr.left, names)
        collect_expr_names(expr.right, names)
      when KrikriJinja::Nodes::UnaryOpNode
        collect_expr_names(expr.operand, names)
      when KrikriJinja::Nodes::CompareNode
        collect_expr_names(expr.left, names)
        expr.comparators.each { |comparator| collect_expr_names(comparator, names) }
      when KrikriJinja::Nodes::CondExprNode
        collect_expr_names(expr.test, names)
        collect_expr_names(expr.truthy, names)
        expr.falsy.try { |falsy| collect_expr_names(falsy, names) }
      when KrikriJinja::Nodes::FilterNode, KrikriJinja::Nodes::TestNode
        collect_expr_names(expr.target, names)
        expr.args.each { |arg| collect_expr_names(arg, names) }
        expr.kwargs.each { |kwarg| collect_expr_names(kwarg[1], names) }
      when KrikriJinja::Nodes::GetattrNode
        collect_expr_names(expr.obj, names)
      when KrikriJinja::Nodes::GetitemNode
        collect_expr_names(expr.obj, names)
        collect_expr_names(expr.key, names)
      when KrikriJinja::Nodes::SliceNode
        collect_expr_names(expr.obj, names)
        expr.start.try { |start| collect_expr_names(start, names) }
        expr.stop.try { |stop| collect_expr_names(stop, names) }
        expr.step.try { |step| collect_expr_names(step, names) }
      when KrikriJinja::Nodes::CallExprNode
        collect_expr_names(expr.func, names)
        expr.args.each { |arg| collect_expr_names(arg, names) }
        expr.kwargs.each { |kwarg| collect_expr_names(kwarg[1], names) }
      when KrikriJinja::Nodes::ConcatNode
        expr.parts.each { |part| collect_expr_names(part, names) }
      end
    end

    def self.evaluate(condition : String, vars : Hash(String, JSON::Any), strict : Bool = false, raise_undefined : Bool = false, python_truthiness : Bool = false) : Bool
      # One evaluation of one expression shares its lookup results with its
      # probes and re-evaluations; a fresh scope per call keeps that sharing
      # inside this host/item/attempt's evaluation of this clause.
      LookupReplay.scope do |_|
        evaluate_scope(condition, vars, strict, raise_undefined, python_truthiness)
      end
    rescue ex : Krikri::LookupUndefinedMarkerError
      # The expression evaluator raises the task-arg error class for a
      # consumed lookup undefined marker; a conditional's callers
      # (when:/assert:/changed_when:) rescue ConditionalEvaluator's own.
      raise UndefinedVariableError.new(ex.message, ex.blamed_name)
    end

    private def self.evaluate_scope(condition : String, vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool, python_truthiness : Bool) : Bool
      # Bracket the condition so per-access laziness applies as in module-arg
      # finalization (issue #422): untouched nested leaves defer instead of
      # failing the whole condition. Access points still fail a leaf that IS
      # read (strict probe, chain-head fallback, #force_whole_structure_leaves!).
      VarSubstitutor.with_conditional_eval do
        # Only the condition's own result may report a deprecated
        # `skipped_reason` read: a nested #evaluate is an OPERAND of this
        # expression, which real never templates (and so never finalizes)
        # on its own - see ResultDisplay.suppress_container_read_deprecation.
        # A serializer later in the condition can only fail on a member the
        # container walk deferred if that walk had a scope to record it in.
        VarSubstitutor.with_deferred_leaf_scope(condition) do
          if VarSubstitutor.conditional_eval_depth > 1
            Krikri::ResultDisplay.suppress_container_read_deprecation do
              evaluate_bracketed(condition, vars, strict, raise_undefined, python_truthiness)
            end
          else
            evaluate_bracketed(condition, vars, strict, raise_undefined, python_truthiness)
          end
        end
      end
    end

    private def self.evaluate_bracketed(condition : String, vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool, python_truthiness : Bool = false) : Bool
      # Strict-undefined probe: give the whole condition one strict-engine
      # evaluation first, closing shapes this evaluator leaves lenient (missing
      # attribute in a filter/test/ternary/`in`). Strictly additive - it only
      # raises with ansible's message; on decline (tolerated shape, engine gap,
      # side-effecting lookup) the evaluation below proceeds unchanged.
      # A lookup that only reads may run twice, so it does not switch the
      # probe off: `lookup('env', item ~ nope) != ''` needs it (issue #3575).
      replay = LookupReplay.current
      mark = replay.try(&.mark)
      if raise_undefined && (!Krikri.probe_has_side_effecting_call?(condition, vars) || only_read_lookups?(condition, vars)) &&
         !whole_condition_is_defined_test?(condition)
        failure = Krikri.strict_undefined_probe_failure(condition, vars)
        if failure
          raise UndefinedVariableError.new(failure.message, failure.blamed_name)
        end
      end
      touched = LookupReplay.advanced_since?(mark)
      # A Python list-method call's runtime failure (".index('z') is not
      # in list") - the hand-rolled evaluator swallows it into the
      # undefined sentinel and the condition silently turns False; real
      # fails "Task failed: Error rendering expression: 'z' is not in list".
      # One strict raising evaluation
      # surfaces it; a clean pass falls through to the normal evaluation.
      if raise_undefined && condition.gsub(/'[^']*'|"[^"]*"/, " ").matches?(/\.(index|count|extend|insert|pop|remove|reverse|sort)\s*\(/)
        begin
          if touched && replay && mark
            replay.replay_from(mark) { VariableSubstitutor::JinjaRenderer.evaluate_structured(condition, vars, strict: true) }
          else
            VariableSubstitutor::JinjaRenderer.evaluate_structured(condition, vars, strict: true)
          end
          touched = true
        rescue e : KrikriJinja::TemplateError
          # indent's runtime TypeError on a non-string ("unsupported operand
          # type(s) for +=: 'NoneType' and 'str'") is Ansible's filter-plugin
          # failure, not an expression-rendering one: real fails the
          # task with "The filter plugin 'ansible.builtin.indent' failed:
          # ..." (issue #115), so it must not be reshaped into the plain
          # RenderExpressionError wording a list-method failure gets.
          if e.raw_message.includes?("unsupported operand type(s) for +=:")
            raise FilterPluginError.new(
              PluginFailure.message("filter", "ansible.builtin.indent", e.raw_message), e.raw_message)
          end
          raise RenderExpressionError.new(e.raw_message) unless e.kind == KrikriJinja::ErrorKind::Undefined
        rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
          raise e
        rescue e : UndefinedVariableError
          raise e
        rescue e
          raise RenderExpressionError.new(e.message || "expression failed")
        end
      end
      measured = false
      TimingProfile.measure("controller.conditionals", "controller") do
        if touched && replay && mark
          replay.replay_from(mark) do
            measured = evaluate_measured(condition, vars, strict, raise_undefined, python_truthiness)
          end
        else
          measured = evaluate_measured(condition, vars, strict, raise_undefined, python_truthiness)
        end
      end
      measured
    end

    # Renders through the krikri-jinja default engine with lazy vars. *source*
    # is the wrapped expression text so alias names
    # (default vs d) resolve. Argument-validation TypeErrors map to the
    # plugin-failure exception (see EnginePluginArgumentError).
    # A definedness test on a CALL or literal operand (`lookup('env', bad)
    # is defined`) is evaluated strictly on the engine's lazy resolver: a
    # bare undefined term reaches the lookup as its undefined marker, so
    # the guard answers False and the task skips, while a consumed
    # undefined inside the operand (`lookup('env', 'HOME' ~ nope)`) still
    # fails the task with its own message (real's behavior).
    private def self.evaluate_strict_defined_test(condition : String, vars : Hash(String, JSON::Any)) : Bool
      value = VariableSubstitutor::JinjaRenderer.evaluate_structured(condition, vars, strict: true)
      value.try(&.as_bool?) || false
    rescue e : KrikriJinja::TemplateError
      raise Krikri.slice_render_error(e) if Krikri.slice_template_error?(e)
      if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, condition)
        raise wrapped
      end
      if e.kind == KrikriJinja::ErrorKind::Undefined && e.raw_message.matches?(/\A'[^']+' is undefined\z/)
        raise UndefinedVariableError.new(e.raw_message, Krikri.undefined_message_blamed_name(e.raw_message))
      end
      raise e
    end

    private def self.render_engine_template(template : String, vars : Hash(String, JSON::Any), source : String) : String
      engine = KrikriJinja.default_engine.with_host_context(JinjaHostContext.new(vars))
      resolver = VariableSubstitutor::JinjaVarResolver.new(vars, VarSubstitutor.new(vars: vars))
      engine.render_parsed(engine.parsed_template(template), resolver: resolver)
    rescue e : KrikriJinja::TemplateError
      raise Krikri.slice_render_error(e) if Krikri.slice_template_error?(e)
      if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, source)
        raise wrapped
      end
      if e.kind == KrikriJinja::ErrorKind::Undefined && e.raw_message.matches?(/\A'[^']+' is undefined\z/)
        raise UndefinedVariableError.new(e.raw_message, Krikri.undefined_message_blamed_name(e.raw_message))
      end
      # A name inside a conditional expression's SOFT frame is resolved only
      # when that frame runs; real ansible words the failure as a runtime
      # expression-render error with the "found." suffix (live-verified vs
      # 2.21.6 for a reached arm in a when: clause).
      if e.raw_message.ends_with?(" found.")
        raise RenderExpressionError.new(e.raw_message)
      end
      raise e
    end

    private def self.evaluate_measured(condition : String, vars : Hash(String, JSON::Any), strict : Bool = false, raise_undefined : Bool = false, python_truthiness : Bool = false) : Bool
      # Strip whitespace, then unwrap a fully-parenthesized expression.
      # condition_to_string wraps each list-`when:` clause in parens and the
      # recursion hands each `(...)` clause back here, so strip only when the
      # parens enclose the entire remaining expression.
      condition = condition.strip
      # YAML folded/literal block scalars put real newlines and indent runs
      # into conditions; this evaluator splits on literal " and "/" or ", so a
      # newline inside an operand mis-splits. Collapse whitespace runs OUTSIDE
      # string literals to single spaces before operator splitting.
      condition = normalize_condition_whitespace(condition)
      # Python/Jinja tokenize `or`/`and` as keywords wherever they stand, so
      # whitespace-free `)or(`, `x)and(`, `x or(y)` are valid. Normalize each
      # well-formed keyword token to carry a space on both sides so the literal
      # splits below fire; quoted literals stay untouched and a preceding WORD
      # character means part of an identifier (`morph`, `approved`).
      condition = normalize_boolean_operator_spacing(condition)
      condition = normalize_in_operator_spacing(condition)
      # Strip ALL paren layers here: condition_to_string double-wraps an
      # already-parenthesized clause (`((a) or (b))`), and one strip leaves the
      # operators at depth 1 where neither top-level split finds them.
      condition = unwrap_all_outer_parens(condition)

      # A condition that is ENTIRELY one quoted literal is a Jinja CONSTANT -
      # check BEFORE splitting. "Entirely" = first unescaped closing quote is
      # the LAST character. Under `strict` its value is type-checked; nested
      # spellings evaluate leniently, as Python's `not`/`and`/`or` do.
      if condition.size >= 2 &&
         ((condition[0] == '\'' && condition[-1] == '\'') ||
         (condition[0] == '"' && condition[-1] == '"'))
        first_quote = condition[0]
        close_idx = (1...condition.size - 1).find { |i| condition[i] == first_quote && !escaped_quote_at?(condition, i) }
        if close_idx.nil?
          # The literal's VALUE is a str and ansible type-checks every conditional's
          # final value (issue #2899) - only under `strict`; nested operands
          # (`not '<lit>'`) stay lenient, as Python hands them sub-expressions.
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!condition[1..-2].empty?, "str")
          end
          return !condition[1..-2].empty?
        end
      end

      # Jinja resolves filter/test names while compiling, before
      # short-circuiting, EXCEPT inside an inline conditional expression
      # (`X if C else Y`), whose whole subtree Jinja's compiler visits in a
      # soft frame (compiler.py visit_CondExpr) and resolves only when that
      # frame runs (live-verified vs 2.21.6: an unselected arm's unknown
      # name passes). This evaluator discovers names lazily, so validate the
      # compile-time ones up front; AST-based when the engine parses the
      # condition (falling back to the text scanners for shapes it refuses).
      if chained_is_test?(condition)
        raise VariableSubstitutor::UnknownTestError.new("You cannot chain multiple tests with is")
      end
      validate_filter_names(condition, vars)
      validate_test_names(condition, vars)

      # Handle the Python/Jinja2 conditional (ternary) expression `X if
      # COND else Y` - grammatically the LOWEST-precedence construct
      # (lower even than `or`/`and`: `conditional_expression ::= or_test
      # ["if" or_test "else" expression]`), so it must be detected before
      # the `or`/`and` splitting below or a bare `<`/`==`/etc. inside the
      # `X` branch gets misparsed as a top-level comparison spanning the
      # whole ternary (`1 < 2 if true else true` previously hit the `<`
      # comparison check first, splitting into "1 " and " 2 if true else
      # true" - nonsensical). Delegated whole to krikri-jinja (matching the
      # REGEX_BARE_CALL/REGEX_GENERIC_IS_TEST fallbacks just below, both
      # of which exist for the identical reason: don't reimplement a
      # sub-grammar this hand-rolled evaluator was never built to parse)
      # rather than attempting to hand-evaluate the branches - a ternary
      # branch is an arbitrary expression, not necessarily a bare
      # condition. `split_by_operator` is paren/quote-depth aware, so a
      # ternary nested inside parens (`a and (b if c else d)`) is left
      # alone here and only found after the outer parens are unwrapped by
      # recursion. Found via buluma.auditd's own assert.yml: `(auditd_
      # admin_space_left | int < auditd_space_left | int) if (auditd_
      # space_left | string is not match(".*%")) else true` failed
      # outright (misread as a bare truthiness check on the whole
      # unparsed string) while Ansible passed - even the trivial
      # `true if true else false` was broken, this had no working case.
      if split_ternary(condition)
        # The branch VALUE of a Jinja ternary - not a boolean
        # truthiness of it - is the whole condition's result, so it
        # goes through the same strict boolean type check every other
        # final verdict gets (verified live against 2.19.11:
        # `when: lookup('env', 'JAVA_VERSION') if true else false`
        # with an empty env value fails the task with the exact str
        # wording; see strict_conditional_value_type).
        mark = LookupReplay.mark
        touched = false
        if strict && !allow_broken_conditionals?
          strict_conditional_value_type(VariableSubstitutor::JinjaRenderer.new(vars, true), condition, vars, raise_undefined)
          touched = LookupReplay.advanced_since?(mark)
        end
        rendered = ""
        if !condition.includes?("|") && !condition.match(/\bis\s+/)
          if touched
            LookupReplay.replaying_from(mark) do
              rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}", vars, condition)
            end
          else
            rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}", vars, condition)
          end
          return rendered.strip == "True"
        end
        if touched
          LookupReplay.replaying_from(mark) do
            rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}", vars, condition)
          end
        else
          rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}", vars, condition)
        end
        return rendered.strip == "True"
      end

      # Precedence: `or` loosest, then `and`, `not` tightest - split on the
      # LOWEST first and recurse, so `a and b or c` groups `(a and b) or c`.
      # Operands evaluate non-strict first to find the one Python's
      # short-circuit would RETURN (an operand value, unchanged); only that
      # deciding operand is re-checked under the caller's `strict`.
      if condition.includes?(" or ")
        parts = split_by_operator(condition, " or ")
        if split_progressed?(parts, condition)
          return evaluate_short_circuit_operator(parts, vars, strict, raise_undefined, is_or: true, python_truthiness: python_truthiness)
        end
      end

      # The `split_progressed?` guard is load-bearing: `includes?` sees an
      # operator anywhere, but split_by_operator only splits at depth 0 outside
      # quotes. Recursing on an unsplit single part would not terminate.
      if condition.includes?(" and ")
        parts = split_by_operator(condition, " and ")
        # Non-strict per operand - see the identical rationale on the
        # 'or' branch just above.
        if split_progressed?(parts, condition)
          return evaluate_short_circuit_operator(parts, vars, strict, raise_undefined, is_or: false, python_truthiness: python_truthiness)
        end
      end

      # Leading `not` is checked last (highest precedence). Not strict:
      # Python's `not x` always yields a real bool. Also match the zero-space
      # `not(` spelling (a keyword, not a call); strip only `not`, leaving `(...)`
      # for the unwrap loop - consuming the paren leaves an unbalanced `)`.
      # The operand uses Python truthiness under strict (a stored "False"
      # string is truthy; issue #1349).
      if condition.starts_with?("not(")
        return !evaluate(condition[3..-1].strip, vars, false, raise_undefined, python_truthiness: strict || python_truthiness)
      end
      if condition.starts_with?("not ")
        return !evaluate(condition[4..-1].strip, vars, false, raise_undefined, python_truthiness: strict || python_truthiness)
      end

      # `is version(...)` must be checked before the comparison operators:
      # its quoted operator argument (`'>='`) would otherwise be split on as a
      # top-level comparison.
      if version_test = condition.match(REGEX_VERSION_TEST)
        # The two arguments cannot be split by a naive comma regex: the
        # compare-to expression often carries commas inside quotes/nested calls.
        # Re-split quote- and paren-aware. Non-two-argument shapes fall through
        # to the generic is-test delegation.
        rest = condition[version_test[0].size..].strip
        # The closing paren must be the condition's last character for this
        # handler to own the whole condition (`X is version(...) and Y`
        # falls through to the and-split instead, exactly as the old
        # end-anchored regex's non-match did).
        if rest.ends_with?(')')
          args = split_by_operator(rest[0...-1], ",")
          # Trailing kwargs bind into (version, operator, strict, version_type)
          # by signature order, so a 3rd/4th positional is strict/version_type, not
          # an error. A kwarg BEFORE a positional is a Jinja SyntaxError in real;
          # left falling through to the legacy path, which still fails the task.
          positional = [] of String
          kwargs = {} of String => String
          saw_kwarg = false
          malformed = false
          args.each do |arg|
            stripped = arg.strip
            if (kw = stripped.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)/))
              saw_kwarg = true
              kwargs[kw[1]] = stripped[kw[0].size..].strip
            elsif saw_kwarg
              # kwargs-then-positional: real raises Jinja's generic
              # "Syntax error in expression: invalid syntax for function
              # call expression" from the templar, before any test runs.
              # This evaluator has no such framing, so keep the legacy
              # fall-through rather than inventing a third error shape.
              malformed = true
              break
            else
              positional << stripped
            end
          end
          if !malformed
            return evaluate_version_test(version_test[1], version_test[2], positional, kwargs, vars, raise_undefined)
          end
        end
      end

      if TestPrecedence.nested?(condition)
        return evaluate_nested_test(condition, vars, strict)
      end

      # The text splitting below understands one plain comparison; anything
      # else it would have to guess at (a `~` join, a chained comparison, a
      # leading unary sign) is handed to the krikri-jinja engine whole.
      if engine_owned_condition?(condition)
        rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}", vars, condition)
        return rendered.strip == "True"
      end

      # Route each candidate on a TOKEN-level occurrence only
      # (#top_level_operator_index), never `includes?`: a quoted `==` inside a
      # filter argument (issue #983) would truncate the chain mid-string. When
      # only a quoted/nested occurrence exists, fall through to the next
      # candidate so the trailing real comparison wins.
      {"==", "!=", "<=", ">=", "<", ">"}.each do |operator|
        next unless condition.includes?(operator)
        next unless top_level_operator_index(condition, operator)
        return evaluate_comparison(condition, operator, vars, raise_undefined)
      end

      # `not in` is its own token (leading `not ` + ` in `), checked before
      # the generic `in` split. Jinja's `is in`/`is not in` TEST is the same
      # containment check spelled as a test, normalized to the operator form
      # here before the handlers below split it wrongly.
      condition = condition.gsub(" is not in ", " not in ").gsub(" is in ", " in ")

      # Both `in` routers must confirm a real depth-0, outside-quotes `in`
      # exists before routing: a quoted " in " makes evaluate_in return false
      # for "too few parts" and silently skip. With no real operator, fall
      # through to the is-test handlers below.
      if condition.includes?(" not in ") &&
         split_progressed?(split_by_operator(condition, " not in "), condition)
        return !evaluate_in(condition.gsub(" not in ", " in "), vars, raise_undefined)
      end

      # Handle 'in' operator
      if condition.includes?(" in ") &&
         split_progressed?(split_by_operator(condition, " in "), condition)
        return evaluate_in(condition, vars, raise_undefined)
      end

      # `is defined`/`is undefined` are negations of one test; both spellings
      # occur. Call-shaped and literal operands carry VALUES, not names, so
      # they fall through to the bare-call delegation / engine evaluation
      # (`'a' is defined` is True; issue #2928). `is not undefined` asserts
      # DEFINEDNESS so short-circuiting stops before a later undefined read.
      defined_test =
        if operand = defined_test_operand(condition, " is not undefined", true)
          operand
        elsif operand = defined_test_operand(condition, " is undefined", false)
          operand
        elsif operand = defined_test_operand(condition, " is defined", true)
          operand
        elsif operand = defined_test_operand(condition, " is not defined", false)
          operand
        end
      if defined_test
        operand, positive = defined_test
        resolved = defined_operand?(vars, operand)
        raise_consumed_undefined!(operand, vars, resolved) if raise_undefined
        return positive ? resolved : !resolved
      end

      # Jinja2 type tests: mapping/sequence, boolean/number/string/integer/
      # float/iterable, true/false (bool identity), falsy, abs, isnan/nan,
      # uri/url. `sequence` deliberately excludes String (playbooks mean "is
      # this a list"). An empty `()` call (`x is sequence()`) is the same test.
      {"true", "false", "falsy", "abs", "isnan", "nan", "uri", "url", "mapping", "sequence", "boolean", "number", "string", "integer", "float", "iterable", "none"}.each do |test_name|
        # Jinja2 accepts an empty call on a test (`x is sequence()`,
        # eagleusb.consul_acl, issue #724) as the same test; the "()" must
        # not be left glued to the variable name or it never resolves.
        # Only the TOP-LEVEL test owns the condition: a nested `'ab' is
        # mapping` inside a ternary operand must not shadow the outer test.
        if tt = top_level_type_test(condition, test_name)
          var_name, negate = tt
          validate_type_test_operand(var_name, vars, raise_undefined)
          result = matches_type_test?(vars, var_name, test_name)
          return negate ? !result : result
        end
      end

      # Ansible result tests (failed/succeeded/success/successful/changed/
      # skipped, plus aliases) read the named field of a registered result;
      # succeeded/success/successful are all `not failed`. Ordered longest-first
      # so a shorter name never matches inside a longer one ("success" inside
      # "successful"), which would mangle the variable name via gsub.
      {"failed", "failure", "succeeded", "successful", "success", "changed", "change", "skipped", "skip"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !result_field(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return result_field(vars, var_name, test_name)
        end
      end

      # Ansible path tests check the CONTROLLER's filesystem (os.path.*).
      # "link_exists" must precede "link": " is link" is a substring of
      # " is link_exists", and gsub-ing the shorter one mangles the name.
      {"is_file", "is_dir", "is_link", "link_exists", "exists", "file", "directory", "link"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !matches_path_test?(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return matches_path_test?(vars, var_name, test_name)
        end
      end

      # Handle 'is same_file(...)' (plus "is not ..." negation) -
      # Ansible's own test, os.path.samefile (same device+inode, not
      # just equal path strings - true for two different paths to the
      # same hardlinked file).
      if test_match = condition.match(REGEX_SAME_FILE_TEST)
        var_expr = test_match[1].strip
        negate = !test_match[2]?.nil?
        arg_expr = test_match[3].strip

        path1 = resolve_test_operand(var_expr, vars).try(&.as_s?)
        path2 = resolve_test_operand(arg_expr, vars).try(&.as_s?)
        result = (path1 && path2 && File.exists?(path1) && File.exists?(path2)) ? File.same?(path1, path2) : false
        return negate ? !result : result
      end

      # `is mount`: real os.path.ismount(). Controller-side, like every
      # path test here.
      if condition.includes?(" is not is_mount")
        var_name = condition.gsub(" is not is_mount", "").strip
        return !mount_point?(vars, var_name)
      elsif condition.includes?(" is is_mount")
        var_name = condition.gsub(" is is_mount", "").strip
        return mount_point?(vars, var_name)
      end

      # Handle 'is is_abs' (plus "is not ...") - the `is*` spelling
      # (P2.3) of Ansible's absolute-path test, os.path.isabs.
      if condition.includes?(" is not is_abs")
        var_name = condition.gsub(" is not is_abs", "").strip
        return !(resolve_test_operand(var_name, vars).try(&.as_s?) || "").starts_with?("/")
      elsif condition.includes?(" is is_abs")
        var_name = condition.gsub(" is is_abs", "").strip
        return (resolve_test_operand(var_name, vars).try(&.as_s?) || "").starts_with?("/")
      end

      if condition.includes?(" is not mount")
        var_name = condition.gsub(" is not mount", "").strip
        return !mount_point?(vars, var_name)
      elsif condition.includes?(" is mount")
        var_name = condition.gsub(" is mount", "").strip
        return mount_point?(vars, var_name)
      end

      # vault_encrypted checks a string's content; vaulted_file reads a path
      # (controller-side) and checks its content.
      {"vault_encrypted", "vaulted_file"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !matches_vault_test?(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return matches_vault_test?(vars, var_name, test_name)
        end
      end

      # Handle 'is urn' (plus "is not ..." negation) - Ansible's
      # own test: validates the value is a syntactically well-formed
      # URN (RFC 8141: "urn:<nid>:<nss>").
      if condition.includes?(" is not urn")
        var_name = condition.gsub(" is not urn", "").strip
        return !matches_urn?(vars, var_name)
      elsif condition.includes?(" is urn")
        var_name = condition.gsub(" is urn", "").strip
        return matches_urn?(vars, var_name)
      end

      # Async-result tests require a MutableMapping result (raising "The
      # '<name>' test expects a dictionary" otherwise) and read Python
      # truthiness, not just integer 0/1 - see async_result_test?.
      {"started", "finished", "timedout", "unreachable"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !async_result_test?(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return async_result_test?(vars, var_name, test_name)
        end
      end
      if condition.includes?(" is not reachable")
        var_name = condition.gsub(" is not reachable", "").strip
        return !async_result_test?(vars, var_name, "reachable")
      elsif condition.includes?(" is reachable")
        var_name = condition.gsub(" is reachable", "").strip
        return async_result_test?(vars, var_name, "reachable")
      end

      # Jinja2 regex tests: match() anchors at the START only (re.match, not
      # a full-string anchor); search() matches anywhere. Arguments bind by
      # signature (pattern, ignorecase, multiline) positionally or by name, and
      # the pattern/flags are expressions, resolved via evaluate_value. A pattern
      # that fails to compile is a test-plugin failure, with PCRE2 errors
      # translated to Python's re.error wording.
      if ms = top_level_match_search_test(condition)
        var_expr, negate, anchored = ms[0], ms[1], ms[2] == "match"
        # Arguments bind by signature (pattern, ignorecase, multiline) - pattern
        # positionally or as `pattern=` kwarg, flags likewise. Never read the
        # whole list as one expression (an empty pattern matches everything).
        positional, kwargs = split_test_call_args(ms[3].strip)
        # The pattern argument is itself an expression (quoted literal or bare
        # variable): resolve via evaluate_value like var_expr, never treat a bare
        # word as literal regex text.
        pattern_expr = positional[0]? || kwargs["pattern"]? || ""
        pattern = case pv = evaluate_value(pattern_expr, vars)
                  when String then pv
                  when Nil    then ""
                  else             pv.to_s
                  end

        # Python's re.M moves ^/$ to line boundaries but keeps `.` from
        # crossing newlines, which Crystal spells MULTILINE_ONLY (its
        # MULTILINE is PCRE's MULTILINE|DOTALL combination).
        options = Regex::Options::None
        options |= Regex::Options::IGNORE_CASE if test_flag?(positional[1]? || kwargs["ignorecase"]?, vars)
        options |= Regex::Options::MULTILINE_ONLY if test_flag?(positional[2]? || kwargs["multiline"]?, vars)

        # Ansible stringifies a non-string with Python str(): None -> "None",
        # a list -> repr form with single-quoted items and True/False.
        str_value = case value = evaluate_value(var_expr, vars)
                    when String then value
                    when Nil    then "None"
                    when Bool   then value ? "True" : "False"
                    when Array(String)
                      ResultDisplay.python_repr(JSON::Any.new(value.map { |item| JSON::Any.new(item) }))
                    else value.to_s
                    end

        # A pattern that fails to COMPILE (`is search("[")` fed an
        # unescaped loop item) is a task-failing test-plugin error in
        # Ansible - Python's re.error wrapped as "The test plugin ...
        # failed: ..." - not a silent non-match; PCRE2's own wording and
        # offsets differ from Python's, so translate them.
        matched = begin
          !!(str_value =~ cached_regex(pattern, anchored, options))
        rescue e : Regex::Error | ArgumentError
          raise_regex_test_error(anchored ? "match" : "search", pattern, e, anchored)
        end
        return negate ? !matched : matched
      end

      # Ansible's is subset/superset/contains tests (ansible.builtin), plus
      # the issubset/issuperset spellings normalized to the base names.
      if test_match = condition.match(REGEX_SUBSET_TEST)
        var_expr = test_match[1].strip
        negate = !test_match[2]?.nil?
        written_name = test_match[3]
        # `issubset`/`issuperset` - the `is*` spellings (P2.1); identical
        # semantics to the base names, so normalize before dispatch. The
        # WRITTEN spelling still names the test plugin in a failure: real
        # reports 'ansible.builtin.issubset' for `is issubset` (issue
        # #3829).
        test_name = {"issubset" => "subset", "issuperset" => "superset"}.fetch(written_name, written_name)
        arg_expr = test_match[4].strip

        left, left_tagged = resolve_test_operand_or_undefined_with_tag(var_expr, vars)
        right, right_tagged = resolve_test_operand_or_undefined_with_tag(arg_expr, vars)

        result = begin
          case test_name
          when "subset"
            left_items = left ? VariableSubstitutor::FilterCore.test_operand_items(left, left_tagged) : [] of JSON::Any
            right_items = right ? VariableSubstitutor::FilterCore.test_operand_items(right, right_tagged) : [] of JSON::Any
            left_items.all? { |item| right_items.includes?(item) }
          when "superset"
            left_items = left ? VariableSubstitutor::FilterCore.test_operand_items(left, left_tagged) : [] of JSON::Any
            right_items = right ? VariableSubstitutor::FilterCore.test_operand_items(right, right_tagged) : [] of JSON::Any
            right_items.all? { |item| left_items.includes?(item) }
          else # "contains" - Python's `b in a` for whichever container shape *a* (left) actually is
            if l = left
              case raw = l.raw
              when Array
                l.as_a.includes?(right || JSON::Any.new(nil))
              when Hash
                KrikriJinjaFilters.dict_member?(l.as_h, right || JSON::Any.new(nil))
              when String
                if Krikri.bigint_digits(raw)
                  raise_contains_not_iterable(written_name, contains_container_type(raw, left_tagged))
                end
                # Issue #3861 (mirrors the engine registration's
                # #3826 fix): Python's `in` against a string requires
                # a string as its left operand, so a non-string needle
                # fails the task with the builtin's TypeError wording
                # instead of krikri answering from the stringified
                # needle. A bare literal names its type from its own
                # spelling (#3861); a variable-sourced needle reports
                # its ansible datatag class (#3863).
                case (failure = contains_needle_failure(right, arg_expr, right_tagged))
                when nil
                  l.as_s.includes?(right.try(&.as_s?) || right.to_s)
                else
                  raise TestPluginError.new(
                    PluginFailure.message("test", "ansible.builtin.#{written_name}",
                      "'in <string>' requires string as left operand, not #{failure}"), nil)
                end
              else
                raise_contains_not_iterable(written_name, contains_container_type(raw, left_tagged))
              end
            else
              false
            end
          end
        rescue ex : VariableSubstitutor::FilterCore::SetOperandError
          # Real's test plugin wrapper reports set()'s own TypeError
          # as the test plugin's failure (issue #3829), under the
          # test name the condition wrote.
          raise TestPluginError.new(
            PluginFailure.message("test", "ansible.builtin.#{written_name}",
              ex.message || "test failed"), nil)
        end

        return negate ? !result : result
      end

      # Generic fallback for an unhandled Jinja2 `is [not] <test>`: delegate
      # the whole condition to krikri-jinja's test library. Falling through to
      # truthiness would look the whole text up as a variable name and always
      # answer false.
      if (match = condition.match(/\bis\s+(?:not\s+)?(\w+)/)) &&
         KrikriJinja::BUILTIN_TESTS.has_key?(match[1])
        if match[1].in?("defined", "undefined")
          return evaluate_strict_defined_test(condition, vars)
        end
        rendered = render_engine_template("{{ (#{condition}) }}", vars, condition)
        return rendered.strip == "True"
      end
      if condition.match(REGEX_GENERIC_IS_TEST)
        rendered = render_engine_template("{{ (#{condition}) }}", vars, condition)
        return rendered.strip == "True"
      end

      # A bare function call as the whole condition (`lookup(...)`, `query(...)`)
      # must run: evaluate_value has no call syntax, so resolve the condition
      # text as a name and the call never executes. Delegate via a boolean
      # ternary so list/dict/string/int results get real Python truthiness.
      if condition =~ REGEX_BARE_CALL
        return evaluate_bare_call(condition, vars, strict, raise_undefined)
      end

      # Handle bare variable (truthiness check)
      evaluate_truthiness(condition, vars, strict, raise_undefined, python_truthiness)
    end

    # Python's `in` on a non-iterable haystack raises a TypeError that the
    # test-plugin wrapper turns into the task failure (issue #3859,
    # mirroring the engine registration's #3827 fix). YAML-loaded variable
    # scalars print their ansible datatag class; clause literals print the
    # plain Python name.
    private def self.raise_contains_not_iterable(test_name : String, type_name : String) : NoReturn
      raise TestPluginError.new(
        PluginFailure.message("test", "ansible.builtin.#{test_name}",
          "argument of type '#{type_name}' is not iterable"), nil)
    end

    private def self.contains_container_type(raw : String | Int64 | Float64 | Bool | Nil,
                                             tagged : Bool) : String
      case raw
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then tagged ? "_AnsibleTaggedInt" : "int"
      when Float64 then tagged ? "_AnsibleTaggedFloat" : "float"
      when String  then tagged ? "_AnsibleTaggedInt" : "int"
      else              "int"
      end
    end

    # The Python type name a `contains` needle fails with when the haystack
    # is a string, or nil when the substring search can answer (issue
    # #3861, mirroring the engine registration's #3826 fix): Python's `in`
    # against a string requires a string as its left operand, so int, bool,
    # float, NoneType and the lazy-container classes collection needles
    # arrive as all fail the task with the builtin's TypeError wording, and
    # the bigint sentinel's wire form is an int. The hand-rolled resolver
    # looks a bare literal needle up as a variable name and resolves it to
    # nothing, so the literal's own spelling names the type; an
    # unresolvable bare name (an undefined variable) keeps the resolver's
    # lenient verdict.
    private def self.contains_needle_failure(needle : JSON::Any?, arg_expr : String,
                                             tagged : Bool = false) : String?
      if needle
        case raw = needle.raw
        when String
          return nil if Krikri.bigint_digits(raw).nil?
          tagged ? "_AnsibleTaggedInt" : "int"
        when Nil          then "NoneType"
        when Bool         then "bool"
        when Int64, Int32 then tagged ? "_AnsibleTaggedInt" : "int"
        when Float64      then tagged ? "_AnsibleTaggedFloat" : "float"
        when Array        then "_AnsibleLazyTemplateList"
        else                   "_AnsibleLazyTemplateDict"
        end
      else
        bare_literal_needle_type(arg_expr)
      end
    end

    # The Python type a bare literal needle spells (issue #3861, the
    # hand-rolled resolver resolves one to no value): live-verified vs
    # ansible-core 2.21.6 in a bare when: - `contains(1)`/`contains(-1)`/
    # `contains(0x10)` report int, `contains(true)`/`contains(True)` bool,
    # `contains(none)`/`contains(None)` NoneType, `contains(1.5)`/
    # `contains(1e2)` float, `contains([1])` _AnsibleLazyTemplateList and
    # `contains({'a': 1})` _AnsibleLazyTemplateDict; the too-wide int
    # literal reports int like any other. nil for anything that is not a
    # bare literal - an unresolvable bare name keeps the resolver's lenient
    # verdict.
    private def self.bare_literal_needle_type(arg : String) : String?
      text = unwrap_all_outer_parens(arg.strip)
      return "int" if text.matches?(/\A-?(?:0|[1-9]\d*)\z/)
      return "int" if text.matches?(/\A-?0[xX][0-9a-fA-F]+\z/)
      return "int" if text.matches?(/\A-?0[oO][0-7]+\z/)
      return "int" if text.matches?(/\A-?0[bB][01]+\z/)
      return "float" if text.matches?(/\A-?(?:\d+\.\d*|\d*\.\d+)(?:[eE][+-]?\d+)?\z/)
      return "float" if text.matches?(/\A-?\d+[eE][+-]?\d+\z/)
      return "bool" if text.in?("true", "True", "false", "False")
      return "NoneType" if text.in?("none", "None")
      return "_AnsibleLazyTemplateList" if text.starts_with?('[') && text.ends_with?(']')
      return "_AnsibleLazyTemplateDict" if text.starts_with?('{') && text.ends_with?('}')
      nil
    end

    LOOKUP_CALL_SITE = /\b(?:lookup|query|q)\s*\(/
    READ_LOOKUP_CALL = /\b(?:lookup|query|q)\s*\(\s*['"](?:ansible\.(?:builtin|legacy)\.)?(?:env|vars|varnames|file|fileglob|first_found|items|list|dict|flattened|together|nested|subelements|sequence|indexed_items|ini|csvfile|config)['"]/

    # Whether every lookup *condition* calls is a built-in that only reads.
    # errors= is left out: its warning would print once per evaluation.
    # A condition with no lookup at all is not "only read lookups": that
    # would re-enable the probe for a role-local filter_plugins call, whose
    # side effect cannot be replayed and must run only once.
    private def self.only_read_lookups?(condition : String, vars : Hash(String, JSON::Any)) : Bool
      sites = condition.scan(LOOKUP_CALL_SITE).size
      sites > 0 && !condition.includes?("errors=") &&
        sites == condition.scan(READ_LOOKUP_CALL).size &&
        !Krikri.probe_has_plugin_filter_call?(condition, vars)
    end

    # The strict probe first, so an undefined lookup term fails instead of
    # rendering falsy (issue #3575); the replay keeps the lookup to one run.
    private def self.evaluate_bare_call(condition : String, vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool) : Bool
      LookupReplay.scope do |replay|
        mark = replay.mark
        if raise_undefined
          failure = Krikri.strict_undefined_probe_failure(condition, vars)
          if failure
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
        end
        touched = replay.advanced_since?(mark)
        renderer = VariableSubstitutor::JinjaRenderer.new(vars, true)
        if strict && !allow_broken_conditionals?
          if touched
            replay.replay_from(mark) do
              strict_conditional_value_type(renderer, condition, vars, raise_undefined)
            end
          else
            strict_conditional_value_type(renderer, condition, vars, raise_undefined)
          end
          touched = true
        end
        rendered = ""
        if touched
          replay.replay_from(mark) do
            rendered = renderer.render("{{ 'True' if (#{condition}) else 'False' }}")
          end
        else
          rendered = renderer.render("{{ 'True' if (#{condition}) else 'False' }}")
        end
        rendered.strip == "True"
      end
    end

    # The engine's value for an expression with a test nested inside another
    # operator, failing the way ansible does when operands do not fit.
    def self.nested_test_value(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      VariableSubstitutor::JinjaRenderer.evaluate_structured(expr, vars, strict: true)
    rescue e : KrikriJinja::TemplateError
      message = TestPrecedence.python_type_error(e.raw_message)
      if e.kind == KrikriJinja::ErrorKind::Undefined
        blamed = Krikri.undefined_fallback_blamed_name(expr, vars) ||
                 Krikri.undefined_message_blamed_name(e.raw_message)
        raise UndefinedVariableError.new(message, blamed)
      end
      raise RenderExpressionError.new(message)
    end

    private def self.evaluate_nested_test(condition : String, vars : Hash(String, JSON::Any), strict : Bool) : Bool
      value = nested_test_value(condition, vars).try(&.raw)
      return value if value.is_a?(Bool)

      truthy, type = case value
                     when String
                       if digits = Krikri.bigint_digits(value)
                         {bigint_truthy?(digits), "int"}
                       else
                         {!value.empty?, "str"}
                       end
                     when Int   then {value != 0, "int"}
                     when Float then {value != 0, "float"}
                     when Array then {!value.empty?, "list"}
                     when Hash  then {!value.empty?, "dict"}
                     else            {false, "NoneType"}
                     end
      raise ConditionalBooleanError.for_result(truthy, type) if strict && !allow_broken_conditionals?
      truthy
    end

    # Strip ALL enclosing paren layers (#unwrap_outer_parens strips one).
    private def self.unwrap_all_outer_parens(expr : String) : String
      loop do
        unwrapped = unwrap_outer_parens(expr)
        break if unwrapped == expr
        expr = unwrapped
      end
      expr
    end

    # If one paren pair encloses the whole expr (start matched only at the
    # final char, quotes/inner parens balanced), return the interior.
    private def self.unwrap_outer_parens(expr : String) : String
      return expr unless expr.starts_with?("(")

      depth = 0
      in_quotes = false
      quote_char = ' '
      expr.each_char_with_index do |char, idx|
        if (char == '"' || char == '\'') && !escaped_quote_at?(expr, idx)
          if in_quotes && char == quote_char
            in_quotes = false
          elsif !in_quotes
            in_quotes = true
            quote_char = char
          end
        end

        next if in_quotes

        if char == '('
          depth += 1
        elsif char == ')'
          depth -= 1
          # If depth returns to 0 before the final char, the paren at the
          # start is not a full-wrap (the expression has trailing content),
          # so don't unwrap.
          return expr if depth == 0 && idx < expr.size - 1
        end
      end

      # Depth 1 after the loop means the whole expr was `(...)` - unwrap.
      expr[1..-2].strip
    end

    # Python `or`/`and` return one operand's own value unchanged (first
    # truthy/falsy, else the last) - never a coerced bool. Find the deciding
    # operand by a non-strict pass, re-evaluate ONLY it under the caller's
    # strict, so an unreached operand's type never matters.
    private def self.evaluate_short_circuit_operator(parts : Array(String), vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool, is_or : Bool, python_truthiness : Bool = false) : Bool
      replay = LookupReplay.current
      deciding_mark : Int32? = nil
      deciding = short_circuit_deciding_operand(parts, is_or) do |part|
        deciding_mark = replay.try(&.mark)
        # A quoted string LITERAL operand's own truthiness is Python's
        # bool(<its content>) - a non-empty string is truthy regardless
        # of what its text reads like - never the result of re-evaluating
        # that text as a live expression (the recursive re-templating bug
        # class this codebase's own AGENTS.md flags as recurring). Found
        # via crazikPL.logging's legacy double-quoted operand (round
        # 72000): `when: (("'rsyslog_elks' in group_names") or
        # rsyslog_use_remote)` - the inner operand is a string LITERAL
        # whose content merely happens to read like an `in` test, but the
        # non-strict truthiness pass below re-parsed that text as live
        # code, so with 'rsyslog_elks' absent from group_names the
        # literal read as falsy and the short-circuit fell through to
        # `rsyslog_use_remote` instead - a different, silently-wrong
        # answer than Ansible, where Python's `or` short-circuits to
        # the non-empty string itself and never evaluates the second
        # operand at all.
        # The probe answers Python's own question - which operand would
        # the real expression return - so under a strict (when:/
        # changed_when:/failed_when:) evaluation it has to use Python
        # truthiness: a stored plain "False" STRING is truthy there, and
        # reading it as falsy stopped the walk at the wrong operand
        # (`php_reinstall or not php_is_installed or php_new_version`
        # short-circuited on `not php_is_installed` and never reached the
        # genuinely string-valued php_new_version real ansible fails on -
        # issue #1349).
        if content = quoted_string_literal(part)
          !content.empty?
        else
          evaluate(part.strip, vars, false, raise_undefined, python_truthiness: strict || python_truthiness)
        end
      end || parts.last
      # When the deciding operand is itself a quoted string literal, the
      # whole expression's value IS that raw string (real Python's
      # or/and return one operand's own value unchanged, never a bool) -
      # returned as-is, not re-parsed. Under strict (when:/
      # changed_when:/failed_when:) that non-bool str is exactly what
      # ansible-core 2.19's conditional type check rejects, regardless of
      # the string's own truthiness or whether the remaining operands
      # would have been reached. A variable that merely RESOLVES to a
      # string is untouched (see the deciding re-evaluation below) - the
      # defect is specifically a string literal operand in the condition
      # source itself.
      if content = quoted_string_literal(deciding)
        if strict && !allow_broken_conditionals?
          raise ConditionalBooleanError.for_result(!content.empty?, "str")
        end
        return !content.empty?
      end
      if mark = deciding_mark
        passed = false
        LookupReplay.replaying_from(mark) do
          passed = evaluate(deciding.strip, vars, strict, raise_undefined, python_truthiness: python_truthiness)
        end
        return passed
      end
      evaluate(deciding.strip, vars, strict, raise_undefined, python_truthiness: python_truthiness)
    end

    # If *expr* is entirely one quoted literal (after strip/paren unwrap),
    # return its content; nil otherwise. An unescaped opening-quote char in
    # the interior means an expression (`"a" in x`), not one literal.
    private def self.quoted_string_literal(expr : String) : String?
      s = expr.strip
      s = unwrap_all_outer_parens(s)
      return nil if s.size < 2

      quote = s[0]
      return nil unless (quote == '"' || quote == '\'') && s[-1] == quote

      inner = s[1..-2]
      i = 0
      while i < inner.size
        char = inner[i]
        if char == '\\' && i + 1 < inner.size
          i += 2
          next
        end
        return nil if char == quote
        i += 1
      end
      inner
    end

    # Strict type check for delegation verdicts: ansible checks the VALUE
    # (`and`/`or`/ternary return operands unchanged). Only a STRING result is
    # checked; Bool passes, Undefined stays lenient. Lineage origin only for
    # lookup('env', X) (see #strict_boolean_lineage_origin).
    private def self.strict_conditional_value_type(renderer : VariableSubstitutor::JinjaRenderer, expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : Nil
      surrendered = false
      resolved = begin
        renderer.evaluate_value!(expr)
      rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
        raise e
      rescue
        # Deliberate lenient fallback: any other evaluation failure means the
        # engine declined to answer, not a task failure (see surrendered).
        surrendered = true
        nil
      end
      # An engine-level evaluation failure must never turn an evaluator
      # capability gap into a task failure - the same declines-and-hands-on
      # contract #evaluate's own strict-undefined probe follows. The arm's
      # own render below still decides the real outcome in that case.
      return if surrendered
      return unless resolved
      case value = resolved.raw
      when Bool
        return
      when Nil
        raise ConditionalBooleanError.for_result(false, "NoneType")
      when Int64, Int32
        raise ConditionalBooleanError.for_result(value != 0, "int")
      when Float64
        raise ConditionalBooleanError.for_result(value != 0.0, "float")
      when Array
        raise ConditionalBooleanError.for_result(!value.empty?, "list")
      when Hash
        raise ConditionalBooleanError.for_result(!value.empty?, "dict")
      when String
        if digits = Krikri.bigint_digits(value)
          raise ConditionalBooleanError.for_result(bigint_truthy?(digits), "int")
        end
        if value == Krikri::OMIT_SENTINEL
          # Same Omit treatment #evaluate_truthiness gives a String result:
          # the Omit wording, not a
          # generic type error, is what the task reports.
          raise ConditionalBooleanError.omit_scalar
        end
        # "undefined" is the unresolved-lookup sentinel and "True"/"False"
        # a preserved-boolean-template's rendering - the same carve-outs
        # the bare variable's String gate keeps, never typing them as the
        # call's own non-boolean result.
        unless value == "undefined" || value == "True" || value == "False"
          raise ConditionalBooleanError.for_result(!value.empty?, "str",
            strict_boolean_origin_clause(expr, vars, raise_undefined))
        end
      end
    end

    # The ` at "<origin>"` clause for the strict boolean error. Only the
    # `lookup('env', X)` shape is emitted (arg single-quoted even when
    # double-quoted in the condition); every other lookup's positional
    # `<file>:line:col` origin has no source-position lineage here and stays
    # clause-less rather than guessed.
    private def self.strict_boolean_origin_clause(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : String
      if origin = strict_boolean_lineage_origin(expr, vars, raise_undefined)
        return " at \"#{origin}\""
      end
      ""
    end

    # Walk *expr* the way Python short-circuiting would (ternary branch,
    # deciding and/or operand) to the bare `lookup('env', LITERAL)` the final
    # str came from; nil when unattributable. Operand evaluations reuse the
    # non-strict #evaluate the deciding-operand search uses, so this walk
    # only changes the error MESSAGE, never the verdict.
    private def self.strict_boolean_lineage_origin(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : String?
      condition = expr
      condition = unwrap_all_outer_parens(condition)
      if m = condition.match(REGEX_ENV_LOOKUP_ORIGIN)
        arg = m[1]? || m[2]?
        return nil unless arg
        return "<environment variable '#{arg}'>"
      end

      # Ternary - the strict-checked expression's value IS the chosen
      # branch's value, so the origin goes looking inside that branch only.
      if ternary = split_ternary(condition)
        then_part = ternary[0]
        test = ternary[1]
        else_part = ternary[2]
        branch = evaluate(test, vars, false, raise_undefined) rescue nil
        return nil if branch.nil?
        chosen = branch ? then_part : else_part
        return strict_boolean_lineage_origin(chosen, vars, raise_undefined)
      end

      # and/or - real's short-circuit returns the first falsy operand for
      # `and` / first truthy for `or` (or the LAST operand if none
      # qualify), so the origin search follows the same per-operand
      # truthiness walk (quoted string literals keep the special constant
      # truthiness #evaluate_short_circuit_operator pins) and descends only
      # into the operand that actually produced the final value.
      {" or ", " and "}.each do |operator|
        next unless condition.includes?(operator)
        parts = split_by_operator(condition, operator)
        next unless split_progressed?(parts, condition)
        is_or = operator == " or "
        deciding = short_circuit_deciding_operand(parts, is_or) do |part|
          if content = quoted_string_literal(part)
            !content.empty?
          else
            evaluate(part.strip, vars, false, raise_undefined) rescue nil
          end
        end
        return nil if deciding.nil?
        return strict_boolean_lineage_origin(deciding, vars, raise_undefined)
      end
      nil
    end

    # Top-level `or`/`and` split as {is_or, operands}, or nil when there is
    # no top-level operator or both are mixed. The scan honors parens,
    # brackets and quotes, so a nested operator stays with its operand.
    def self.split_boolean_chain(condition : String) : {Bool, Array(String)}?
      or_parts = split_by_operator(condition, " or ")
      and_parts = split_by_operator(condition, " and ")
      or_split = split_progressed?(or_parts, condition)
      and_split = split_progressed?(and_parts, condition)
      return nil if or_split && and_split
      return {true, or_parts} if or_split
      return {false, and_parts} if and_split
      nil
    end

    # Splits a Python/Jinja ternary (`then if test else otherwise`) into
    # {then, test, otherwise}, or nil when *condition* is not a well-formed
    # top-level ternary. Uses the paren/quote-depth-aware #split_by_operator,
    # so a ternary nested inside parens stays with its enclosing expression
    # and only surfaces once the outer parens are unwrapped by recursion.
    private def self.split_ternary(condition : String) : {String, String, String}?
      return nil unless condition.includes?(" if ") && condition.includes?(" else ")
      if_parts = split_by_operator(condition, " if ")
      return nil unless if_parts.size == 2
      else_parts = split_by_operator(if_parts[1], " else ")
      return nil unless else_parts.size == 2
      {if_parts[0], else_parts[0], else_parts[1]}
    end

    # Walks a top-level `or`/`and` chain left to right and returns the
    # operand real Python short-circuiting would select: the first operand
    # whose truthiness equals *is_or* (first truthy for `or`, first falsy
    # for `and`), or the LAST operand when none qualify. The block yields
    # each part and returns its truthiness, or nil to abort the walk (the
    # helper then returns nil). Quoted-literal truthiness and the evaluate
    # options stay at each call site because the three callers differ in
    # deprecation suppression and error handling.
    private def self.short_circuit_deciding_operand(parts : Array(String), is_or : Bool, & : String -> Bool?) : String?
      deciding = parts.last
      parts.each do |part|
        part_truthy = yield part
        return nil if part_truthy.nil?
        if part_truthy == is_or
          deciding = part
          break
        end
      end
      deciding
    end

    # Whether splitting actually broke *condition* down. A single part
    # equal to the original means no real split happened, so recursing on
    # it would not terminate.
    private def self.split_progressed?(parts : Array(String), condition : String) : Bool
      parts.size > 1 || (parts.size == 1 && parts[0].strip != condition.strip)
    end

    # True when the quote at *index* is escaped: the backslash run before
    # it has ODD length. In `'\\'` the closing quote follows one backslash,
    # but that backslash is itself escaped, so the quote really closes - a
    # naive `text[i-1] != '\\'` check left the scanner inside the string.
    private def self.escaped_quote_at?(text : String, index : Int32) : Bool
      backslashes = 0
      while backslashes < index && text[index - backslashes - 1] == '\\'
        backslashes += 1
      end
      backslashes.odd?
    end

    private def self.operator_at?(condition : String, index : Int32, operator : String) : Bool
      return false if index + operator.size > condition.size

      operator.each_char.with_index do |operator_char, offset|
        return false unless condition[index + offset] == operator_char
      end
      true
    end

    # Index of the first TOKEN-level *operator* (outside quotes/brackets),
    # or nil. Reporting the first index (not a split) keeps Python's
    # "split at the first operator" reading (issue #983). The scan tracks
    # quotes/depth exactly like #split_by_operator, so they cannot disagree.
    private def self.top_level_operator_index(condition : String, operator : String) : Int32?
      paren_depth = 0
      in_quotes = false
      quote_char = ' '
      i = 0

      while i < condition.size
        char = condition[i]

        if (char == '"' || char == '\'') && !escaped_quote_at?(condition, i)
          if in_quotes && char == quote_char
            in_quotes = false
          elsif !in_quotes
            in_quotes = true
            quote_char = char
          end
        end

        if !in_quotes
          if char == '(' || char == '[' || char == '{'
            paren_depth += 1
          elsif char == ')' || char == ']' || char == '}'
            paren_depth -= 1
          end
        end

        return i if !in_quotes && paren_depth == 0 && operator_at?(condition, i, operator)

        i += 1
      end

      nil
    end

    # The top-level `X is [not] match(...)`/`search(...)` split, respecting
    # paren depth so a nested test in an operand (`(ts if x is match('a')
    # else b) is match('a')`) is not mistaken for the outer test.
    private def self.top_level_match_search_test(condition : String) : {String, Bool, String, String}?
      idx = top_level_operator_index(condition, " is ")
      return nil unless idx
      rest = condition[(idx + 4)..].strip
      negate = false
      if rest.starts_with?("not ")
        negate = true
        rest = rest[4..].strip
      end
      name = if rest.starts_with?("match(")
               "match"
             elsif rest.starts_with?("search(")
               "search"
             else
               return nil
             end
      return nil unless rest.ends_with?(')')
      {condition[0, idx].strip, negate, name, rest[(name.size + 1)...(rest.size - 1)]}
    end

    # Jinja2 call-argument parsing for the regex tests: positionals in
    # signature order plus trailing kwargs.
    private def self.split_test_call_args(args : String) : {Array(String), Hash(String, String)}
      positional = [] of String
      kwargs = {} of String => String
      split_by_operator(args, ",").each do |arg|
        stripped = arg.strip
        if kw = stripped.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)/)
          kwargs[kw[1]] = stripped[kw[0].size..].strip
        else
          positional << stripped
        end
      end
      {positional, kwargs}
    end

    # The ignorecase/multiline args are plain `if flag:` in Ansible's test
    # body, so Python truthiness applies ("False" is truthy; `multiline=True`
    # is a literal bool, not a variable lookup).
    private def self.test_flag?(expr : String?, vars : Hash(String, JSON::Any)) : Bool
      return false unless expr
      case expr.strip
      when "True", "true"   then return true
      when "False", "false" then return false
      when "None", "none"   then return false
      end
      value = resolve_test_operand(expr, vars)
      value.nil? ? false : python_truthy?(value)
    end

    # Split by *operator* at bracket depth 0 outside quotes. Bounded
    # per-char comparison plus a String::Builder accumulator.
    private def self.split_by_operator(condition : String, operator : String) : Array(String)
      parts = [] of String
      current = String::Builder.new
      paren_depth = 0
      in_quotes = false
      quote_char = ' '
      i = 0

      while i < condition.size
        char = condition[i]

        # Track quotes
        if (char == '"' || char == '\'') && !escaped_quote_at?(condition, i)
          if in_quotes && char == quote_char
            in_quotes = false
          elsif !in_quotes
            in_quotes = true
            quote_char = char
          end
        end

        # Track bracket nesting - parens, subscripts and dict literals.
        # Ansible tokenizes `or`/`and`/`if` inside any of them as part of
        # the expression, not as a top-level split point (ansible
        # evaluates `a[b or c]` as one operand).
        if !in_quotes
          if char == '(' || char == '[' || char == '{'
            paren_depth += 1
          elsif char == ')' || char == ']' || char == '}'
            paren_depth -= 1
          end
        end

        # Check for operator
        if !in_quotes && paren_depth == 0
          if operator_at?(condition, i, operator)
            parts << current.to_s.strip
            current = String::Builder.new
            i += operator.size
            next
          end
        end

        current << char
        i += 1
      end

      final = current.to_s.strip
      parts << final unless final.empty?
      parts
    end

    # Single-argument `default()` substitutes ONLY for a genuinely
    # UNDEFINED variable, never a defined null - so `x | default(None) != None`
    # is False whenever x exists, even as bare YAML null. Narrows to `==`/`!=`
    # against bare None/none with a bare-name base whose every filter is a
    # single-arg default()/d(): resolution never round-trips through text,
    # so null-ness survives. Anything else returns nil to the generic path.
    private def self.default_chain_vs_none(left_expr : String, right_expr : String, operator : String,
                                           vars : Hash(String, JSON::Any)) : Bool?
      return nil unless operator == "==" || operator == "!="

      chain_expr = nil
      if left_expr != "None" && left_expr != "none" && (right_expr == "None" || right_expr == "none")
        chain_expr = left_expr
      elsif right_expr != "None" && right_expr != "none" && (left_expr == "None" || left_expr == "none")
        chain_expr = right_expr
      end
      return nil unless chain_expr

      parts = VariableSubstitutor::FilterEngine.split_chain(chain_expr)
      return nil if parts.size < 2

      base = parts[0]
      return nil unless base.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

      value = vars[base]?
      # A base whose own raw value is unrendered Jinja needs
      # Ansible's recursive re-templating before its null-ness is
      # meaningful - the generic path already handles that strictly, so
      # hand the case back rather than answer from the raw template text.
      return nil if (raw = value.try(&.raw)).is_a?(String) && raw.includes?("{{")

      parts[1..].each do |filter_expr|
        match = filter_expr.match(/\A(?:default|d)\s*\((.*)\)\z/m)
        return nil unless match

        arg_text = match[1].strip
        # A top-level comma means the 2-arg boolean form
        # (`default(fallback, true)` substitutes for falsy too, not just
        # undefined) - unverified here, so the generic path keeps it.
        return nil if arg_text.includes?(",")

        arg = case arg_text
              when "None", "none", "null" then JSON::Any.new(nil)
              when "True", "true"         then JSON::Any.new(true)
              when "False", "false"       then JSON::Any.new(false)
              else
                if int_val = arg_text.to_i64?
                  JSON::Any.new(int_val)
                elsif arg_text.size >= 2 && (arg_text.starts_with?('"') && arg_text.ends_with?('"')) ||
                      (arg_text.starts_with?('\'') && arg_text.ends_with?('\''))
                  JSON::Any.new(decode_jinja_escapes(arg_text[1..-2]))
                end
              end
        return nil unless arg

        # Single-arg default(): substitute only for a genuinely absent
        # base. A substituted None is a real None, not Undefined, so a
        # later `| default(...)` in the same chain no longer applies.
        value = arg if value.nil?
      end

      equal = value.nil? || value.raw.nil?
      operator == "==" ? equal : !equal
    end

    # Whether *condition* uses expression syntax the text splitters below
    # cannot faithfully group: a `~` join, a chained comparison, or a unary
    # sign. Only comparison conditions qualify - the engine verdict is a
    # boolean there, so no strict type check of a raw value is needed.
    private def self.engine_owned_condition?(condition : String) : Bool
      compares = 0
      has_tilde = false
      has_unary = false
      depth = 0
      in_quotes = false
      quote = ' '
      i = 0
      while i < condition.size
        char = condition[i]
        if in_quotes
          if char == '\\'
            i += 2
            next
          end
          in_quotes = false if char == quote
          i += 1
          next
        end
        if char == '\'' || char == '"'
          in_quotes = true
          quote = char
          i += 1
          next
        end
        if char == '(' || char == '[' || char == '{'
          depth += 1
          i += 1
          next
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1 if depth > 0
          i += 1
          next
        end
        if depth == 0
          if char == '~'
            has_tilde = true
            i += 1
            next
          end
          if char == '=' || char == '!' || char == '<' || char == '>'
            if i + 1 < condition.size && condition[i + 1] == '='
              compares += 1
              i += 2
              next
            elsif char == '<' || char == '>'
              compares += 1
              i += 1
              next
            end
          end
        end
        if (char == '-' || char == '+') && unary_sign_at?(condition, i)
          has_unary = true
        end
        i += 1
      end
      compares > 0 && (has_tilde || compares >= 2 || has_unary)
    end

    private def self.unary_sign_at?(condition : String, index : Int32) : Bool
      j = index - 1
      while j >= 0 && condition[j].whitespace?
        j -= 1
      end
      return true if j < 0
      prev = condition[j]
      return true if "([{,:=<>!&|+-*/%~".includes?(prev)
      return false unless prev.alphanumeric? || prev == '_'
      k = j
      while k >= 0 && (condition[k].alphanumeric? || condition[k] == '_')
        k -= 1
      end
      condition[(k + 1)..j].in?("and", "or", "not", "in", "is", "if", "else", "elif")
    end

    # Evaluate comparison operators.
    private def self.evaluate_comparison(condition : String, operator : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # Split at the operator's first TOKEN-level occurrence (#top_level_
      # operator_index), not String#split's first: a quoted occurrence earlier
      # (issue #983) would truncate both operands mid-string.
      operator_index = top_level_operator_index(condition, operator)
      return false unless operator_index

      left_expr = condition[0, operator_index].strip
      right_expr = condition[(operator_index + operator.size)..].strip

      none_result = default_chain_vs_none(left_expr, right_expr, operator, vars)
      return none_result unless none_result.nil?

      dict_result = evaluate_dict_comparison(left_expr, right_expr, operator, vars, raise_undefined)
      return dict_result unless dict_result.nil?

      list_result = evaluate_list_comparison(left_expr, right_expr, operator, vars)
      return list_result unless list_result.nil?

      left = evaluate_value(left_expr, vars, raise_undefined)
      right = evaluate_value(right_expr, vars, raise_undefined)

      ordering_type_check!(left, right, operator, left_expr, right_expr) if ["<", ">", "<=", ">="].includes?(operator)

      case operator
      when "=="
        values_equal?(left, right)
      when "!="
        !values_equal?(left, right)
      else
        ordered_result(compare_values(left, right), operator)
      end
    end

    # Dict-literal comparisons: this evaluator has no dict type, so compare
    # over canonical JSON - a dict-literal side via #jinja_dict_to_json, the
    # other side resolved normally (dict results render as compact JSON) and
    # re-parsed; JSON::Any #== is a deep structural compare. Nil when neither
    # side is dict-shaped, leaving the generic path.
    private def self.evaluate_dict_comparison(left_expr : String, right_expr : String, operator : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : Bool?
      return nil unless operator == "==" || operator == "!="
      return nil unless dict_shaped?(left_expr) || dict_shaped?(right_expr)

      left_json = dict_operand_json(left_expr, vars, raise_undefined)
      right_json = dict_operand_json(right_expr, vars, raise_undefined)
      return engine_dict_compare(left_expr, right_expr, operator, vars) if left_json.nil? || right_json.nil?

      begin
        equal = JSON.parse(left_json) == JSON.parse(right_json)
      rescue JSON::ParseException
        return engine_dict_compare(left_expr, right_expr, operator, vars)
      end
      operator == "==" ? equal : !equal
    end

    # Last resort when canonical JSON cannot settle a dict comparison
    # (e.g. a filter-chain result rendering as Python repr): Jinja evaluates
    # `X == Y` in one pass with full dict/filter semantics - delegate to
    # krikri-jinja for expressions it supports.
    private def self.engine_dict_compare(left_expr : String, right_expr : String, operator : String, vars : Hash(String, JSON::Any)) : Bool
      expression = "#{left_expr} #{operator} #{right_expr}"
      if !expression.includes?("|") && !expression.includes?("hostvars") &&
         !expression.includes?("lookup(") && !expression.includes?("query(") && !expression.match(/\bis\s+/)
        rendered = render_engine_template("{{ 'True' if (#{expression}) else 'False' }}",
          vars, expression)
        return rendered.strip == "True"
      end
      rendered = render_engine_template("{{ 'True' if (#{expression}) else 'False' }}", vars, expression)
      rendered.strip == "True"
    end

    # Whether an operand is syntactically a dict literal (`{...}` after
    # paren unwrap) - a cheap shape check; #jinja_dict_to_json does the real
    # parsing and returns nil on anything it cannot handle.
    private def self.dict_shaped?(expr : String) : Bool
      e = expr.strip
      e = unwrap_all_outer_parens(e)
      e.size >= 2 && e.starts_with?('{') && e.ends_with?('}')
    end

    # Resolve one dict-shaped operand to canonical JSON text: literal via
    # #jinja_dict_to_json, other expressions via #evaluate_value. Nil when
    # not dict-shaped or the rendering does not parse as JSON.
    private def self.dict_operand_json(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : String?
      e = expr.strip
      e = unwrap_all_outer_parens(e)
      if e.starts_with?('{') && e.ends_with?('}')
        return jinja_dict_to_json(e)
      end

      value = evaluate_value(expr, vars, raise_undefined)
      return nil unless value.is_a?(String)
      text = value.strip
      return nil unless text.starts_with?('{') && text.ends_with?('}')
      text
    end

    private def self.evaluate_list_comparison(left_expr : String, right_expr : String, operator : String, vars : Hash(String, JSON::Any)) : Bool?
      return nil unless operator == "==" || operator == "!="
      return nil unless list_shaped?(left_expr) || list_shaped?(right_expr)

      left = structured_list_operand(left_expr, vars)
      right = structured_list_operand(right_expr, vars)
      return nil if left.nil? || right.nil?

      equal = left.size == right.size &&
              left.zip(right).all? { |(lhs, rhs)| values_equal?(json_any_to_value(lhs), json_any_to_value(rhs)) }
      operator == "==" ? equal : !equal
    end

    private def self.list_shaped?(expr : String) : Bool
      e = expr.strip
      e = unwrap_all_outer_parens(e)
      e.size >= 2 && e.starts_with?('[') && e.ends_with?(']')
    end

    private def self.structured_list_operand(expr : String, vars : Hash(String, JSON::Any)) : Array(JSON::Any)?
      e = expr.strip
      e = unwrap_all_outer_parens(e)
      return nil if e.includes?("lookup(") || e.includes?("query(")

      typed = structured_value_or_nil do
        VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate_structured(e)
      end
      return nil unless typed && typed.raw.is_a?(Array)

      elements = typed.raw.as(Array)
      elements.each do |element|
        raw = element.raw
        return nil if raw.is_a?(Array) || raw.is_a?(Hash)
        return nil if raw.is_a?(String) && (raw.includes?("{{") || raw.includes?("{%"))
      end
      elements
    end

    # Parse a Jinja dict literal into canonical JSON text (quoted/bare keys,
    # strings with escapes, numbers, bools, none/null, nesting). Nil on
    # anything unparseable - the caller falls back to the generic path.
    private def self.jinja_dict_to_json(expr : String) : String?
      text = expr.strip
      return nil unless text.size >= 2 && text.starts_with?('{') && text.ends_with?('}')

      items = split_top_level(text[1..-2], ',')
      return nil if items.nil?

      pairs = [] of String
      items.each do |item|
        pair = split_top_level(item, ':')
        return nil if pair.nil? || pair.size != 2

        key = pair[0].strip
        key = key[1..-2] if key.size >= 2 && ((key.starts_with?('"') && key.ends_with?('"')) || (key.starts_with?('\'') && key.ends_with?('\'')))
        return nil if key.empty?
        return nil if key.includes?('"')

        value_json = jinja_value_to_json(pair[1].strip)
        return nil if value_json.nil?
        pairs << %("#{key}": #{value_json})
      end
      "{#{pairs.join(",")}}"
    end

    # Render one Jinja dict VALUE as JSON text; anything unhandled fails (nil).
    private def self.jinja_value_to_json(expr : String) : String?
      e = expr.strip
      if e.starts_with?('{')
        return jinja_dict_to_json(e)
      end
      if e.starts_with?('[') && e.ends_with?(']')
        inner_items = split_top_level(e[1..-2], ',')
        return nil if inner_items.nil?
        rendered = [] of String
        inner_items.each do |item|
          rendered_item = jinja_value_to_json(item)
          return nil if rendered_item.nil?
          rendered << rendered_item
        end
        return "[#{rendered.join(",")}]"
      end
      if (e.starts_with?('"') && e.ends_with?('"')) || (e.starts_with?('\'') && e.ends_with?('\''))
        interior = decode_jinja_escapes(e[1..-2])
        escaped = interior.gsub('\\', "\\\\").gsub('"', "\\\"")
        return "\"#{escaped}\""
      end
      return e if e == "true" || e == "True"
      return e if e == "false" || e == "False"
      return "null" if e == "none" || e == "None" || e == "null"
      return e if e.to_i64?
      return e if e.to_f64?
      nil
    end

    # Split *text* on *separator* at top nesting only (quote/brace/bracket
    # aware; paren-aware when *include_parens*, for the loop-sequence
    # splitter). Nil for unbalanced input.
    def self.split_top_level(text : String, separator : Char, include_parens : Bool = false) : Array(String)?
      parts = [] of String
      current = String::Builder.new
      depth = 0
      quote = nil
      escaped = false
      text.each_char do |char|
        if quote
          current << char
          if escaped
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == quote
            quote = nil
          end
          next
        end
        case char
        when '"', '\''
          quote = char
          current << char
        when '{', '['
          depth += 1
          current << char
        when '('
          depth += 1 if include_parens
          current << char
        when '}', ']'
          return nil if depth == 0
          depth -= 1
          current << char
        when ')'
          if include_parens
            return nil if depth == 0
            depth -= 1
          end
          current << char
        when separator
          if depth == 0
            parts << current.to_s
            current = String::Builder.new
          else
            current << char
          end
        else
          current << char
        end
      end
      return nil unless quote.nil? && depth == 0
      parts << current.to_s
      parts
    end

    # Evaluate 'in'. Resolves *left_expr* and compares against the quoted
    # *compare_to_expr* using *operator_expr* - see the call site above.
    private def self.result_field(vars : Hash(String, JSON::Any), var_name : String, test_name : String) : Bool
      # A result test can subscript the registration (`x.results[i] is changed`):
      # resolve dotted/indexed/filter-chain/call/parenthesized operands to their
      # VALUE via VariableLookup / structural evaluation, matching how ansible
      # applies the test (issue #2209). A non-mapping result raises the
      # plugin-wrapped wording; a missing registration stays false.
      result =
        if expression_operand?(var_name)
          structured_operand_value(vars, var_name)
        elsif var_name.includes?(".") || var_name.includes?("[")
          VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(var_name)
        else
          vars[var_name]?
        end
      return false unless result

      # ansible's failed/succeeded/changed/skipped tests require a
      # MutableMapping result and raise the plugin-wrapped wording on any
      # other value (IT-022); the unguarded `result["failed"]?` below used
      # to throw Crystal's own "Expected Hash for #[]?" on a string. An
      # unresolved/missing registration stays false as before.
      hash = result.as_h?
      unless hash
        detail = case test_name
                 when "failed", "failure", "succeeded", "success", "successful"
                   "failed"
                 when "changed", "change"
                   "changed"
                 when "skipped", "skip"
                   "skipped"
                 else
                   test_name
                 end
        text = PluginFailure.message("test", "ansible.builtin.#{test_name}",
          "The '#{detail}' test expects a dictionary")
        raise TestPluginError.new(text, nil)
      end
      failed = hash["failed"]?.try(&.as_bool?) || false
      case test_name
      when "succeeded", "success", "successful"
        !failed
      when "failure"
        failed
      when "change"
        hash["changed"]?.try(&.as_bool?) || false
      when "skip"
        hash["skipped"]?.try(&.as_bool?) || false
      else
        hash[test_name]?.try(&.as_bool?) || false
      end
    end

    # The operand of an `is defined`-family test when it is a plain variable
    # reference whose NAME the test asks about. A literal or call carries a
    # VALUE; nil lets those fall through to engine delegation (`'a' is
    # defined` is True; issue #2928).
    # The top-level `X is [not] <test_name>` split (with optional `()`),
    # paren/quote-depth aware so a nested test inside an operand is skipped.
    private def self.top_level_type_test(condition : String, test_name : String) : {String, Bool}?
      idx = top_level_operator_index(condition, " is ")
      return nil unless idx
      rest = condition[(idx + 4)..].strip
      negate = false
      if rest.starts_with?("not ")
        negate = true
        rest = rest[4..].strip
      end
      return nil unless rest == test_name || rest == "#{test_name}()"
      operand = condition[0, idx].strip
      # `-n` is an expression, not a variable of that name: the engine's.
      return nil if operand.matches?(/\A[-+]\s*[^\d.\s]/)
      {operand, negate}
    end

    # A type test (`X is string`) consumes an undefined/missing reference just
    # like a bare truthiness check, so an out-of-range subscript (`l[9] is not
    # string`) or a missing plain reference must fail the condition under
    # strict when:/assert: rather than answer from the lenient nil lookup.
    private def self.validate_type_test_operand(var_name : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : Nil
      return unless raise_undefined
      return if var_name.empty? || var_name.includes?("|") || var_name.includes?("(")
      return if literal_operand?(var_name)
      return unless var_name.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[[^\[\]]*\])*\z/)
      evaluate_value(var_name, vars, true)
    end

    private def self.defined_test_operand(condition : String, suffix : String, positive : Bool) : Tuple(String, Bool)?
      return nil unless condition.includes?(suffix)
      # Only a TOP-LEVEL test owns the condition: `num is not undefined`
      # nested inside a larger operand (`... if num is not undefined ...`)
      # must not shadow the outer expression's own test.
      idx = top_level_operator_index(condition, " is ")
      return nil unless idx
      return nil unless condition[idx..].strip == suffix.strip
      operand = condition[0, idx].strip
      return nil if operand.includes?("(") || literal_operand?(operand)
      # A unary sign on a variable (`-n is not undefined`) is an expression
      # operand, not a variable literally named "-n": let the engine test
      # evaluate it.
      if operand.size > 1 && (operand[0] == '-' || operand[0] == '+') &&
         !operand[1].ascii_number? && operand[1] != '.'
        return nil
      end
      {operand, positive}
    end

    # Whether *expr* is a LITERAL (string/number/bool/none/list/dict):
    # ansible hands its VALUE to the `is` test (`1.5 is float` is True), so
    # treating the text as a variable name found nothing (issue #2928).
    private def self.literal_operand?(expr : String) : Bool
      text = expr.strip
      return true if quoted_string_literal(text)
      return true if text.matches?(/\A[+-]?(?:\d[\d_]*(?:\.\d[\d_]*)?|\.\d[\d_]+)(?:[eE][+-]?\d+)?\z/)
      return true if text.matches?(/\A[+-]?0[xXoObB][0-9a-fA-F_]+\z/)
      return true if {"true", "false", "none", "True", "False", "None"}.includes?(text)
      container_literal?(text)
    end

    # Whether one bracket pair encloses the whole of *text*: `[1] + [2]`
    # starts/ends with brackets too, but `is` binds tighter than `+`.
    private def self.container_literal?(text : String) : Bool
      return false unless (text.starts_with?('[') && text.ends_with?(']')) ||
                          (text.starts_with?('{') && text.ends_with?('}'))
      depth = 0
      quote : Char? = nil
      text.each_char_with_index do |char, index|
        if open_quote = quote
          quote = nil if char == open_quote && !escaped_quote_at?(text, index)
        elsif char == '"' || char == '\''
          quote = char
        elsif char == '[' || char == '{'
          depth += 1
        elsif char == ']' || char == '}'
          depth -= 1
          return index == text.size - 1 if depth == 0
        end
      end
      false
    end

    # Whether a test's operand is other than a variable reference (filter
    # chain, call, literal, parenthesized) and must be EVALUATED first.
    private def self.expression_operand?(expr : String) : Bool
      expr.includes?("|") || expr.matches?(REGEX_BARE_CALL) ||
        literal_operand?(expr) ||
        (expr.starts_with?('(') && expr.ends_with?(')'))
    end

    # The value of *expr* as a structured JSON::Any (never a rendered
    # string), so that a filter chain whose result is a mapping reaches
    # the test as the mapping itself. nil for an undefined operand or an
    # expression the engine cannot render, which every caller treats as
    # "no value".
    # Evaluates a structured-expression probe while keeping the two error
    # channels apart: a filter/test plugin error is a real task failure in
    # Ansible and must propagate, while any other evaluation failure means
    # "no structured answer" (nil) so the caller falls back to its older
    # path. The bare rescue below is that deliberate lenient fallback.
    private def self.structured_value_or_nil(& : -> JSON::Any?) : JSON::Any?
      yield
    rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
      raise e
    rescue
      nil
    end

    private def self.structured_operand_value(vars : Hash(String, JSON::Any), expr : String) : JSON::Any?
      structured_value_or_nil do
        VariableSubstitutor::JinjaRenderer.new(vars, true).evaluate_value!(expr)
      end
    end

    # The name a dotted/indexed reference STARTS from - `SYS_AUTH` for
    # `SYS_AUTH.groups`, `hostvars` for `hostvars[host]['x']`. nil when
    # the reference does not start with a bare name at all.
    private def self.base_variable_name(var_name : String) : String?
      var_name[/\A[^.\[]+/]?
    end

    # Whether *var_name* (bare or dotted/indexed) resolves to a real value.
    # `vars.has_key?` is always false for a dotted path. A reference is only
    # defined if its base is: a value bottoming out at an unset name is
    # undefined (issue #2394). The probe renders the value, and the reads
    # deprecate at the VALUE's own declaration (issue #2162).
    private def self.defined?(vars : Hash(String, JSON::Any), var_name : String) : Bool
      # A dotted access is defined only if its base is: ansible defers onto
      # the base's value, so a base bottoming out at an unset name answers
      # undefined (issue #2394). Without this, the lenient render below would
      # still find the member.
      if (base = base_variable_name(var_name)) && base != var_name && !defined?(vars, base)
        return false
      end

      resolved =
        if var_name.includes?(".") || var_name.includes?("[")
          VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(var_name)
        else
          vars[var_name]?
        end
      return false unless resolved

      # A variable whose stored `{{ }}` value bottoms out at an unset name is
      # undefined (same distinction as JinjaRenderer.convert_var's krikri-jinja
      # side - fixed in each evaluator separately). The probe renders the
      # value; those reads deprecate at the value's own declaration (2162).
      if (raw = resolved.raw).is_a?(String) &&
         !VarSubstitutor.unsafe_root?(vars, var_name) &&
         !VarSubstitutor.verbatim_var?(vars, var_name, raw) &&
         VarSubstitutor.with_value_declaration_origin(
           VarSubstitutor.host_from_vars(vars), var_name, resolved) do
           VarSubstitutor.new(vars: vars).unresolvable_template?(raw)
         end
        return false
      end

      true
    end

    # An `is defined` test over a FILTER CHAIN asks about the chain's
    # RESULT: a resolving chain is defined; an undefined head or `first` of
    # an empty list is undefined WITHOUT erroring, even under strict
    # `when:` (issue #730) - an `is defined` guard is lenient by definition.
    private def self.defined_operand?(vars : Hash(String, JSON::Any), operand : String) : Bool
      unless operand.includes?("|")
        if operand.includes?(':') && operand.includes?('[')
          begin
            return !VariableSubstitutor::JinjaRenderer.evaluate_structured(operand, vars).nil?
          rescue e : KrikriJinja::TemplateError
            raise Krikri.slice_render_error(e) if Krikri.slice_template_error?(e)
            # fall back to the hand-rolled lookup for shapes the engine declines
          rescue
            # fall back to the hand-rolled lookup for shapes the engine declines
          end
        end
        return defined?(vars, operand)
      end
      # A bare query()/q() operand (no filter chain) is a LIST in
      # ansible - defined even when its element is undefined
      # (`query('env', 'X', default=undef()) is defined` answers True,
      # live-verified vs 2.21.6, issue #3463) - so the lenient render's
      # "[]" collapse of a pure "undefined" result must read as defined
      # here, not as the undefined sentinel #defined?'s probe gives a
      # bare lookup() operand. Provenance alone cannot be read off the
      # rendered text, so this is keyed on the call shape.
      if operand.strip.matches?(/\A(?:query|q)\s*\(/)
        begin
          VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(operand)
          return true
        rescue
          return false
        end
      end
      begin
        # The krikri-jinja raw-value path answers definedness directly (nil =
        # bottoms out at an unset name; a defined null IS defined).
        !VariableSubstitutor::JinjaRenderer.evaluate_structured(operand, vars).nil?
      rescue
        # Engine could not evaluate the chain - fall back to the lenient
        # render and read its "undefined" sentinel.
        begin
          rendered = VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(operand)
          rendered != "undefined" && !rendered.empty?
        rescue
          false
        end
      end
    end

    # `is defined` is lenient only about an undefined that PROPAGATES to
    # the tested value. One CONSUMED as a subscript key/index fails the task
    # first. Only strict (task-level when:/assert:) callers raise; lenient
    # changed_when:/until: keep skipping.
    private def self.raise_consumed_undefined!(operand : String, vars : Hash(String, JSON::Any), resolved : Bool) : Nil
      return if resolved
      if failure = Krikri.consumed_undefined_failure(operand, vars)
        raise UndefinedVariableError.new(failure.message, failure.blamed_name)
      end
    end

    # Re-render *value* if still a `{{ }}` String - recursive re-templating
    # delegate to the shared VariableSubstitutor::Rerender.
    private def self.rerender_if_templated(vars : Hash(String, JSON::Any), value : JSON::Any?, source_expr : String? = nil) : JSON::Any?
      VariableSubstitutor::Rerender.if_templated(vars, value, source_expr)
    end

    private def self.render_raw_template_string(vars : Hash(String, JSON::Any), raw : String, source_expr : String? = nil) : String
      VariableSubstitutor::Rerender.render_raw(vars, raw, source_expr)
    end

    # Container variant: render an Array/Hash's unrendered Jinja leaves
    # recursively. Deliberately LENIENT (defer_unresolved): an untouched leaf
    # bottoming out at an unset name stays raw rather than failing.
    private def self.rerender_container_templated(vars : Hash(String, JSON::Any), value : JSON::Any, raise_undefined : Bool, source_expr : String? = nil) : JSON::Any
      return value if VarSubstitutor.unsafe_root?(vars, source_expr) ||
                      VariableSubstitutor::HostvarsContext.origin_unsafe?(vars, source_expr)
      begin
        VariableSubstitutor::JinjaRenderer.rerender_nested_templates(
          value, VarSubstitutor.new(vars: vars), defer_unresolved: true)
      rescue e : Exception
        raise e if raise_undefined
        value
      end
    end

    # Under task-level when:/assert: (raise_undefined), a value still
    # holding unrendered Jinja renders STRICTLY - ansible raises on the
    # innermost missing name. Other callers keep the lenient render.
    private def self.strict_probe_templated_value(vars : Hash(String, JSON::Any), value : JSON::Any?, raise_undefined : Bool, source_expr : String? = nil) : Nil
      return unless raise_undefined
      return unless (raw = value.try(&.raw)).is_a?(String) &&
                    (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
      return if VarSubstitutor.unsafe_root?(vars, source_expr)
      return if VarSubstitutor.verbatim_value?(vars, source_expr, raw)
      Krikri::VarSubstitutor.new(vars: vars).strict_render(raw)
      nil
    end

    # The operand plus whether its value came from an ansible datatagged
    # variable (issue #3863). The hand-rolled subset/superset path resolves
    # JSON directly, so it needs the same provenance rule as the engine.
    private def self.resolve_test_operand_with_tag(expr : String, vars : Hash(String, JSON::Any)) : {JSON::Any?, Bool}
      value = resolve_test_operand(expr, vars)
      {value, test_operand_tagged?(expr, vars, value)}
    end

    private def self.test_operand_tagged?(expr : String, vars : Hash(String, JSON::Any),
                                          value : JSON::Any?) : Bool
      return false unless value
      stripped = expr.strip
      return false if quoted_string_literal(stripped)
      return false if stripped.includes?("|")
      root = stripped.match(/\A([A-Za-z_][A-Za-z0-9_]*)/).try(&.[1])
      return false unless root
      return false if Krikri::JINJA_LITERAL_BAREWORDS.includes?(root)
      container = value.raw.is_a?(Array) || value.raw.is_a?(Hash)
      VariableSubstitutor::JinjaVarResolver.yaml_tagged_name?(
        VarSubstitutor.host_from_vars(vars), root, container)
    end

    # Resolves a bare/dotted reference and checks its real JSON type for
    # `is mapping`/`is sequence`: a raw unrendered-Jinja value must render
    # first or it reads as String and always fails both tests.
    private def self.resolve_test_operand(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      expr = expr.strip
      if content = quoted_string_literal(expr)
        return JSON::Any.new(decode_jinja_escapes(content))
      end

      # A literal operand - a number, bool, None or a container - reaches
      # the test as its VALUE (issue #3862): the engine evaluates it, so
      # `5 is subset([1])` hands the test the int 5 and fails Python's own
      # set() TypeError, instead of the text being read as a variable name
      # that resolves to nothing and coerces to the empty collection.
      if literal_operand?(expr)
        return structured_operand_value(vars, expr)
      end

      if expr.includes?("|")
        rendered = VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(expr)
        return Krikri.parse_json_or_python_literal(rendered)
      end

      value = if expr.includes?(".") || expr.includes?("[")
                VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(expr)
              else
                vars[expr]?
              end
      rerender_if_templated(vars, value, expr)
    end

    # #resolve_test_operand with real's undefined-operand semantics for the
    # subset/superset/contains family (issue #3862): real evaluates a test's
    # operand before the test runs, so a bare-name operand no var resolves
    # fails the condition with the undefined wording - not the empty-
    # collection verdict a nil lookup's coercion produces here. The tested
    # value (the left operand) is checked first, as real's `set(a) <= set(b)`
    # evaluates a before b.
    private def self.resolve_test_operand_or_undefined(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      resolve_test_operand_or_undefined_with_tag(expr, vars)[0]
    end

    private def self.resolve_test_operand_or_undefined_with_tag(expr : String, vars : Hash(String, JSON::Any)) : {JSON::Any?, Bool}
      expr = expr.strip
      if !literal_operand?(expr) && expr.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) && !defined?(vars, expr)
        raise UndefinedVariableError.new("'#{expr}' is undefined", expr)
      end
      resolve_test_operand_with_tag(expr, vars)
    end

    # 'is exists'/'is file'/'is directory'/'is link'/'is link_exists' -
    # `path` resolves via #resolve_test_operand (same filter-chain/
    # dotted/variable handling every other test here uses).
    private def self.matches_path_test?(vars : Hash(String, JSON::Any), var_expr : String, test_name : String) : Bool
      path = resolve_test_operand(var_expr, vars).try(&.as_s?)
      return false unless path

      case test_name
      when "is_dir"
        Dir.exists?(path)
      when "is_file"
        File.file?(path)
      when "is_link"
        File.symlink?(path)
      when "exists"
        File.exists?(path)
      when "file"
        File.file?(path)
      when "directory"
        Dir.exists?(path)
      when "link"
        File.symlink?(path)
      else # "link_exists" - real os.path.lexists: true even for a broken symlink, unlike "exists" above
        !!File.info?(path, follow_symlinks: false)
      end
    end

    private def self.mount_point?(vars : Hash(String, JSON::Any), var_expr : String) : Bool
      path = resolve_test_operand(var_expr, vars).try(&.as_s?)
      return false unless path
      KrikriJinjaFilters.mountpoint?(path)
    end

    private def self.matches_vault_test?(vars : Hash(String, JSON::Any), var_expr : String, test_name : String) : Bool
      value = resolve_test_operand(var_expr, vars).try(&.as_s?)
      return false unless value

      if test_name == "vaulted_file"
        begin
          return Vault.encrypted?(File.read(value))
        rescue ex : IO::Error
          # Real's vaulted_file re-raises any open() OSError as its own
          # failure, so a missing path, directory or unreadable file fails
          # the task instead of reading as "not vaulted" (issues #2873, #3665).
          raise TestPluginError.new(
            PluginFailure.message("test", "ansible.builtin.vaulted_file",
              "Cannot test if the file '#{value}' is a vault: " \
              "#{vaulted_file_os_error(value, ex)}"))
        end
      end
      Vault.encrypted?(value)
    end

    # Python's OSError text from opening the path as bytes, e.g.
    # "[Errno 21] Is a directory: b'/tmp'".
    private def self.vaulted_file_os_error(path : String, ex : IO::Error) : String
      errno = ex.os_error
      return ex.message.to_s unless errno.is_a?(Errno)
      "[Errno #{errno.value}] #{errno.message}: b#{ResultDisplay.python_repr_string(path)}"
    end

    private def self.matches_urn?(vars : Hash(String, JSON::Any), var_expr : String) : Bool
      value = resolve_test_operand(var_expr, vars)
      return false unless value
      KrikriJinjaFilters.uri_test("urn", value, nil)
    end

    # ansible's async/connection result tests (plugins/test/core.py): the
    # operand must be a mapping (else "The '<name>' test expects a
    # dictionary"), `timedout` needs a truthy nested `period` (a truthy
    # non-mapping crashes with Python's missing-`get` error), and
    # started/finished warn on a non-async result and answer True when their
    # key is absent. "reachable" is `not unreachable(result)`.
    private def self.async_result_test?(vars : Hash(String, JSON::Any), var_name : String, test_name : String) : Bool
      result =
        if expression_operand?(var_name)
          structured_operand_value(vars, var_name)
        elsif var_name.includes?(".") || var_name.includes?("[")
          VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(var_name)
        else
          vars[var_name]?
        end
      return false unless result
      hash = result.as_h?
      unless hash
        detail_name = test_name == "reachable" ? "unreachable" : test_name
        text = PluginFailure.message("test", "ansible.builtin.#{test_name}",
          "The '#{detail_name}' test expects a dictionary")
        raise TestPluginError.new(text, nil)
      end
      case test_name
      when "reachable"
        !async_result_test?(vars, var_name, "unreachable")
      when "timedout"
        timedout = hash["timedout"]?
        return false unless timedout && KrikriJinjaFilters.py_truthy(timedout)
        period_holder = timedout.as_h?
        unless period_holder
          text = PluginFailure.message("test", "ansible.builtin.timedout",
            "'#{KrikriJinjaFilters.py_type_name(timedout)}' object has no attribute 'get'")
          raise TestPluginError.new(text, nil)
        end
        (period = period_holder["period"]?) ? KrikriJinjaFilters.py_truthy(period) : false
      when "started", "finished"
        if flag = hash[test_name]?
          KrikriJinjaFilters.py_truthy(flag)
        else
          ResultDisplay.emit_display_warning(
            "The '#{test_name}' test expects an async task, but a non-async task was tested")
          true
        end
      else
        (flag = hash["unreachable"]?) ? KrikriJinjaFilters.py_truthy(flag) : false
      end
    end

    # Compile-time-invalid name check for the strict-undefined PROBE: true
    # when a name is unresolvable. Ansible compiles the whole template first,
    # so the probe declines and the Syntax-error wording surfaces unchanged.
    def self.compile_time_name_error?(condition : String, vars : Hash(String, JSON::Any)) : Bool
      validate_compile_time_names(condition, vars)
      false
    rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
      message = ex.message.to_s
      raise ex if message.starts_with?("The filter plugin '") || message.starts_with?("The test plugin '")
      true
    end

    # Whether ansible can compile *condition* at all (unresolvable name or
    # Jinja-rejected text): either fails before any variable resolves, so no
    # fact-read deprecation prints (issue #2936). Delimiter-wrapped clauses are
    # left alone (real templates them first). Decides warnings only.
    def self.uncompilable_clause?(condition : String, vars : Hash(String, JSON::Any)) : Bool
      return true if compile_time_name_error?(condition, vars)
      stripped = condition.strip
      return false if stripped.empty? || (stripped.starts_with?("{{") && stripped.ends_with?("}}"))
      KrikriJinja.parse_expression(stripped)
      false
    rescue KrikriJinja::TemplateError
      true
    end

    # Raise for an unresolvable filter/test NAME in *expression* - Jinja
    # resolves every name while compiling, so it fails even in an unevaluated
    # clause. Shared by the probe and the `{{ }}`-span gate; the caller wraps
    # the wording exactly like any other compile-time name failure.
    def self.validate_compile_time_names(expression : String, vars : Hash(String, JSON::Any)) : Nil
      if chained_is_test?(expression)
        raise VariableSubstitutor::UnknownTestError.new("You cannot chain multiple tests with is")
      end
      validate_filter_names(expression, vars)
      validate_test_names(expression, vars)
    end

    # Whether *expr* chains two `is` tests with no operator between them
    # (`'x' is string is defined`), which Jinja rejects. Quote/bracket aware.
    def self.chained_is_test?(expr : String) : Bool
      masked = mask_for_chained_is(expr)
      masked.matches?(/(?:^|[^A-Za-z0-9_])is\s+(?:not\s+)?[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*\s+is(?![A-Za-z0-9_])/)
    end

    private def self.mask_for_chained_is(expr : String) : String
      String.build do |io|
        depth = 0
        quote : Char? = nil
        escaped = false
        expr.each_char do |char|
          if q = quote
            if escaped
              escaped = false
            elsif char == '\\'
              escaped = true
            elsif char == q
              quote = nil
            end
            io << ' '
          elsif char == '\'' || char == '"'
            quote = char
            io << ' '
          elsif char == '(' || char == '[' || char == '{'
            depth += 1
            io << ' '
          elsif char == ')' || char == ']' || char == '}'
            depth -= 1 if depth > 0
            io << ' '
          else
            io << (depth > 0 ? ' ' : char)
          end
        end
      end
    end

    # The engine AST for *condition* when it can contain an inline
    # conditional expression, nil otherwise (no `if` token, or the engine
    # parser refuses the text and the legacy text scanner must keep deciding).
    private def self.conditional_expression_ast(condition : String) : KrikriJinja::Nodes::ExprNode?
      return nil unless condition.matches?(/\bif\b/)
      KrikriJinja.parse_expression(condition, KrikriJinja::LexerOptions.new(verbatim_expression_strings: true))
    rescue KrikriJinja::TemplateError
      nil
    end

    # Quote-aware compile-time scan for `| filtername` (see #evaluate_measured).
    # Runs over BYTES: every key byte is ASCII and UTF-8 continuation bytes are
    # >= 0x80, so no char/byte-index juggling is needed. Conditions carrying
    # an inline conditional take the AST path instead, so soft-frame names
    # stay deferred.
    private def self.validate_filter_names(condition : String, vars : Hash(String, JSON::Any)) : Nil
      return unless condition.includes?("|")

      if ast = conditional_expression_ast(condition)
        validate_filter_names_from_ast(ast, vars)
        return
      end

      bytes = condition.to_slice
      in_quote : UInt8? = nil
      i = 0
      while i < bytes.size
        byte = bytes[i]
        if quote = in_quote
          if byte == '\\'.ord
            i += 2
            next
          end
          in_quote = nil if byte == quote
        elsif byte == '\''.ord || byte == '"'.ord
          in_quote = byte
        elsif byte == '|'.ord
          if matched = filter_name_at(bytes, i + 1)
            name, after = matched
            # Ansible's loader imports the owning collection's whole filter package
            # before finding (or failing to find) the name, so deprecated-import lines
            # print even when the clause then fails (issue #2371).
            PythonFilterRunner.emit_collection_filter_import_deprecations([name])
            unless VariableSubstitutor::FilterEngine.known_filter_name?(name) ||
                   VariableSubstitutor::JinjaRenderer.known_filter?(name) ||
                   UnknownFilter.ensure_shared_python_filter(name, vars)
              UnknownFilter.raise_error(name)
            end
            # Resume ON the byte after the name, not past it: a following `|`
            # (`x|join|search(...)`) must not be swallowed by the loop increment, or
            # later links escape validation (issue #867). Jinja compiles the whole
            # chain and rejects every name in it.
            i = after - 1
          end
        end
        i += 1
      end
    end

    # Reads the filter name at *start* (just past `|`): optional whitespace,
    # then a possibly FQCN-dotted identifier. Normalized through the SAME
    # prefix rules FilterEngine#apply dispatches under, so pre-pass and
    # dispatch never disagree (an unknown dotted name errors whole, as
    # Ansible names it). Returns {name, index-past-name} or nil.
    private def self.filter_name_at(bytes : Bytes, start : Int32) : {String, Int32}?
      i = start
      while i < bytes.size && (bytes[i] == 32 || bytes[i] == 9)
        i += 1
      end
      return nil if i >= bytes.size

      first = bytes[i]
      is_letter = (first >= 65 && first <= 90) || (first >= 97 && first <= 122) || first == 95
      return nil unless is_letter

      j = i + 1
      last_dot = -1
      while j < bytes.size
        b = bytes[j]
        is_word = (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
        if !is_word && b == 46 && j > i && bytes[j - 1] != 46
          # a dot between identifiers - remember it and let the loop
          # require a letter/underscore next (checked by the trailing
          # validation below)
          last_dot = j
          j += 1
          next
        end
        break unless is_word
        j += 1
      end

      # a trailing dot (`.foo | `) is not part of the name
      name_end = (last_dot + 1 == j) ? last_dot : j
      return nil if name_end <= i

      normalize_filter_fqcn(String.new(bytes[i, name_end - i]), j)
    end

    # AST twin of the filter name validation: emits every collection import
    # deprecation (Jinja compiles the whole expression) but checks only the
    # names outside a soft frame.
    private def self.validate_filter_names_from_ast(expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : Nil
      PythonFilterRunner.collect_expression_filter_calls(expr).each do |(raw_name, _line)|
        PythonFilterRunner.emit_collection_filter_import_deprecations([normalize_filter_name(raw_name)])
      end
      PythonFilterRunner.collect_compile_time_expression_filter_calls(expr).each do |(raw_name, _line)|
        name = normalize_filter_name(raw_name)
        unless VariableSubstitutor::FilterEngine.known_filter_name?(name) ||
               VariableSubstitutor::JinjaRenderer.known_filter?(name) ||
               UnknownFilter.ensure_shared_python_filter(name, vars)
          UnknownFilter.raise_error(name)
        end
      end
    end

    # Mirrors FilterEngine#apply's FQCN-prefix rules: bare name when the
    # dotted spelling dispatches under it, full dotted name otherwise (errors
    # name the complete FQCN). No ansible.utils entry (issue #335): bare
    # `ipaddr` etc. are not core filters. ansible.netcommon spellings stay
    # unknown whole for the pinned release (issues #2064, #2499).
    private def self.normalize_filter_fqcn(name : String, after : Int32) : {String, Int32}?
      {normalize_filter_name(name), after}
    end

    private def self.normalize_filter_name(name : String) : String
      return name unless name.includes?(".")

      if bare = name.lchop?("ansible.builtin.")
        return bare
      end
      if bare = name.lchop?("community.general.")
        return bare if VariableSubstitutor::FilterEngine::KNOWN_FILTER_NAMES.includes?(bare)
      end
      name
    end

    # Quote-aware walk for every `is [not] <name>` use - the test-side twin
    # of validate_filter_names. Each name (dotted FQCN allowed, `ansible.
    # builtin.` stripped) is checked against the engine's test library, plus
    # controller-loaded test_plugins/*.py tests; unknown raises UnknownTestError
    # at COMPILE time, before short-circuiting can hide it. Conditions with
    # an inline conditional take the soft-frame-aware AST path instead. A
    # bare `is` with no following identifier is left to the runtime paths.
    private def self.validate_test_names(condition : String, vars : Hash(String, JSON::Any)) : Nil
      if ast = conditional_expression_ast(condition)
        validate_test_names_from_ast(ast, vars)
        return
      end

      bytes = condition.to_slice
      in_quote : UInt8? = nil
      i = 0
      while i < bytes.size
        byte = bytes[i]
        if quote = in_quote
          if byte == '\\'.ord
            i += 2
            next
          end
          in_quote = nil if byte == quote
        elsif byte == '\''.ord || byte == '"'.ord
          in_quote = byte
        elsif byte == 'i'.ord && (matched = test_name_at(bytes, i))
          name, after = matched
          unless VariableSubstitutor::JinjaRenderer.known_test?(name) ||
                 KrikriJinjaFilters.ensure_shared_python_test(name, vars)
            raise VariableSubstitutor::UnknownTestError.new("No test named '#{name}'.", name)
          end
          i = after
        end
        i += 1
      end
    end

    # AST twin of the test name validation: only tests outside a soft frame
    # (an inline conditional's subtree is runtime-resolved).
    private def self.validate_test_names_from_ast(expr : KrikriJinja::Nodes::ExprNode, vars : Hash(String, JSON::Any)) : Nil
      PythonFilterRunner.collect_compile_time_expression_test_calls(expr).each do |raw_name|
        name = raw_name.lchop?("ansible.builtin.") || raw_name
        unless VariableSubstitutor::JinjaRenderer.known_test?(name) ||
               KrikriJinjaFilters.ensure_shared_python_test(name, vars)
          raise VariableSubstitutor::UnknownTestError.new("No test named '#{name}'.", name)
        end
      end
    end

    # If the bytes at *start* are a standalone `is` (word-delimited), read
    # the optional `not` and test name; nil when there is no `is`-test here.
    private def self.test_name_at(bytes : Bytes, start : Int32) : {String, Int32}?
      # word-delimited: the byte before must not be an identifier char
      # ("this"/"issue" contain "is"; neither is a test use)
      return nil if start > 0 && word_byte?(bytes[start - 1])
      return nil unless start + 2 <= bytes.size && bytes[start] == 'i'.ord && bytes[start + 1] == 's'.ord
      after_is = start + 2
      return nil if after_is < bytes.size && (word_byte?(bytes[after_is]) || bytes[after_is] == '.'.ord)

      j = after_is
      while j < bytes.size && (bytes[j] == 32 || bytes[j] == 9)
        j += 1
      end

      # optional negation - `is not list`
      if j + 4 <= bytes.size && bytes[j, 4] == "not ".to_slice
        j += 3
        while j < bytes.size && (bytes[j] == 32 || bytes[j] == 9)
          j += 1
        end
      end
      return nil if j >= bytes.size

      first = bytes[j]
      is_letter = (first >= 65 && first <= 90) || (first >= 97 && first <= 122) || first == 95
      return nil unless is_letter

      k = j + 1
      last_dot = -1
      while k < bytes.size
        b = bytes[k]
        if !word_byte?(b) && b == 46 && k > j && bytes[k - 1] != 46
          last_dot = k
          k += 1
          next
        end
        break unless word_byte?(b)
        k += 1
      end

      # a trailing dot is not part of the name
      name_end = (last_dot + 1 == k) ? last_dot : k
      return nil if name_end <= j

      name = String.new(bytes[j, name_end - j])
      if bare = name.lchop?("ansible.builtin.")
        name = bare
      end
      {name, k}
    end

    private def self.word_byte?(b : UInt8) : Bool
      (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
    end

    # Quote-aware whitespace normalization (see #evaluate): inter-token
    # runs collapse to one space; quoted interiors are preserved byte-for-byte.
    private def self.normalize_condition_whitespace(condition : String) : String
      # Python's `\s` matches all Unicode whitespace, not just ASCII: an
      # inter-token NBSP (U+00A0) lexes fine in real ansible but the ASCII-only
      # guard left it in place and downstream " in " splits never fired. Only
      # inter-token spots are widened (the loop is quote-aware).
      needs_normalize = condition.includes?('\n') || condition.includes?('\t') ||
                        condition.includes?("  ") ||
                        condition.each_char.any? { |char| !char.ascii_whitespace? && char.whitespace? }
      return condition unless needs_normalize

      String.build do |buf|
        in_quote = false
        quote_char = ' '
        escaped = false
        pending_space = false
        condition.each_char do |ch_blk|
          if in_quote
            buf << ch_blk
            if escaped
              escaped = false
            elsif ch_blk == '\\'
              escaped = true
            elsif ch_blk == quote_char
              in_quote = false
            end
            next
          end
          if ch_blk == '"' || ch_blk == '\''
            buf << ' ' if pending_space
            pending_space = false
            in_quote = true
            quote_char = ch_blk
            buf << ch_blk
          elsif ch_blk.whitespace?
            pending_space = true
          else
            buf << ' ' if pending_space
            pending_space = false
            buf << ch_blk
          end
        end
      end
    end

    # Insert spaces around juxtaposed `or`/`and` tokens (`)or(`, `or(`) so
    # the literal " or "/" and " splits fire. Never inside quotes, never
    # next to a word character (identifier interior: `morph`, `approved`).
    # Idempotent - evaluate_measured recurses through this path.
    private def self.normalize_boolean_operator_spacing(condition : String) : String
      return condition unless condition.includes?("or") || condition.includes?("and")

      chars = condition.chars
      String.build do |buf|
        in_quote = false
        quote_char = ' '
        escaped = false
        # Last byte emitted into buf; a space that belongs to the input
        # and one that was inserted here leave the same state, so this
        # doubles as "no duplicate space" tracking.
        last_char = ' '
        i = 0
        while i < chars.size
          ch = chars[i]
          if in_quote
            buf << ch
            if escaped
              escaped = false
            elsif ch == '\\'
              escaped = true
            elsif ch == quote_char
              in_quote = false
            end
            last_char = ch
            i += 1
            next
          end

          if ch == '"' || ch == '\''
            in_quote = true
            quote_char = ch
            escaped = false
            buf << ch
            last_char = ch
            i += 1
            next
          end

          keyword_size = 0
          keyword = ""
          if i + 2 <= chars.size && chars[i] == 'o' && chars[i + 1] == 'r'
            keyword = "or"
            keyword_size = 2
          elsif i + 3 <= chars.size && chars[i] == 'a' && chars[i + 1] == 'n' && chars[i + 2] == 'd'
            keyword = "and"
            keyword_size = 3
          end

          if keyword_size > 0
            end_idx = i + keyword_size
            left_ok = i > 0 && !boolean_word_char?(chars[i - 1])
            right_ok = end_idx == chars.size ||
                       !boolean_word_char?(chars[end_idx])
            if left_ok && right_ok
              if i > 0 && !chars[i - 1].whitespace? && last_char != ' '
                buf << ' '
              end
              buf << keyword
              next_char = end_idx < chars.size ? chars[end_idx] : nil
              if next_char && !next_char.whitespace? && next_char != ')' && next_char != '='
                buf << ' '
                last_char = ' '
              else
                last_char = keyword[-1]
              end
              i = end_idx
              next
            end
          end

          buf << ch
          last_char = ch
          i += 1
        end
      end
    end

    private def self.boolean_word_char?(ch : Char) : Bool
      ch.ascii_alphanumeric? || ch == '_'
    end

    # Insert whitespace around a whitespace-free `in`/`not in` token
    # (`'present'in x`): Jinja lexes `in` as a keyword, but the literal-split
    # routers below need the padded spelling. Never inside quotes, never after
    # a word character (identifier interior), and a `not` glued to its `in` is
    # the identifier `notin`. Idempotent (recursive re-entry).
    private def self.normalize_in_operator_spacing(condition : String) : String
      return condition unless condition.matches?(/\bin\b/)

      chars = condition.chars
      String.build do |buf|
        in_quote = false
        quote_char = ' '
        escaped = false
        # Last byte emitted into buf; a space that belongs to the input
        # and one that was inserted here leave the same state, so this
        # doubles as "no duplicate space" tracking.
        last_char = ' '
        i = 0
        while i < chars.size
          ch = chars[i]
          if in_quote
            buf << ch
            if escaped
              escaped = false
            elsif ch == '\\'
              escaped = true
            elsif ch == quote_char
              in_quote = false
            end
            last_char = ch
            i += 1
            next
          end

          if ch == '"' || ch == '\''
            in_quote = true
            quote_char = ch
            escaped = false
            buf << ch
            last_char = ch
            i += 1
            next
          end

          if i + 3 <= chars.size && chars[i] == 'n' && chars[i + 1] == 'o' && chars[i + 2] == 't' &&
             (i == 0 || !boolean_word_char?(chars[i - 1]))
            j = i + 3
            while j < chars.size && chars[j].ascii_whitespace?
              j += 1
            end
            if j > i + 3 && j + 2 <= chars.size && chars[j] == 'i' && chars[j + 1] == 'n' &&
               (j + 2 == chars.size || !boolean_word_char?(chars[j + 2]))
              if last_char != ' '
                buf << ' '
              end
              buf << "not in"
              next_idx = j + 2
              if next_idx < chars.size && !chars[next_idx].ascii_whitespace?
                buf << ' '
                last_char = ' '
              else
                last_char = 'n'
              end
              i = next_idx
              next
            end
          elsif i + 2 <= chars.size && chars[i] == 'i' && chars[i + 1] == 'n' &&
                (i == 0 || !boolean_word_char?(chars[i - 1])) &&
                (i + 2 == chars.size || !boolean_word_char?(chars[i + 2]))
            if last_char != ' '
              buf << ' '
            end
            buf << "in"
            next_idx = i + 2
            if next_idx < chars.size && !chars[next_idx].ascii_whitespace?
              buf << ' '
              last_char = ' '
            else
              last_char = 'n'
            end
            i = next_idx
            next
          end

          buf << ch
          last_char = ch
          i += 1
        end
      end
    end

    private def self.matches_type_test?(vars : Hash(String, JSON::Any), var_name : String, test_name : String) : Bool
      # A filter-chain / parenthesized / CALL operand has no literal vars key,
      # so route it through structural evaluation (JinjaRenderer#evaluate_value!)
      # rather than the hash lookup below - a None result reaches the test as
      # JSON null, not  (issue: regex_search no-match under `is not none`).
      if expression_operand?(var_name)
        # var_name may also be a bare function-CALL expression, not a
        # filter chain - `lookup('vars', item) is not string`
        # (inmotionhosting.apache's own required-variable-type assert)
        # matched THIS type-test shortcut (checked before the generic
        # REGEX_GENERIC_IS_TEST/REGEX_BARE_CALL engine delegation
        # fallback further down, which never got a chance to run) with
        # var_name literally "lookup('vars', item)" - the plain hash/
        # dotted-path lookup below has no notion of a function call at
        # all, so `vars["lookup('vars', item)"]?` always missed:
        # undefined, so "is not string" was unconditionally true
        # regardless of what the lookup actually returned. Same
        # JinjaRenderer route the `|` filter-chain branch already uses.
        #
        # Route through JinjaRenderer#evaluate_value! (structured, not
        # render-then-parse): a filter chain whose final value is Python
        # None - regex_search with no match, as of the round-189 fix -
        # must reach the type test as JSON null, not as the empty STRING
        # the String-rendering bridge turned it into (JSON.parse("")
        # raised, the rescue substituted JSON::Any.new(""), and
        # `(x | regex_search(...)) is not none` was TRUE for a no-match,
        # failing a succeeding task - buluma.cve_2024_3094's own
        # list-form failed_when). evaluate_value! returns nil for
        # UNDEFINED (a genuinely missing variable), which falls back to
        # the old render-then-parse path below for that case.
        structured = structured_value_or_nil do
          VariableSubstitutor::JinjaRenderer.new(vars, true).evaluate_value!(var_name)
        end
        if structured
          value = structured
        else
          rendered = VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(var_name)
          value = Krikri.parse_json_or_python_literal(rendered)
        end
      else
        value = if var_name.includes?(".") || var_name.includes?("[")
                  VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(var_name)
                else
                  vars[var_name]?
                end
        value = rerender_if_templated(vars, value, var_name)
      end
      return false unless value

      case test_name
      when "true"
        value.raw.is_a?(Bool) && value.raw.as(Bool) == true
      when "false"
        value.raw.is_a?(Bool) && value.raw.as(Bool) == false
      when "falsy"
        # !truthy: null, false, 0, "", empty list/dict.
        case raw = value.raw
        when Nil     then true
        when Bool    then !raw
        when Int64   then raw == 0
        when Float64 then raw == 0.0
        when String  then raw.empty?
        when Array   then raw.empty?
        when Hash    then raw.empty?
        else              false
        end
      when "abs"
        # Ansible's path test (os.path.isabs), not a number check.
        path = value.as_s?
        raise "expected str, bytes or os.PathLike object, not #{value.raw.is_a?(Int64) ? "int" : value.raw.class.name.downcase}" unless path
        path.starts_with?("/")
      when "isnan", "nan"
        value.raw.is_a?(Float64) && value.raw.as(Float64).nan?
      when "uri", "url"
        # uri.py urlparse semantics: every parseable string (and none) answers
        # `is uri`; `is url` adds the netloc-or-file rule (issue #3108).
        KrikriJinjaFilters.uri_test(test_name, value, nil)
      when "mapping"
        value.raw.is_a?(Hash)
      when "sequence"
        value.raw.is_a?(Array) || value.raw.is_a?(String)
      when "boolean"
        value.raw.is_a?(Bool)
      when "number", "integer", "float"
        # Jinja2 `number` matches int and float; `integer`/`float` one each.
        # BIGINT_SENTINEL strings (ints too wide for Int64) test as the int.
        case test_name
        when "integer"
          value.raw.is_a?(Int64) || (value.raw.is_a?(String) && !!Krikri.bigint_digits(value.raw.as(String)))
        when "float"
          value.raw.is_a?(Float64)
        else
          value.raw.is_a?(Int64) || value.raw.is_a?(Float64) ||
            (value.raw.is_a?(String) && !!Krikri.bigint_digits(value.raw.as(String)))
        end
      when "string"
        value.raw.is_a?(String) && !Krikri.bigint_digits(value.raw.as?(String))
      when "iterable"
        value.raw.is_a?(Array) || value.raw.is_a?(Hash) || value.raw.is_a?(String)
      when "none"
        # Jinja2's `none`/`null` test: a real None, distinct from "undefined".
        value.raw.nil?
      else
        false
      end
    end

    # Uniform version-test failure framing: "The test plugin
    # 'ansible.builtin.<name>' failed: <inner>".
    private def self.version_test_fail(test_name : String, inner : String) : NoReturn
      text = PluginFailure.message("test", "ansible.builtin.#{test_name}", inner)
      _, cause = PluginFailure.split_chain(text)
      raise TestPluginError.new(text, cause)
    end

    private def self.evaluate_version_test(left_expr : String, test_name : String, positional : Array(String), kwargs : Hash(String, String), vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # Validation order (byte-pinned): unknown kwargs, binding conflicts,
      # missing version, strict/version_type exclusion, empty operands,
      # version-type map, operator map, then the comparison itself.
      if unknown = kwargs.keys.find { |k| !{"operator", "version", "strict", "version_type"}.includes?(k) }
        version_test_fail(test_name, "version_compare() got an unexpected keyword argument '#{unknown}'")
      end
      compare_to_expr = positional[0]?
      if kwargs.has_key?("version")
        version_test_fail(test_name, "version_compare() got multiple values for argument 'version'") if compare_to_expr
        compare_to_expr = kwargs["version"]
      end
      operator_expr = positional[1]?
      if kwargs.has_key?("operator")
        version_test_fail(test_name, "version_compare() got multiple values for argument 'operator'") if operator_expr
        operator_expr = kwargs["operator"]
      end
      operator_expr ||= "eq"
      # Positionals past the operator bind to strict/version_type in
      # signature order (`version('2.11', '<=', 'extra')` treats 'extra' as strict).
      strict_expr = positional[2]?
      version_type_expr = positional[3]?
      if positional.size > 4
        version_test_fail(test_name, "version_compare() takes from 2 to 5 positional arguments but #{positional.size + 1} were given")
      end
      strict_expr = kwargs["strict"] if kwargs.has_key?("strict") && !strict_expr
      version_type_expr = kwargs["version_type"] if kwargs.has_key?("version_type") && !version_type_expr
      # Missing required `version` is a Python call-binding error: it fires
      # before the body's strict/version_type conflict and empty checks.
      compare_to_raw = compare_to_expr.try(&.strip)
      if compare_to_raw.nil?
        version_test_fail(test_name, "version_compare() missing 1 required positional argument: 'version'")
      end

      resolve_arg = ->(expr : String) : JSON::Any {
        if quoted_literal?(expr)
          JSON::Any.new(unquote_literal(expr))
        elsif expr == "True" || expr == "False" || expr == "None"
          JSON::Any.new(expr == "True" ? true : (expr == "False" ? false : nil))
        elsif (literal = version_operand_literal_json(expr))
          literal
        elsif (resolved = resolve_json(expr, vars)) && (resolved.raw.is_a?(Hash) || resolved.raw.is_a?(Array))
          resolved
        else
          # evaluate_value returns a scalar/list union, not JSON::Any - re-wrap.
          case v = evaluate_value(expr, vars, raise_undefined)
          when Array(String)
            JSON::Any.new(v.map { |part| JSON::Any.new(part) })
          when Nil
            JSON::Any.new(nil)
          else
            JSON::Any.new(v)
          end
        end
      }

      strict_value = strict_expr.try { |e| resolve_arg.call(e) }
      strict_given = !strict_value.nil? && !strict_value.raw.nil?
      version_type_value = version_type_expr.try { |e| resolve_arg.call(e) }
      version_type_given = !version_type_value.nil? && !version_type_value.raw.nil?
      if strict_given && version_type_given
        version_test_fail(test_name, "Cannot specify both 'strict' and 'version_type'")
      end

      # Ansible tests each operand's own Python truthiness BEFORE to_text()
      # (`0`, `false`, `[]`, `{}`, `""` and None are all "empty"); after
      # that it goes through Python str()/to_text(), where a bool is
      # "True"/"False" and a container is its repr - compact JSON would
      # wrongly answer a branch instead.
      left_json = if literal = version_operand_literal_json(left_expr)
                    literal
                  else
                    left_value = evaluate_value(left_expr.strip, vars, raise_undefined)
                    version_operand_json(left_value, resolve_json(left_expr, vars))
                  end
      unless KrikriJinjaFilters.py_truthy(left_json)
        version_test_fail(test_name, "Input version value cannot be empty")
      end
      compare_to = resolve_arg.call(compare_to_raw)
      unless KrikriJinjaFilters.py_truthy(compare_to)
        version_test_fail(test_name, "Version parameter to compare against cannot be empty")
      end
      left = KrikriJinjaFilters.version_operand_text(left_json)
      compare_text = KrikriJinjaFilters.version_operand_text(compare_to)

      mode = "loose"
      if (strict_resolved = strict_value) && strict_given && python_truthy?(strict_resolved)
        mode = "strict"
      elsif (version_type_resolved = version_type_value) && version_type_given
        vt = KrikriJinjaFilters.version_operand_text(version_type_resolved)
        case vt
        when "loose"
          mode = "loose"
        when "strict"
          mode = "strict"
        when "semver", "semantic"
          mode = "semver"
        when "pep440"
          mode = "pep440"
        else
          version_test_fail(test_name, "Invalid version type (#{vt}). Must be one of 'loose', 'strict', 'semver', 'semantic', 'pep440'")
        end
      end

      # The operator map is validated AFTER version-type selection.
      op_map = {
        "==" => "eq", "=" => "eq", "eq" => "eq",
        "<" => "lt", "lt" => "lt",
        "<=" => "le", "le" => "le",
        ">" => "gt", "gt" => "gt",
        ">=" => "ge", "ge" => "ge",
        "!=" => "ne", "<>" => "ne", "ne" => "ne",
      }
      # The operator is always spelled inline (quoted or bare like `ge`):
      # resolve a quoted literal, never treat a bare word as a variable.
      op_text = quoted_literal?(operator_expr.strip) ? unquote_literal(operator_expr.strip) : operator_expr.strip
      op = op_map[op_text]?
      unless op
        version_test_fail(test_name, "Invalid operator type (#{op_text}). Must be one of '==', '=', 'eq', '<', 'lt', '<=', 'le', '>', 'gt', '>=', 'ge', '!=', '<>', 'ne'")
      end

      cmp = case mode
            when "strict" then VariableSubstitutor::FilterCore.strict_version_cmp(left, compare_text)
            when "semver" then VariableSubstitutor::FilterCore.semver_cmp(left, compare_text)
            when "pep440" then VariableSubstitutor::FilterCore.pep440_cmp(left, compare_text)
            else               VariableSubstitutor::FilterCore.loose_version_cmp(left, compare_text)
            end

      case op
      when "eq" then cmp == 0
      when "ne" then cmp != 0
      when "lt" then cmp < 0
      when "le" then cmp <= 0
      when "gt" then cmp > 0
      else           cmp >= 0
      end
    rescue ex : VariableSubstitutor::FilterCore::VersionCompareError
      # Everything FilterCore's comparison cores raise arrives wrapped in
      # Ansible's "Version comparison failed: ..." framing.
      version_test_fail(test_name, "Version comparison failed: #{ex.message}")
    end

    # A bare list/dict LITERAL operand's JSON value (`[1, 2]`,
    # `{'a': 1}`, `[]`, `{}`). evaluate_value only special-cases `{}` and
    # stringifies list elements, losing Python's int/bool repr; parse the
    # literal the way the engine's own literal handling does, and only
    # accept a container result (anything else falls back to the normal
    # expression evaluator).
    private def self.version_operand_literal_json(expr : String) : JSON::Any?
      text = unwrap_all_outer_parens(expr.strip)
      return nil unless (text.starts_with?('[') && text.ends_with?(']')) ||
                        (text.starts_with?('{') && text.ends_with?('}'))
      parsed = Krikri.parse_json_or_python_literal(text)
      parsed.raw.is_a?(Array) || parsed.raw.is_a?(Hash) ? parsed : nil
    end

    # The JSON-shaped value of a version-test operand: the resolved
    # structured value when it is a container (evaluate_value's scalar
    # union has no Hash case and stringifies arrays), otherwise
    # evaluate_value's own result re-wrapped.
    private def self.version_operand_json(value : String | Int64 | Float64 | Bool | Nil | Array(String), resolved : JSON::Any?) : JSON::Any
      if resolved && (resolved.raw.is_a?(Hash) || resolved.raw.is_a?(Array))
        return resolved
      end
      case value
      when Array(String)
        JSON::Any.new(value.map { |part| JSON::Any.new(part) })
      else
        JSON::Any.new(value)
      end
    end

    # Python truthiness for a resolved kwarg: `strict=""` selects
    # StrictVersion because the body is a plain `if strict:`.
    private def self.python_truthy?(value : JSON::Any) : Bool
      case raw = value.raw
      when Nil          then false
      when Bool         then raw
      when Int64, Int32 then raw != 0
      when Float64      then raw != 0.0
      when String       then !raw.empty?
      else                   true
      end
    end

    private def self.quoted_literal?(expr : String) : Bool
      (expr.starts_with?('\'') && expr.ends_with?('\'')) ||
        (expr.starts_with?('"') && expr.ends_with?('"'))
    end

    private def self.unquote_literal(expr : String) : String
      if (expr.starts_with?('\'') && expr.ends_with?('\'')) || (expr.starts_with?('"') && expr.ends_with?('"'))
        decode_jinja_escapes(expr[1..-2])
      else
        expr
      end
    end

    # Decode Jinja2/Python string-literal escapes in a quoted literal's
    # interior, matching Python's unicode-escape codec, so `'line-one\nline-two'`
    # compares against a real newline and `'\1'` against U+0001. Jinja lexes
    # expression literals with that codec, so its full escape set (numeric
    # octal, \x/\u/\U hex, \N{name}) applies and truncated/malformed forms are
    # compile-time syntax errors. Unknown escapes stay literal.
    def self.decode_jinja_escapes(text : String) : String
      return text unless text.includes?('\\')

      # Python encodes the literal with ascii/backslashreplace before decoding,
      # so non-ASCII characters become \u/\U escapes and error positions count
      # those bytes. Mirroring that step keeps both value and positions exact.
      # A decoded marker-namespace character is user data, not an engine
      # marker, so escape it for the internal wire (issue #3622).
      Krikri.escape_decoded_user_text(decode_unicode_escapes(ascii_backslashreplace(text)))
    end

    private def self.ascii_backslashreplace(text : String) : String
      String.build do |buf|
        text.each_char do |char|
          codepoint = char.ord
          if codepoint < 0x80
            buf << char
          elsif codepoint <= 0xFF
            buf << "\\x" << codepoint.to_s(16).rjust(2, '0')
          elsif codepoint <= 0xFFFF
            buf << "\\u" << codepoint.to_s(16).rjust(4, '0')
          else
            buf << "\\U" << codepoint.to_s(16).rjust(8, '0')
          end
        end
      end
    end

    private def self.decode_unicode_escapes(text : String) : String
      chars = text.chars
      String.build do |buf|
        index = 0
        while index < chars.size
          char = chars[index]
          if char != '\\' || index + 1 >= chars.size
            buf << char
            index += 1
            next
          end

          case marker = chars[index + 1]
          when '\\', '\'', '"', 'a', 'b', 'f', 'n', 'r', 't', 'v'
            buf << simple_escape(marker)
            index += 2
          when '0'..'7'
            value, next_index = octal_escape(chars, index)
            buf << value.unsafe_chr
            index = next_index
          when 'x'
            value, next_index = hex_escape(chars, index, 2, "truncated \\xXX escape")
            buf << value.unsafe_chr
            index = next_index
          when 'u'
            value, next_index = hex_escape(chars, index, 4, "truncated \\uXXXX escape")
            buf << value.unsafe_chr
            index = next_index
          when 'U'
            value, next_index = hex_escape(chars, index, 8, "truncated \\UXXXXXXXX escape")
            buf << value.unsafe_chr
            index = next_index
          when 'N'
            value, next_index = named_escape(chars, index)
            buf << value.unsafe_chr
            index = next_index
          else
            buf << '\\' << marker
            index += 2
          end
        end
      end
    end

    private def self.simple_escape(marker : Char) : Char
      case marker
      when 'a' then '\a'
      when 'b' then '\b'
      when 'f' then '\f'
      when 'n' then '\n'
      when 'r' then '\r'
      when 't' then '\t'
      when 'v' then '\v'
      else          marker
      end
    end

    # CPython reads at most three octal digits and accepts values above 0xFF
    # (\777 is U+01FF), emitting the digit value as a code point.
    private def self.octal_escape(chars : Array(Char), start : Int32) : {Int32, Int32}
      value = 0
      index = start + 1
      digits = 0
      while index < chars.size && digits < 3 && chars[index] >= '0' && chars[index] <= '7'
        value = value * 8 + (chars[index].ord - '0'.ord)
        index += 1
        digits += 1
      end
      {value, index}
    end

    private def self.hex_escape(chars : Array(Char), start : Int32, digits : Int32, reason : String) : {Int32, Int32}
      value = 0
      index = start + 2
      consumed = 0
      while consumed < digits
        raise_escape_error(start, index, reason) if index >= chars.size
        digit = hex_digit(chars[index])
        raise_escape_error(start, index, reason) unless digit
        value = value * 16 + digit
        index += 1
        consumed += 1
      end
      raise_escape_error(start, index, "illegal Unicode character") if value > 0x10FFFF
      {value, index}
    end

    private def self.hex_digit(char : Char) : Int32?
      case char
      when '0'..'9' then char.ord - '0'.ord
      when 'a'..'f' then char.ord - 'a'.ord + 10
      when 'A'..'F' then char.ord - 'A'.ord + 10
      end
    end

    private def self.named_escape(chars : Array(Char), start : Int32) : {Int32, Int32}
      if start + 2 >= chars.size || chars[start + 2] != '{'
        raise_escape_error(start, start + 2, "malformed \\N character escape")
      end
      close = (start + 3...chars.size).find { |position| chars[position] == '}' }
      raise_escape_error(start, chars.size, "malformed \\N character escape") if close.nil?
      close = close.as(Int32)
      raise_escape_error(start, close, "malformed \\N character escape") if close == start + 3
      name = chars[(start + 3)...close].join
      codepoint = Krikri::UnicodeNames.lookup(name)
      raise_escape_error(start, close + 1, "unknown Unicode character name") unless codepoint
      {codepoint, close + 1}
    end

    # ansible's brief error chain concatenates Jinja's TemplateSyntaxError
    # (reason + its "  line 1" location suffix) with the codec cause via
    # "left: right", and its expression wrapper prepends "Syntax error in
    # expression: " to the result.
    private def self.raise_escape_error(start : Int32, stop : Int32, reason : String) : NoReturn
      position = stop <= start + 1 ? "position #{start}" : "position #{start}-#{stop - 1}"
      codec = "'unicodeescape' codec can't decode bytes in #{position}: #{reason}"
      raise StringEscapeError.new("#{reason}\n  line 1: #{codec}")
    end

    # Strict `when:`/`assert:` membership: the engine evaluates Python's
    # `in` with the lazy containers and markers ansible gives it, so an
    # unhashable item, a non-iterable container, a string-left TypeError
    # and an undefined marker all follow Python's exact order. Errors are
    # worded from the error kind plus the operands' runtime classes.
    private def self.evaluate_in_strict(condition : String, vars : Hash(String, JSON::Any)) : Bool
      begin
        value = VariableSubstitutor::JinjaRenderer.evaluate_structured(condition, vars, strict: true)
        return value.try(&.as_bool?) || false
      rescue e : KrikriJinja::TemplateError
        if e.kind == KrikriJinja::ErrorKind::Undefined
          wording = Krikri.jinja_attribute_miss_wording(e)
          blamed = e.undefined_name || Krikri.undefined_message_blamed_name(wording)
          raise UndefinedVariableError.new(wording, blamed)
        end
        wording = VariableSubstitutor::JinjaRenderer.membership_expression_error_wording(condition, vars, decode: true)
        raise RenderExpressionError.new(wording || Krikri.template_type_error_wording(e) || e.raw_message)
      end
    end

    private def self.evaluate_in(condition : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # #split_by_operator is quote/paren-aware; a plain split on " in "
      # would cut a quoted literal containing the word "in" at its FIRST
      # occurrence (inside the quotes) instead of the real operator.
      parts = split_by_operator(condition, " in ")
      return false if parts.size < 2

      item_expr = parts[0].strip
      container_expr = parts[1..].join(" in ").strip

      if raise_undefined
        return evaluate_in_strict(condition, vars)
      end

      # A Hash container (`x not in vars`) needs a real KEY test: the value
      # union has no Hash case, so stringification + substring search would
      # match the key ANYWHERE inside another variable's value.
      if (resolved = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(container_expr)) && resolved.raw.is_a?(Hash)
        item = evaluate_value(item_expr, vars, raise_undefined)
        return resolved.raw.as(Hash).has_key?(item.to_s)
      end

      # `x in y` evaluates left first; a plain-STRING container requires a
      # str argument, so an undefined left raises Python's TypeError text, not
      # the generic undefined wording (issue #3229). NOT widened to the
      # undefined-in-list path (list.__contains__ returns False) or lenient
      # callers.
      begin
        item = evaluate_value(item_expr, vars, raise_undefined)
      rescue ex : UndefinedVariableError
        container = raise_undefined ? (evaluate_value(container_expr, vars, false) rescue nil) : nil
        if container.is_a?(String)
          raise RenderExpressionError.new(
            "'in <string>' requires string as left operand, not UndefinedMarker"
          )
        end
        raise ex
      end

      container = evaluate_value(container_expr, vars, raise_undefined)

      # A non-iterable container raises TypeError in real ("argument of type
      # 'NoneType' is not iterable"; issue #1911). Only strict callers raise;
      # lenient fallbacks keep false (same split as #raise_consumed_undefined!).
      if raise_undefined && !iterable_container?(container)
        raise RenderExpressionError.new(
          "argument of type '#{container_type_name(container_expr, vars, container)}' is not iterable")
      end

      # Array elements are stringified (Array(String) is the only shape this
      # returns), but the item keeps its real type - an Int64 item never equals
      # a String element, so compare item.to_s against the container.
      if container.is_a?(String)
        container.includes?(item.to_s)
      elsif container.is_a?(Array)
        # Python's `in` compares with ==: numeric items match by VALUE, but a
        # str never equals a number (`8 in ["8"]` is False). Where typed elements
        # are recoverable, use them (authoritative - a non-match is not re-checked
        # against the stringified view); otherwise keep the stringified compare.
        if (typed = typed_membership_elements(container_expr, vars))
          return typed.any? { |element| python_membership_equal?(item, element) }
        end
        numeric = item.as?(Int64).try(&.to_f64) || item.as?(Float64)
        container.any? do |element|
          next true if element == item.to_s
          next false unless numeric
          element.to_f? == numeric
        end
      else
        false
      end
    end

    # Only str/list/tuple/dict (sequences/mappings) answer `in`; None/int/
    # float/bool raise TypeError before any comparison.
    private def self.iterable_container?(container : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      container.is_a?(String) || container.is_a?(Array)
    end

    # The type name Python's TypeError prints for a non-iterable `in`
    # container: YAML-loaded scalars are tagged (`_AnsibleTaggedInt`), clause
    # literals and facts are plain `int`/`float`.
    private def self.container_type_name(container_expr : String,
                                         vars : Hash(String, JSON::Any),
                                         container : String | Int64 | Float64 | Bool | Nil | Array(String)) : String
      if (resolved = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(container_expr))
        case raw = resolved.raw
        when Nil, Bool, Int64, Float64
          return Krikri.python_value_type_name(JSON::Any.new(raw))
        end
      end
      case container
      when Nil     then "NoneType"
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      else              "object"
      end
    end

    # The `in` container re-evaluated STRUCTURALLY (typed elements), or nil
    # when unavailable/untrustworthy (evaluation failure, non-list, nested
    # containers, still-unrendered Jinja) - the caller keeps stringified.
    private def self.typed_membership_elements(container_expr : String, vars : Hash(String, JSON::Any)) : Array(JSON::Any)?
      # A lookup has side effects and was already evaluated once above; a
      # second full evaluation would run them twice.
      return nil if container_expr.includes?("lookup(") || container_expr.includes?("query(")

      typed = structured_value_or_nil do
        VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate_structured(container_expr)
      end
      return nil unless typed && typed.raw.is_a?(Array)

      elements = typed.raw.as(Array)
      elements.each do |element|
        raw = element.raw
        return nil if raw.is_a?(Array) || raw.is_a?(Hash)
        return nil if raw.is_a?(String) && (raw.includes?("{{") || raw.includes?("{%"))
      end
      elements
    end

    # Python `==` for one membership check: str never equals number/bool
    # (`8 == "8"` False), numbers compare across int/float, bool is an int
    # subclass (`True == 1`), None only equals None.
    private def self.python_membership_equal?(item : String | Int64 | Float64 | Bool | Nil | Array(String), element : JSON::Any) : Bool
      case element.raw
      when String
        item.is_a?(String) && item == element.as_s
      when Int64
        case item
        when Int64   then item == element.as_i64
        when Float64 then item == element.as_i64.to_f64
        when Bool    then (item ? 1 : 0) == element.as_i64
        else              false
        end
      when Float64
        case item
        when Int64   then item.to_f64 == element.as_f
        when Float64 then item == element.as_f
        when Bool    then (item ? 1.0 : 0.0) == element.as_f
        else              false
        end
      when Bool
        (item.is_a?(Bool) && item == element.as_bool) ||
          (item.is_a?(Int64) && item == (element.as_bool ? 1 : 0)) ||
          (item.is_a?(Float64) && item == (element.as_bool ? 1.0 : 0.0))
      when Nil
        item.nil?
      else
        false
      end
    end

    # Ansible's escape hatch for strict-boolean conditionals; the benchmark
    # harness sets it on the real side, so honouring it keeps engines comparable.
    @@broken_conditionals_warned = false
    # Where the one-time warning goes (STDERR; tests swap in a buffer).
    class_property broken_conditionals_warning_io : IO = STDERR
    # Parsed once per process (hot path; ENV cannot change mid-process).
    # Tests flipping the var reset this cache.
    @@broken_conditionals_cached : Bool? = nil

    # Race-free as the regex cache: one OS thread, no fiber switch between
    # the `warned` test and set, so it prints exactly once per process.
    def self.allow_broken_conditionals? : Bool
      @@broken_conditionals_cached ||= begin
        value = ENV["ANSIBLE_ALLOW_BROKEN_CONDITIONALS"]?
        enabled = !value.nil? && ["true", "yes", "1", "on"].includes?(value.strip.downcase)
        if enabled && !@@broken_conditionals_warned
          @@broken_conditionals_warned = true
          broken_conditionals_warning_io.puts "[WARNING]: ANSIBLE_ALLOW_BROKEN_CONDITIONALS is set: conditional-evaluation errors are downgraded to warnings (non-boolean `when:` results pass through instead of failing the task)"
        end
        enabled
      end
    end

    # Test-only: drop the cached parse after flipping the env var.
    def self.reset_broken_conditionals_cache_for_test : Nil
      @@broken_conditionals_cached = nil
    end

    # Test-only: forget the warning printed (parse cache untouched).
    def self.reset_broken_conditionals_warning_for_test : Nil
      @@broken_conditionals_warned = false
    end

    # Evaluate truthiness. *python_truthiness* selects real Python/Jinja
    # string truthiness (see the String case).
    private def self.evaluate_truthiness(condition : String, vars : Hash(String, JSON::Any), strict : Bool = false, raise_undefined : Bool = false, python_truthiness : Bool = false) : Bool
      # Empty containers are falsy, but the return union has no Hash case
      # ("{}" is a truthy String) and no Array truthiness arm (falls to else->true).
      # Decide on the resolved JSON::Any first. Real renders the container's
      # leaves at decision time, so an undefined inside surfaces there (issue
      # #218); rendering only decides raise-vs-pass, values are discarded.
      if resolved = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(condition)
        case raw = resolved.raw
        when Hash
          render_container_leaves_strictly(resolved, vars) if strict
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!raw.empty?, "dict")
          end
          return !raw.empty?
        when Array
          render_container_leaves_strictly(resolved, vars) if strict
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!raw.empty?, "list")
          end
          return !raw.empty?
        end
      end

      value = evaluate_value(condition, vars, raise_undefined, strict)

      # Strict gate: ansible-core requires a REAL boolean result, else the
      # ConditionalBooleanError wording - even bare truthy variables. Only a
      # genuine bool passes. ANSIBLE_ALLOW_BROKEN_CONDITIONALS turns it off.
      if strict && !allow_broken_conditionals?
        case raw_value = value
        when Bool
          # The only shape Ansible accepts.
        when String
          # A BIGINT_SENTINEL string is a Python int too wide for Int64.
          if digits = Krikri.bigint_digits(raw_value)
            raise ConditionalBooleanError.for_result(bigint_truthy?(digits), "int")
          end
          # "undefined" is the unresolved-lookup sentinel, reported as NoneType.
          # A raw "True"/"False" reaching this gate already-stringified (an earlier
          # stage rendered a whole-`{{ }}` bool template to text) is accepted; a bare
          # variable still holding raw `{{ }}` text is typed structurally first
          # (#strict_typed_whole_span_value; issue #73), so a string-yielding template
          # raises there instead of slipping through here. The Omit sentinel is
          # carved out here and rejected with its own wording in the case below.
          unless raw_value == "undefined" || raw_value == "True" || raw_value == "False" ||
                 raw_value == Krikri::OMIT_SENTINEL
            raise ConditionalBooleanError.for_result(!raw_value.empty?, "str")
          end
        when Int32, Int64
          raise ConditionalBooleanError.for_result(raw_value != 0, "int")
        when Float64
          raise ConditionalBooleanError.for_result(raw_value != 0.0, "float")
        when Array
          raise ConditionalBooleanError.for_result(!raw_value.empty?, "list")
        end
      end

      # Container truthiness is emptiness, but the union carries lists only
      # as Array(String) (no case arm -> else true) and no Hash at all ("{}" ->
      # truthy String): an empty result answered truthy (issue #2409). Sits AFTER
      # the strict gate, which owns the bare-`when: []` type error.
      if value.is_a?(Array)
        return !value.empty?
      end
      # A Hash's type is recovered structurally, never guessed from text:
      # a string filter can legitimately render "{}" (`x | to_json`, truthy str).
      if value == "{}" && (container = structural_container_value(condition, vars))
        return container_python_truthy?(container)
      end

      case value
      when Bool
        value
      when String
        # Omit can never truthify: real fails "A template was resolved to an
        # Omit scalar." The strict gate above already carved it out so this
        # wording, not a generic type error, is what the task reports.
        if value == Krikri::OMIT_SENTINEL
          raise ConditionalBooleanError.omit_scalar
        end
        if digits = Krikri.bigint_digits(value)
          return bigint_truthy?(digits)
        end
        # The "undefined" sentinel (unresolved lookup / regex_search no-match)
        # is falsy here, like Jinja2 Undefined / Python None.
        if strict && value == "undefined"
          raise ConditionalBooleanError.for_result(false, "NoneType")
        end
        if python_truthiness
          # Real Python truthiness: EVERY non-empty string is truthy, "False"
          # included (issue #1349/#469); only the unresolved sentinel is falsy.
          return !value.empty? && value != "undefined"
        end
        !value.empty? && value != "false" && value != "False" && value != "undefined"
      when Int32, Int64
        value != 0
      when Float64
        value != 0.0
      when Nil
        raise ConditionalBooleanError.for_result(false, "NoneType") if strict
        false
      else
        true
      end
    end

    # Strictly render every template-bearing leaf of a resolved container;
    # rendered values are discarded - a leaf consuming an undefined raises
    # (real's "'X' is undefined", not a container-type error). Execution-
    # resolved text is never re-rendered (same gate as VariableLookup).
    private def self.render_container_leaves_strictly(resolved : JSON::Any, vars : Hash(String, JSON::Any), substitutor : VarSubstitutor? = nil) : Nil
      # One substitutor threaded through the recursion (#3299
      # follow-up): *vars* is unchanged across leaves (read-only walk,
      # rendered values discarded) and VarSubstitutor#substitute
      # resets its per-call span/memo state, so reuse is exact and
      # saves a construction per string leaf.
      substitutor ||= VarSubstitutor.new(vars: vars)
      case raw = resolved.raw
      when Array
        raw.each { |item| render_container_leaves_strictly(item, vars, substitutor) }
      when Hash
        raw.each_value { |value| render_container_leaves_strictly(value, vars, substitutor) }
      when String
        return unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
        return if UnsafeValues.verbatim?(raw)
        substitutor.try(&.substitute(raw, strict: true))
      end
    end

    # Structured value of *condition*, consulted only where the return union
    # cannot carry a container type ("{}" text vs a real empty dict). Nil when
    # unresolvable structurally or scalar.
    private def self.structural_container_value(condition : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      value = begin
        VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate_structured(condition)
      rescue
        # Deliberate lenient fallback: no structured answer, caller falls back.
        nil
      end
      return nil unless value
      value.raw.is_a?(Hash) || value.raw.is_a?(Array) ? value : nil
    end

    # Python/Jinja truthiness of a resolved container: emptiness.
    private def self.container_python_truthy?(container : JSON::Any) : Bool
      case raw = container.raw
      when Hash, Array
        !raw.empty?
      else
        true
      end
    end

    # Two undefined shapes: a missing ROOT var is "'x' is undefined"; a
    # dotted miss on an existing dict is "object of type 'dict' has no
    # attribute 'diff'" - naming the dict tells the author only the
    # attribute is missing.
    private def self.undefined_reference_failure(expr : String, vars : Hash(String, JSON::Any)) : StrictUndefinedFailure
      # Ask the shared chain walker first (it types hostvars misses as
      # HostVarsVars, not plain dict); where it fully resolves, decline so
      # existing shapes keep their wording.
      if (missing_key = Krikri.dict_attribute_miss_name(expr, vars))
        return StrictUndefinedFailure.new(
          Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type), missing_key, true)
      end
      if (idx = expr.rindex('.')) && idx > 0 && idx < expr.size - 1
        attr = expr[(idx + 1)..]
        if attr.matches?(/\A\w+\z/)
          parent = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(expr[0...idx])
          if parent && parent.as_h?
            return StrictUndefinedFailure.new(
              Krikri::AttributeMissWording.attribute_miss_wording("dict", attr), attr, true)
          end
        end
      end
      # The shared walker extends the same wording to bracket forms
      # (`d['missing']`, dynamic keys) this dot-only check never covered.
      Krikri.strict_undefined_failure(expr, vars)
    end

    private def self.lookup_call_site?(text : String) : Bool
      text.includes?("lookup") || text.includes?("query") ||
        (text.includes?("q") && text.matches?(/\bq\s*\(/))
    end

    private def self.lookup_call_count(text : String) : Int32
      text.scan(LOOKUP_CALL_SITE).size
    end

    private def self.evaluate_structured_replayed(evaluator : VariableSubstitutor::ExpressionEvaluator, expr : String,
                                                  replay : LookupReplay?, mark : Int32?, key : String?) : JSON::Any?
      if replay && mark && replay.advanced_since?(mark)
        structured = nil.as(JSON::Any?)
        replay.replay_from(mark) do
          structured = if key
                         replay.with_key(key) { evaluator.evaluate_structured(expr) }
                       else
                         evaluator.evaluate_structured(expr)
                       end
        end
        structured
      elsif replay && key
        replay.with_key(key) { evaluator.evaluate_structured(expr) }
      else
        evaluator.evaluate_structured(expr)
      end
    end

    # The hand-rolled expression evaluator raises the task-arg error class;
    # normalize it to this evaluator's own so conditional callers can catch it.
    private def self.evaluate_expression(evaluator : VariableSubstitutor::ExpressionEvaluator, expr : String) : String
      evaluator.evaluate(expr)
    rescue ex : Krikri::LookupUndefinedMarkerError
      raise UndefinedVariableError.new(ex.message, ex.blamed_name)
    end

    # Evaluate a value (variable lookup or literal)
    private def self.evaluate_value(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false, strict : Bool = false) : String | Int64 | Float64 | Bool | Nil | Array(String)
      expr = expr.strip

      # Handle quoted strings - only when the matching unescaped closing
      # quote is the final character, so `'a' + 'b'` is not swallowed.
      if content = quoted_string_literal(expr)
        return decode_jinja_escapes(content)
      end

      # Handle booleans
      if expr == "true" || expr == "True"
        return true
      elsif expr == "false" || expr == "False"
        return false
      end

      # `None`/`none` is a literal keyword, recognized BEFORE the
      # raise_undefined check so `myvar == None` cannot raise "'None' is undefined".
      return nil if expr == "None" || expr == "none"

      # `omit` is Ansible's magic sentinel bareword (same OMIT_SENTINEL as
      # VariableSubstitutor): always defined, so `x != omit` must not raise
      # "'omit' is undefined" under raise_undefined.
      return Krikri::OMIT_SENTINEL if expr == "omit"

      # Handle numbers
      if int_val = expr.to_i64?
        return int_val
      end

      # An integer literal wider than Int64 is a Python int, not a float:
      # keep it as the bigint-sentinel string so the type check names 'int'.
      if digits = bigint_literal_digits(expr)
        return Krikri.bigint_sentinel(digits)
      end

      # A bare float literal returns a real Float64 (stringifying forced
      # values_equal?'s numeric-string fallback, making `"9" == 9` true).
      if float_val = expr.to_f64?
        return float_val
      end
      # A dict `.get(...)` call on a variable must resolve through
      # VariableLookup so typed keys stay distinct from string keys; the
      # engine's plain-string-key fallback would let d.get(1) hit d["1"].
      if hash_get_expression?(expr, vars)
        if resolved = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(expr)
          return json_any_to_value(resolved)
        end
      end
      # Filter chains, parens, arithmetic, bare `(`, slices delegate to
      # ExpressionEvaluator - the only evaluator understanding nested calls,
      # datetime arithmetic, sub-expression dotted access. Chain heads (and
      # bare-`+` operands) are probed strictly under raise_undefined.
      if expr.matches?(/\[[^\[\]]*\s*:\s*[^\[\]]*\]/) || expr.includes?("|") || expr.includes?("(") || expr.includes?(" - ") || expr.includes?("~") ||
         expr.includes?("*") || expr.includes?("/") || expr.includes?("+") || top_level_percent?(expr)
        prep_replay = LookupReplay.current
        prep_mark = prep_replay.try(&.mark)
        # A filter chain fed by an undefined variable is fatal under strict
        # `when:`/`assert:` exactly as a bare reference is; `| default(...)` stays
        # lenient. Same allowlist check the templating/loop entry points use.
        if raise_undefined && (undefined_name = Krikri.undefined_filter_chain_source(expr, vars))
          raise UndefinedVariableError.new("'#{undefined_name}' is undefined", undefined_name)
        end

        # A defined head whose raw value bottoms out at an unset name renders
        # strictly before the first filter (recursive re-templating), failing
        # with the innermost missing name.
        Krikri.raise_if_chain_source_value_undefined(expr, vars) if raise_undefined

        # A bare-`+` expression routed here only by the `+` guard has no
        # filter-chain probe: probe top-level `+` operands before the lenient
        # render bakes an undefined one in as "". Narrow to this shape only.
        raise_if_plus_operand_undefined(expr, vars) if raise_undefined &&
                                                       !expr.includes?("|") && !expr.includes?("(") && !expr.includes?("~") &&
                                                       !expr.includes?("*") && !expr.includes?("/") && !expr.includes?(" - ")

        evaluator = VariableSubstitutor::ExpressionEvaluator.new(vars, true)
        replay = LookupReplay.current
        key = replay && lookup_call_site?(expr) && lookup_call_count(expr) == 1 ? expr : nil
        mark = prep_mark || replay.try(&.mark)
        # A custom filter's result type cannot be recovered by a second text
        # render: real ansible templates the condition once, so take the
        # engine's typed value from this single evaluation instead.
        if Krikri.probe_has_plugin_filter_call?(expr, vars)
          typed = evaluate_structured_replayed(evaluator, expr, replay, mark, key)
          return json_any_to_value(typed) if typed
        end
        rendered = if replay && mark && replay.advanced_since?(prep_mark) && prep_replay
                     result = ""
                     prep_replay.replay_from(mark) do
                       result = key ? replay.with_key(key) { evaluate_expression(evaluator, expr) } : evaluate_expression(evaluator, expr)
                     end
                     result
                   elsif replay && key
                     replay.with_key(key) { evaluate_expression(evaluator, expr) }
                   else
                     evaluate_expression(evaluator, expr)
                   end

        # An empty render is ambiguous: a genuine empty string vs a defined
        # None passed through a chain (`x | default()` on a null default). Only
        # the latter is NoneType under strict; re-resolve structurally to tell
        # them apart (a substituted `default('')` stays type 'str').
        if rendered.empty?
          begin
            structured = evaluate_structured_replayed(evaluator, expr, replay, mark, key)
            return nil if structured && structured.raw.nil?
          rescue
            # Engine could not evaluate the chain - keep the string render.
          end
        end

        # #evaluate output is Python-repr text ("True"/"False"), not JSON:
        # recognize a boolean chain result before JSON.parse would re-type it as
        # the STRING "True"/"False" and trip the strict gate.
        return true if rendered == "True"
        return false if rendered == "False"

        # Lowercase "true"/"false"/"null" text can only come from a string-
        # producing filter (`| lower`, `| to_json`): keep it a str, never re-type
        # (issue #1518).
        return rendered if rendered == "true" || rendered == "false" || rendered == "null"

        parsed = Krikri.parse_json_or_python_literal(rendered)
        # Render-then-parse cannot tell a numeric STRING result from a real
        # number ("7" off `| trim` re-parsed as Int64); when the structured path
        # says String, recover the str. Containers have the same type problem
        # (`| to_json` text "[]" is a truthy str; issue #2409).
        if parsed.raw.is_a?(Int64) || parsed.raw.is_a?(Float64) ||
           parsed.raw.is_a?(Array) || parsed.raw.is_a?(Hash)
          structured = begin
            evaluate_structured_replayed(evaluator, expr, replay, mark, key)
          rescue
            # Deliberate lenient fallback: keep the render-then-parse value.
            nil
          end
          parsed = structured if structured && structured.raw.is_a?(String)
        end
        # A chain resolving to a dict keeps that dict verdict under strict
        # ("derived from value of type 'dict'"; issue #1148): raise it where the
        # type is still known, confirmed against the structured result, since the
        # text render cannot tell `{...}` from a string that merely parses as JSON.
        if strict && !allow_broken_conditionals? && parsed.raw.as?(Hash)
          structured_dict = begin
            structured = evaluate_structured_replayed(evaluator, expr, replay, mark, key)
            structured && structured.raw.as?(Hash)
          rescue
            # Deliberate lenient fallback: the text verdict stands.
            nil
          end
          if structured_dict
            raise ConditionalBooleanError.for_result(!structured_dict.empty?, "dict")
          end
        end
        return json_any_to_value(parsed)
      end

      # The empty-dict literal: a dict variable stringifies to "{}" (no Hash
      # in the return union), so without this branch `dict_var == {}` compared
      # String vs nil and was always false. Only this shape is special-cased.
      return "{}" if expr == "{}"

      # Arrays: `""` (empty `[]`) splits to `[""]`, not `[]` - guard it, or
      # `mylist != []` always answers true on an empty-by-default list.
      if expr.starts_with?('[') && expr.ends_with?(']')
        inner = expr[1..-2].strip
        return [] of String if inner.empty?

        # A trailing comma is legal and yields no element; the split is
        # quote/nesting-aware so a comma inside a quoted element stays inside.
        items = (split_top_level(inner, ',') || inner.split(',')).map(&.strip).reject(&.empty?)
        return items.map { |item|
          # A list literal holds its elements without consuming them: real
          # keeps the undefined marker for a missing name / template value
          # and only fails when a consumer (comparison of equal-length lists,
          # rendering) reads it.
          val = evaluate_value(item, vars, false)
          if val.nil? && !vars.has_key?(item) && item.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
            "#{Krikri::UNDEFINED_MARKER_SENTINEL}:#{item}"
          else
            val.is_a?(String) ? val : val.to_s
          end
        }
      end

      # Dotted/indexed access delegates to VariableLookup#resolve (chained
      # dotted+indexed, as {{ }} substitution). Guarded against float literals.
      # A resolved value still holding unrendered Jinja re-renders (scalar and
      # container leaves alike) before use.
      if (expr.includes?(".") || expr.includes?("[")) && !expr.to_f64?
        parts = expr.split(/[.\[]/)
        if !parts.empty? && vars.has_key?(parts[0])
          # Same recursive-re-templating gap as the bare lookup below: a dotted
          # path's value still holding unrendered Jinja re-renders before return.
          resolved = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(expr)
          strict_probe_templated_value(vars, resolved, raise_undefined, expr)
          resolved = rerender_if_templated(vars, resolved, expr)
          # Container variant: an Array/Hash leaves still unrendered re-render
          # (Rerender.if_templated handles only a String's raw form).
          if resolved && (resolved.raw.is_a?(Array) || resolved.raw.is_a?(Hash))
            resolved = rerender_container_templated(vars, resolved, raise_undefined, expr)
          end
          return json_any_to_value(resolved) if resolved
          if raise_undefined
            failure = undefined_reference_failure(expr, vars)
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
          return nil
        end
      end

      # Variable lookup
      if vars.has_key?(expr)
        value = vars[expr]

        # Recursive re-templating: a variable whose raw value is still Jinja
        # text renders before its truthiness is checked, or the raw non-empty
        # template text itself reads truthy.
        if (raw = value.raw).is_a?(String) &&
           (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
          typed = nil.as(JSON::Any?)
          rendered = ""
          rendered = LookupReplay.with_variable(vars, raw) do
            probe_mark = LookupReplay.mark
            # Under raise_undefined the value renders STRICTLY (innermost missing
            # name in the message); the lenient render would bake the sentinel in.
            strict_probe_templated_value(vars, value, raise_undefined, expr)
            # Bare-indirection native typing (Rerender.bare_indirection_value):
            # without it a rendered "3" re-types as Int64 and `== '3'` answers false.
            # Skipped under strict so a str result still reaches the boolean gate.
            unless strict
              if direct = VariableSubstitutor::Rerender.bare_indirection_value(vars, raw)
                return json_any_to_value(direct)
              end
            end
            if LookupReplay.advanced_since?(probe_mark)
              LookupReplay.replaying_from(probe_mark) { rendered = render_raw_template_string(vars, raw, expr) }
            else
              rendered = render_raw_template_string(vars, raw, expr)
            end
            if LookupReplay.advanced_since?(probe_mark)
              LookupReplay.replaying_from(probe_mark) do
                typed = strict_typed_whole_span_value(vars, raw, rendered, raise_undefined)
              end
            else
              typed = strict_typed_whole_span_value(vars, raw, rendered, raise_undefined)
            end
            rendered
          end
          # Whole-value `{{ expr }}` keeps its native type: a bool result passes,
          # a string result (`{{ 'True' }}`, `{{ p and 'x' }}`) fails the strict gate
          # (issue #73). Where decidable, decide here; undecidable shapes keep the
          # render-then-retype path. A block-tag/multi-node template is always a str
          # (issue #2991: zero output nodes is None), raised here rather than via
          # the strict String gate's already-stringified carve-out.
          if typed
            case typed_raw = typed.raw
            when Bool
              # The only shape Ansible accepts, recovered where the type is known.
              return typed_raw
            when Nil
              # A block-tag-only template with zero output nodes is None (issue #2991).
              return nil
            when String
              # Genuinely a str: raise under the strict gate, since the re-typed
              # "True"/"False" text would otherwise read as a preserved bool.
              if strict && !allow_broken_conditionals? &&
                 typed_raw != "undefined" && typed_raw != Krikri::OMIT_SENTINEL
                raise ConditionalBooleanError.for_result(!typed_raw.empty?, "str")
              end
              return typed_raw
            else
              # Native typing: a whole-span template keeps the expression's type
              # (a lookup's text "1" stays a str, not a re-parsed int).
              return json_any_to_value(typed)
            end
          end
          json_any_to_value(Krikri.parse_json_or_python_literal(rendered))
        elsif raw.is_a?(Array) || raw.is_a?(Hash)
          # Recursive re-templating reaches container leaves: `accounts != ['root']`
          # must compare the RENDERED list, never the literal template text.
          json_any_to_value(rerender_container_templated(vars, value, raise_undefined, expr))
        else
          # A stored "True"/"False" here is a genuine str (whole-`{{ }}` takes
          # the templated branch; YAML bools are JSON bools): block-tag/multi-node
          # templates keep real's plain str, so raise like any other string. The
          # result text stays "True" even for "False" (non-empty str is truthy).
          if strict && !allow_broken_conditionals? &&
             (raw_str = value.raw.as?(String)) && (raw_str == "True" || raw_str == "False") &&
             !raw_str.includes?("{{") && !raw_str.includes?("{%")
            raise ConditionalBooleanError.for_result(true, "str")
          end
          json_any_to_value(value)
        end
      else
        # Undefined variable - Ansible raises here (see
        # UndefinedVariableError above) when this evaluate_value call
        # ultimately traces back to a task-level `when:` (raise_undefined
        # true); every other caller keeps the long-standing lenient nil.
        if raise_undefined
          raise UndefinedVariableError.new("'#{expr}' is undefined", expr.split(/[\.\[]/, 2)[0])
        end
        nil
      end
    end

    # Whether *expr* has a `%` OUTSIDE quotes/brackets (a real modulo, not
    # `'50%'`): quoted percents are common, so unlike `*`/`/` a plain includes?
    # check is unsafe here (issue #967).
    private def self.top_level_percent?(expr : String) : Bool
      depth = 0
      quote_state = VariableSubstitutor::QuoteScanState.new
      expr.each_char do |char|
        if quote_state.quoted?
          quote_state.feed(char)
        elsif quote_state.enter(char)
        elsif "[({".includes?(char)
          depth += 1
        elsif "])}".includes?(char)
          depth -= 1
        elsif char == '%' && depth == 0
          return true
        end
      end
      false
    end

    # Typed verdict for a bare variable holding unrendered `{{ }}` text -
    # the one point its native type is recoverable (issue #73). Nil whenever
    # undecidable here (escape hatch, non-whole-span, engine failure): the
    # caller keeps render-then-retype. A non-whole-span template is a plain
    # str (zero-output block tags are None; issue #2991).
    private def self.strict_typed_whole_span_value(vars : Hash(String, JSON::Any), raw : String, rendered : String, raise_undefined : Bool) : JSON::Any?
      return nil if allow_broken_conditionals?
      stripped = raw.strip
      unless (raw.split("{{").size - 1) == 1 && (raw.split("}}").size - 1) == 1 &&
             stripped.starts_with?("{{") && stripped.ends_with?("}}")
        return VariableSubstitutor::Rerender.rendered_value(raw, rendered)
      end
      # One whole span: Rerender.whole_span_structured recovers the type.
      # An engine failure is a capability gap (nil), not a verdict.
      begin
        VariableSubstitutor::Rerender.whole_span_structured(vars, raw)
      rescue e : UndefinedVariableError
        raise e if raise_undefined
        nil
      end
    end

    # Strict-undefined probe for a bare-`+` expression: fail when any bare
    # operand is genuinely undefined, before the lenient render bakes it in
    # as "". Only REGEX_BARE_VAR_REF segments are probed, so grammar gaps
    # cannot become spurious failures.
    private def self.raise_if_plus_operand_undefined(expr : String, vars : Hash(String, JSON::Any)) : Nil
      segments = [] of String
      current = String::Builder.new
      depth = 0
      quote_state = VariableSubstitutor::QuoteScanState.new
      expr.each_char do |char|
        if quote_state.quoted?
          current << char
          quote_state.feed(char)
          next
        end
        case char
        when '\'', '"'
          quote_state.enter(char)
          current << char
        when '[', '(', '{'
          depth += 1
          current << char
        when ']', ')', '}'
          depth -= 1
          current << char
        when '+'
          if depth == 0
            segments << current.to_s.strip
            current = String::Builder.new
          else
            current << char
          end
        else
          current << char
        end
      end
      segments << current.to_s.strip

      segments.each do |segment|
        next if segment.empty?
        # Quoted literal, number, bool/None/omit bareword - never an undefined ref.
        next if (segment.starts_with?('"') && segment.ends_with?('"') && segment.size >= 2) ||
                (segment.starts_with?('\'') && segment.ends_with?('\'') && segment.size >= 2)
        next if segment.to_i64? || segment.to_f64?
        next if segment.in?("true", "True", "false", "False", "None", "none", "omit")
        next unless segment.matches?(REGEX_BARE_VAR_REF)
        root = segment.split(/[.\[]/, 2)[0]
        next if Krikri::NON_VAR_ROOT_NAMES.includes?(root)
        next if vars.has_key?(root)
        raise UndefinedVariableError.new("'#{root}' is undefined", root)
      end
    end

    # Resolve a simple/dotted/indexed head to its raw JSON::Any via
    # VariableLookup#resolve (the {{ }} substitution resolver).
    private def self.resolve_json(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      # Same recursive-re-templating gap as #evaluate_value's copies.
      rerender_if_templated(vars, VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(expr.strip), expr)
    end

    # Convert JSON::Any to evaluate_value's union. A Float64 keeps its type
    # (stringifying is what forced values_equal?'s numeric fallback).
    private def self.json_any_to_value(value : JSON::Any) : String | Int64 | Float64 | Bool | Nil | Array(String)
      case value.raw
      when String
        value.as_s
      when Int64, Int32
        # `#as_i` narrows through Int32 and overflows real Int64 values; read
        # the correctly-typed union member directly instead.
        value.raw.as(Int64 | Int32).to_i64
      when Float64
        value.as_f
      when Bool
        value.as_bool
      when Nil
        nil
      when Array
        value.as_a.map(&.to_s)
      else
        value.to_s
      end
    end

    # Whether *expr* is a simple `base.get(...)` method call whose base
    # resolves to a dict variable.
    private def self.hash_get_expression?(expr : String, vars : Hash(String, JSON::Any)) : Bool
      match = expr.match(/\A([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\.get\s*\(/)
      return false unless match
      base = VariableSubstitutor::VariableLookup.new(vars, decode_escapes: true).resolve(match[1])
      !base.try(&.as_h?).nil?
    end

    # Decimal integer literal too wide for Int64 (sign included), or nil.
    private def self.bigint_literal_digits(expr : String) : String?
      return nil unless expr.matches?(/\A[+-]?\d+\z/)
      return nil if expr.to_i64?
      digits = expr.starts_with?('+') ? expr[1..] : expr
      digits.matches?(/\A-?(?:0|[1-9]\d*)\z/) ? digits : nil
    end

    # Python truthiness of a bigint's decimal digits.
    private def self.bigint_truthy?(digits : String) : Bool
      digits.each_char.any? { |char| char >= '1' && char <= '9' }
    end

    # `==`/`!=` are strict on type ('9' == 9 is False); the only cross-type
    # equalities Python allows are bool/int and int/float. The old numeric-
    # string fallback (which made "9" == 9 true) is fixed at its source.
    private def self.values_equal?(left : String | Int64 | Float64 | Bool | Nil | Array(String), right : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      if left.is_a?(Array(String)) && right.is_a?(Array(String))
        return false if left.size != right.size
        left.zip(right).each do |(lhs, rhs)|
          [lhs, rhs].each do |side|
            if side.starts_with?("#{Krikri::UNDEFINED_MARKER_SENTINEL}:")
              name = side.split(':', 2)[1]
              raise UndefinedVariableError.new("'#{name}' is undefined", name)
            end
          end
          return false unless lhs == rhs
        end
        return true
      end
      return true if left == right

      # A BIGINT_SENTINEL string IS a Python int: digits vs wide ints,
      # numerically vs Int64/Bool, exactly via mantissa*2^exp vs floats. Vs a
      # plain string: unequal (Python never equates int with str).
      lbig = left.is_a?(String) ? Krikri.bigint_digits(left) : nil
      rbig = right.is_a?(String) ? Krikri.bigint_digits(right) : nil
      if lbig && rbig
        return Krikri.bigint_cmp(lbig, rbig) == 0
      elsif big = (lbig || rbig)
        other = lbig ? right : left
        case other
        when Int64   then return Krikri.bigint_cmp(big, other.to_s) == 0
        when Bool    then return Krikri.bigint_cmp(big, other ? "1" : "0") == 0
        when Float64 then return !other.nan? && Krikri::BigJson.bigint_cmp_float(big, other) == 0
        else              return false
        end
      end

      exact_numeric_equal?(left, right)
    end

    # The integer side of Python's cross-type numeric comparisons: Int64
    # and Bool (bool is an int subclass); nil for non-integer classes.
    private def self.numeric_integer_or_nil(value : String | Int64 | Float64 | Bool | Nil | Array(String)) : Int64?
      case value
      when Int64 then value
      when Bool  then value ? 1_i64 : 0_i64
      end
    end

    private def self.numeric_float_or_nil(value : String | Int64 | Float64 | Bool | Nil | Array(String)) : Float64?
      value.is_a?(Float64) ? value : nil
    end

    # Exact Python equality for the numeric classes: two Int64 (or Bool)
    # values compare as integers, never via Float64 (9007199254740992 !=
    # 9007199254740993), and int-vs-float compares exactly through the
    # float's mantissa*2^exp value.
    private def self.exact_numeric_equal?(left : String | Int64 | Float64 | Bool | Nil | Array(String),
                                          right : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      li = numeric_integer_or_nil(left)
      ri = numeric_integer_or_nil(right)
      lf = numeric_float_or_nil(left)
      rf = numeric_float_or_nil(right)
      if li && ri
        li == ri
      elsif li && rf
        !rf.nan? && Krikri::BigJson.bigint_cmp_float(li.to_s, rf) == 0
      elsif lf && ri
        !lf.nan? && Krikri::BigJson.bigint_cmp_float(ri.to_s, lf) == 0
      elsif lf && rf
        lf == rf
      else
        false
      end
    end

    # Python never orders str vs number (issue #219); two strings, two
    # numbers and Nil/Array keep existing behaviour. Operand expressions ride
    # along so ansible can name each side by provenance.
    private def self.ordering_type_check!(left : String | Int64 | Float64 | Bool | Nil | Array(String),
                                          right : String | Int64 | Float64 | Bool | Nil | Array(String),
                                          operator : String,
                                          left_expr : String,
                                          right_expr : String) : Nil
      # A BIGINT_SENTINEL string is a real int: orders numerically (see
      # #compare_values), never raises here.
      left_marked = left.is_a?(String) && !!Krikri.bigint_digits(left)
      right_marked = right.is_a?(String) && !!Krikri.bigint_digits(right)
      mixed = (left.is_a?(String) && !left_marked && ordering_number?(right)) ||
              (ordering_number?(left) && right.is_a?(String) && !right_marked)
      # Python only orders sequences against sequences and numbers against
      # numbers: list vs int, dict vs int and None against anything are
      # TypeErrors. The old fallback silently string-compared them, turning
      # `[a, b] < 3` into a false condition.
      incompatible = (left.is_a?(Array(String)) != right.is_a?(Array(String))) ||
                     left.nil? || right.nil?
      return unless mixed || incompatible

      raise OrderingTypeError.new(
        "'#{operator}' not supported between instances of '#{ordering_type_name(left, left_expr)}' and '#{ordering_type_name(right, right_expr)}'")
    end

    private def self.ordering_number?(value : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      value.is_a?(Int64) || value.is_a?(Float64) || value.is_a?(Bool)
    end

    # Ansible names a YAML-sourced string '_AnsibleTaggedStr' (loader tags
    # every file string); gathered facts arrive untagged as plain 'str' (#344).
    private def self.ordering_type_name(value : String | Int64 | Float64 | Bool | Nil | Array(String),
                                        operand_expr : String) : String
      case value
      when String
        # A BIGINT_SENTINEL string is an int too wide for Int64: Python names
        # it 'int', never '_AnsibleTaggedStr'.
        if Krikri.bigint_digits(value)
          "int"
        elsif fact_string_operand?(operand_expr) || Krikri.python_string_literal_operand?(operand_expr)
          "str"
        else
          "_AnsibleTaggedStr"
        end
      when Int64   then "int"
      when Float64 then "float"
      when Bool    then "bool"
      when Array   then "_AnsibleLazyTemplateList"
      when Nil     then "NoneType"
      else              "object"
      end
    end

    # Whether the operand's root variable is a gathered fact variable:
    # such a string was never part of any yaml document in the play, so
    # ansible never tagged it and it must not claim '_AnsibleTaggedStr'.
    private def self.fact_string_operand?(operand : String) : Bool
      root = operand.strip.match(/\A[A-Za-z_][A-Za-z0-9_]*/)
      !root.nil? && root[0].starts_with?("ansible_")
    end

    # Python/Jinja ordering comparisons involving NaN are all False (NaN is
    # unordered, not equal), so a nil comparison result answers False for
    # every ordering operator.
    private def self.ordered_result(cmp : Int32?, operator : String) : Bool
      return false unless cmp
      case operator
      when "<"  then cmp < 0
      when ">"  then cmp > 0
      when "<=" then cmp <= 0
      when ">=" then cmp >= 0
      else           false
      end
    end

    # A nil result means at least one operand is NaN and the pair is
    # unordered, so every ordering comparison is False (Python/Jinja).
    private def self.compare_values(left : String | Int64 | Float64 | Bool | Nil | Array(String),
                                    right : String | Int64 | Float64 | Bool | Nil | Array(String)) : Int32?
      # A BIGINT_SENTINEL string orders as its number: wide-vs-wide exactly,
      # wide-vs-Int64 exactly, wide-vs-float via mantissa*2^exp. The helper
      # compares BIG vs OTHER - negate when the wide value sits on the right.
      lbig = left.is_a?(String) ? Krikri.bigint_digits(left) : nil
      rbig = right.is_a?(String) ? Krikri.bigint_digits(right) : nil
      if lbig && rbig
        return Krikri.bigint_cmp(lbig, rbig)
      elsif big = (lbig || rbig)
        other = lbig ? right : left
        return nil if other.is_a?(Float64) && other.nan?
        cmp = case other
              when Int64   then Krikri.bigint_cmp(big, other.to_s)
              when Bool    then Krikri.bigint_cmp(big, other ? "1" : "0")
              when Float64 then Krikri::BigJson.bigint_cmp_float(big, other)
              end
        return lbig ? cmp : -cmp if cmp
      end

      if left.is_a?(Array(String)) && right.is_a?(Array(String))
        i = 0
        while i < left.size && i < right.size
          cmp = left[i] <=> right[i]
          return cmp if cmp != 0
          i += 1
        end
        return left.size <=> right.size
      end

      # A String operand never parses as a number: str-vs-str ordering is
      # always lexicographic ('24.04' >= '6.4' is False; issue #1136), and
      # str-vs-number was refused above (#ordering_type_check!).
      if left.is_a?(String) || right.is_a?(String)
        return left.to_s <=> right.to_s
      end

      # Exact numeric ordering: Int64 pairs compare as integers (never via
      # Float64), an Int64 against a Float64 compares exactly through the
      # float's mantissa*2^exp value.
      li = numeric_integer_or_nil(left)
      ri = numeric_integer_or_nil(right)
      lf = numeric_float_or_nil(left)
      rf = numeric_float_or_nil(right)
      if li && ri
        return li <=> ri
      elsif li && rf
        return nil if rf.nan?
        return Krikri::BigJson.bigint_cmp_float(li.to_s, rf)
      elsif lf && ri
        return nil if lf.nan?
        return -Krikri::BigJson.bigint_cmp_float(ri.to_s, lf)
      elsif lf && rf
        return nil if lf.nan? || rf.nan?
        return (lf <=> rf) || 0
      end

      # Fall back to string comparison
      left.to_s <=> right.to_s
    end
  end
end
