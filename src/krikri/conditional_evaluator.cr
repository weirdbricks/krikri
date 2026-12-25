require "json"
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
require "./variable_substitutor/variable_lookup"
require "./variable_substitutor/expression_evaluator"
require "./variable_substitutor/jinja_renderer"
require "./vault"
require "./timing_profile"
require "./debug_messages"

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
  class FilterPluginError < Exception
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

  # A TEST PLUGIN's runtime failure - ansible-core wraps it as
  # "The test plugin '<fqcn>' failed: <cause>". Only a cause the plugin
  # raised from inside its own Python `except` block (the version test's
  # comparison try/except) gets a separate innermost [ERROR] stanza; a
  # validation error raised directly by the plugin (empty input, a bad
  # keyword, a bad regex) stays on the wrapper's own line (live-verified
  # vs 2.21.6, issue #1365). cause_text is nil for the latter so the
  # display can tell the two apart. test_name carries the real FQCN
  # spelling for the wrapper.
  class TestPluginError < Exception
    getter cause_text : String?

    def initialize(message : String, @cause_text : String? = nil)
      super(message)
    end

    # The engine re-wraps a test plugin's failure inside a `{% %}` block
    # tag as a runtime TemplateError ("line 0: The test plugin 'version'
    # failed: ..."), the same way it re-wraps a lookup plugin's. A module
    # arg templated that way must recover the plugin's own wording: real
    # ansible fails the task through the arg-finalization chain exactly as
    # for a `{{ }}` test failure, never with the engine's "line N:" text
    # (hampusstrom.headscale's set_fact `{% if x is version(y, 'lt') %}`
    # arg, issue #2439, live-verified vs 2.21.6).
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
    REGEX_VERSION_TEST      = /\A(.+?)\s+is\s+(version|version_compare)\(/
    REGEX_MATCH_SEARCH_TEST = /^(.+?)\s+is\s+(not\s+)?(match|search)\((.+)\)\s*$/
    REGEX_SUBSET_TEST       = /^(.+?)\s+is\s+(not\s+)?(issubset|issuperset|subset|superset|contains)\((.+)\)\s*$/
    REGEX_SAME_FILE_TEST    = /^(.+?)\s+is\s+(not\s+)?(?:is_)?same_file\((.+)\)\s*$/
    REGEX_GENERIC_IS_TEST   = /\bis\s+(not\s+)?\w/
    REGEX_BARE_CALL         = /\A\w+\s*\(.*\)\z/
    # The whole-expression bare `lookup('env', LITERAL)` whose real 2.19.11
    # lineage origin is the tagged "<environment variable 'LITERAL'>" -
    # the only lookup origin shape this engine emits in strict-conditional
    # error wording (both quote styles accept either arg spelling; the
    # arg group is picked by which capture matched).
    REGEX_ENV_LOOKUP_ORIGIN = /\Alookup\s*\(\s*['"]env['"]\s*,\s*'([^']*)'\s*\)\z|\Alookup\s*\(\s*['"]env['"]\s*,\s*"([^"]*)"\s*\)\z/

    # Process-wide compiled regex cache for dynamic `is match(...)` / `is search(...)` patterns.
    #
    # No Mutex, by evidence: krikri runs on one OS thread. build.sh and
    # shard.yml pass no -Dpreview_mt (CRYSTAL_EXTRA_FLAGS defaults to the
    # PCRE2/libyaml/iconv flags); nothing under src/, plugins/ or test/
    # starts a Thread; and the test runner pins CRYSTAL_WORKERS=1
    # (scripts/minitest.sh, .github/workflows/ci.yml), which is the only thing that
    # would give lib/minitest's default-context resize more than one thread.
    # On one thread a fiber switches only at IO, channel, mutex, sleep or an
    # explicit yield. The lookup and the store below have none of those
    # between them (Regex.new is pure computation), so the check-then-set
    # cannot interleave. If preview_mt or more workers are ever enabled,
    # this needs a Mutex: a Hash mutated from two threads is not safe.
    #
    # Bounded, because the pattern is data: `is match(item.regex)` in a loop
    # presents a new key per distinct value. When the cache is full it is
    # emptied (the policy krikri-jinja's template cache uses), so it never
    # holds more than REGEX_CACHE_LIMIT compiled regexes.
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

    # Translate a Crystal/PCRE2 pattern-compile failure into the Python
    # re.error wording Ansible's task result carries ("The test plugin
    # 'ansible.builtin.<name>' failed: <re.error text>"). PCRE2's
    # erroroffset is not always the character Python points at: for an
    # unterminated character set and an unclosed group it reports the END
    # of the pattern/parse instead of the offending `[`/`(` (Python
    # reports the offending `[`, or the OUTERMOST unclosed `(`), so those
    # two are relocated by scanning the pattern - escapes skipped, a `]`
    # immediately after `[` a literal member (`[]]` is a class containing
    # `]`), class contents ignored for the paren scan. The anchored `is
    # match` cache key carries the `\A(?:` wrap, so offsets taken from a
    # wrap-only failure shift by 3.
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

    # Evaluate a when: condition against a variable context
    # Returns true if condition passes, false otherwise
    # Raised only from the `strict:` path (changed_when:/failed_when:) when
    # the condition's own value - not one produced by a real boolean
    # operator (==, in, is defined, and/or/not, ...) - resolves to a
    # genuine None/null (e.g. a filter like `regex_search()` finding no
    # match). Ansible's changed_when/failed_when (unlike when:, which
    # freely truthy-converts) requires the templated result to already be
    # a literal boolean; a None specifically raises "Conditional result
    # (...) was derived from value of type 'NoneType'. Conditionals must
    # have a boolean result." rather than being silently treated as false.
    class ConditionalBooleanError < Exception
      # The canonical non-boolean conditional failure. Every emitter builds
      # it here so the sentence, the reported Python truthiness and the
      # native type name can never drift apart: ansible-core type-checks the
      # condition's own VALUE and prints
      #
      #   Conditional result (<python truthiness>) was derived from value of
      #   type '<python type name>'. Conditionals must have a boolean result.
      #
      # *origin_clause* is the already-quoted ` at '...'` lineage clause the
      # engine can resolve at evaluation time (empty otherwise).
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

    # The wording ansible attaches to a conditional clause's failure detail,
    # shared by every clause boundary that reports one (when:, until:,
    # changed_when:/failed_when:, assert: that:, constructed groups:).
    # Earlier fixes added a wording class at one emitter at a time, so the
    # next one (a string-container `in` TypeError) landed in only one
    # boundary and diverged again. Callers wrap this detail in their own
    # "Task failed: <clause label>: " framing (or store it bare in
    # *_when_result); the wording class itself depends only on the exception
    # and how the clause failed.
    #
    # *render_phase* marks a failure while RENDERING the clause's template
    # spans (real's Templar.template): a whole-template clause words a
    # runtime expression failure "Error rendering template:" and an
    # unresolvable filter/test name "Syntax error in template:", while the
    # unbraced expression evaluator keeps expression wording. *template_origin*
    # marks an operand TypeError that killed a variable's own value, which
    # real also words as a template render.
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
      when VariableSubstitutor::FilterEngine::FilterFailureError
        message = ex.message.to_s
        message.starts_with?("The filter plugin '") ? message : "#{CONDITIONAL_EVALUATION_PREFIX}#{message}"
      when VariableSubstitutor::FilterEngine::UnknownFilterError,
           VariableSubstitutor::UnknownTestError
        if render_phase
          TemplateSyntaxErrorText.wrap(ex.message.to_s)
        else
          expression_syntax_error(ex.message.to_s, clause)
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

    # Raised only when *raise_undefined* is true (currently: task-level
    # `when:` via Executor#when_passes?, which already wraps this whole
    # call in a rescue that converts it into a real failed-task result -
    # see WhenEvaluationError there) and evaluating the condition reaches
    # a BARE or DOTTED variable reference (the same REGEX_BARE_VAR_REF-
    # shaped grammar VariableSubstitutor's own strict: module-arg check
    # already covers, see its UndefinedVariableError) that resolves to
    # nothing. Deliberately as narrowly scoped as that existing check:
    # only a direct lookup reaching evaluate_value's own "not found" exit
    # raises - a filter/function chain (`foo | default(...)`, `lookup(...)`,
    # any `is <test>`) still falls back to the lenient "undefined" sentinel
    # regardless, since this hand-rolled evaluator's own syntax-coverage
    # gaps already produce that same sentinel for reasons unrelated to the
    # variable genuinely being undefined - conflating the two would turn
    # an evaluator limitation into a spurious task failure (see
    # UndefinedVariableError's own comment in variable_substitutor.cr for
    # the identical reasoning applied there first).
    #
    # (`when: git_remote != '' and git_remote != None` with `git_remote`
    # genuinely undefined must raise "'git_remote' is undefined", not
    # satisfy the condition via lenient nil comparisons.) `raise_undefined`
    # is a separate flag from
    # `strict` above (which checks the FINAL result's own type, for
    # changed_when:/failed_when: - unrelated to whether an intermediate
    # operand was undefined) - the two are independent because
    # changed_when:/failed_when: deliberately still get the lenient
    # undefined-operand handling here (not touched by this fix).
    class UndefinedVariableError < Exception
    end

    # An ordering comparison (`<`, `<=`, `>`, `>=`) between a string and a
    # number. Python raises TypeError there and ansible fails the task
    # with "Error rendering expression: '>=' not supported between
    # instances of '_AnsibleTaggedStr' and 'int'" (issue #219: a role
    # default `'10'` asserted `| default(0) >= 1`). assert: and when:
    # each rescue it and frame it as an expression render error; a module
    # ARGUMENT that hits it is framed as ansible's "Error rendering
    # template: <msg>" finalization failure instead. Like every other
    # template-origin failure it carries the failing `{{ }}` span
    # (TemplatedOriginSpan) for that chain's innermost Origin.
    class OrderingTypeError < Exception
      include TemplatedOriginSpan
    end

    # Raised (before any substitution) when a conditional expression
    # carries template delimiters - Ansible's own failure class for an
    # expression Jinja cannot parse (see #template_delimiter_error). The
    # message is the fully composed "Syntax error in expression. ..." text.
    class TemplateDelimiterError < Exception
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
      return false if texts.empty? || Krikri.probe_has_side_effecting_call?(inner)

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

    # Ansible does not pre-render the `{{ }}` out of a conditional whose
    # delimiters sit anywhere but at both ENDS: such a `when:`/assert
    # `that:` item is compiled as a raw Jinja EXPRESSION
    # (Templar.evaluate_expression -> Parser(state="variable")),
    # so a balanced `{{ ... }}` anywhere outside a string literal is a
    # TemplateSyntaxError and create_template_error(is_expression=True)
    # composes "Syntax error in expression." + " Template delimiters are
    # not supported in expressions." + ": " + Jinja's own parse message
    # (the message property drops the trailing period when joining the
    # cause - live-verified byte for byte vs ansible-playbook 2.19.11:
    # `when: 1 >= {{ 1 }}` and `assert: that: [a.b >= {{ x }}]` both fatal
    # "Syntax error in expression. Template delimiters are not supported
    # in expressions: expected token ':', got '}'", found via
    # chriswayg.mailcow's and rockandska.rabbitmq's own assert preflight
    # tasks, rounds 1500413/1500208, where this engine rendered the
    # delimiters away and PASSED the task).
    #
    # Returns the composed message, or nil when the conditional is fine:
    #
    #   * whole-template conditionals (`{{ x }}` and nothing else) take
    #     Ansible's legacy all-template path instead - render, then a
    #     deprecation warning when the result is not a string
    #     (live-verified: `when: "{{ 1 == 1 }}"` warns and passes), so
    #     they are excluded here exactly the way the caller's
    #     conditional_delimiters_deprecation_text detects them;
    #   * the start-and-END-delimiter shapes that are not one whole
    #     template are that same all-template path (and fail its trust
    #     check) - see #multi_span_template_conditional?, which callers
    #     must consult before this method;
    #   * a `{{ }}` inside a string literal (`that: name == '{{ x }}'`)
    #     is a CONST template Jinja parses fine - quoted spans are
    #     skipped;
    #   * the parse message is Jinja's for this shape: a balanced `{{ }}`
    #     misparses as a nested dict literal, so the parse dies at the
    #     inner `}` expecting the dict's `:`; an unclosed `{{` runs off
    #     the end of the template. `{% %}`/`{# #}` in a conditional is
    #     likewise a Jinja parse error in real, but its message is
    #     position/content-dependent and not emulated here yet.
    def self.template_delimiter_error(condition : String) : String?
      stripped = condition.strip
      return nil if all_template_conditional?(stripped)
      start = outside_quotes_open_braces_index(stripped)
      return nil unless start

      suffix = stripped.index("}}", start) ? "expected token ':', got '}'" : "unexpected end of template, expected ':'."
      "Syntax error in expression. Template delimiters are not supported in expressions: #{suffix}"
    end

    # The composed message for an expression compiled as a bare Jinja
    # EXPRESSION rather than as a conditional: the inventory `constructed`
    # plugin's compose values and keyed_groups `key` go through
    # Templar.evaluate_expression (_compose), which never takes the
    # conditional all-template path - so even a value that is ONE whole
    # `{{ }}` template is the same delimiter syntax error there (issue
    # #2807). Same Jinja parse tail as #template_delimiter_error, whose
    # all-template exclusion must not apply here. `{% %}`/`{# #}` are
    # rejected with the sentence alone: their parse message is
    # position/content-dependent and not emulated.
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

    # Ansible's create_template_error appends the delimiter sentence to
    # EVERY expression syntax error whose raw expression merely CONTAINS a
    # template start string: its gate is is_possibly_template, a
    # `{{`/`{%`/`{#` (or leading `#jinja2:` override) scan that - unlike
    # #template_delimiter_error's quote-aware pre-reject above - does not
    # skip string literals. So a conditional that fails to compile for an
    # unrelated reason still carries it: the idealista prometheus_mysqld_
    # exporter role's `... or mysqld_exporter_check|failed or "version
    # {{ v }}" not in ...` (`failed` is a test, not a filter) is real's
    # "Syntax error in expression. Template delimiters are not supported
    # in expressions: No filter named 'failed'." (issue #1907, live-verified
    # vs 2.21.6).
    #
    # The cause joins through AnsibleError.concat_message, which drops the
    # trailing "." (and spaces) before appending ": <cause>" - so the clause
    # ends "in expressions: No filter named ..." in real, not "expressions.:".
    def self.expression_syntax_error(message : String, expression : String) : String
      clause = if expression.starts_with?("#jinja2:") || expression.includes?("{{") ||
                  expression.includes?("{%") || expression.includes?("{#")
                 " Template delimiters are not supported in expressions."
               else
                 ""
               end
      "Syntax error in expression.#{clause}".rstrip(". ") + ": #{message}"
    end

    # Ansible rejects an empty (or whitespace-only) conditional outright,
    # before compiling it: _strip_conditional_handle_empty runs on the raw
    # clause AND on the all-template render's result, so `when: ''`,
    # `when: '   '` and `when: "{{ empty_var }}"` all fail the task with
    # this message (issue #2171: RedHatOfficial.rhel7_stig ends a when:
    # LIST with a bare `- ''`, which real fails the task on while this
    # evaluator ran it).
    EMPTY_CONDITIONAL_MESSAGE = "Empty conditional expressions are not allowed."

    # Real's wording for a conditional that is neither a string nor a bare
    # boolean: _normalize_and_evaluate_conditional refuses a list, dict,
    # number or datetime before compiling anything (live-verified vs
    # 2.21.6 in `assert.that` and in a constructed `groups:` entry, where
    # 2.21.6 no longer expands a list of conditions either).
    NON_STRING_CONDITIONAL_MESSAGE = "Conditional expressions must be strings."

    def self.empty_conditional?(conditional : String) : Bool
      conditional.strip.empty?
    end

    # Ansible's own all-template detection shape (the same condition the
    # conditional-as-template deprecation in executor_vars_context.cr
    # uses): delimiters wrap the WHOLE conditional and no inner `{{`
    # breaks the span. Also consulted by the changed_when:/failed_when:
    # render phase, where this shape's runtime failures take real's
    # "Error rendering template:" wording rather than the embedded span's
    # "Error rendering expression:".
    def self.all_template_conditional?(conditional : String) : Bool
      conditional.size > 4 &&
        conditional.starts_with?("{{") && conditional.ends_with?("}}") &&
        !conditional[2...-2].includes?("{{")
    end

    # Whether *conditional*'s embedded `{{ }}` spans may be rendered before
    # the expression is evaluated. Delimiters anywhere but around the WHOLE
    # clause already raise real's "Template delimiters are not supported in
    # expressions" error, so every remaining span is a string CONSTANT
    # (`when: '"{{ other }}" == "aa"'`) - and real stops rendering those
    # once ALLOW_EMBEDDED_TEMPLATES is off, leaving the constant verbatim so
    # the comparison reads the braces (live-verified vs 2.21.6, issue
    # #2948). The whole-template shape is unaffected: real still templates
    # it and still deprecates its delimiters with the feature off.
    def self.render_embedded_constants?(conditional : String) : Bool
      all_template_conditional?(conditional.strip) || AnsibleConfig.embedded_templates_enabled?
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
          if ch == '\\' && quote == '"'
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
        return true if Krikri.probe_has_side_effecting_call?(test)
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
          return true if Krikri.probe_has_side_effecting_call?(part)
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

    # The all-template arm of real's Templar.evaluate_conditional
    # (_normalize_and_evaluate_conditional): a conditional that is one whole
    # `{{ }}` span is TEMPLATED first. A non-string result IS the
    # conditional's value - real deprecates the delimiters and then insists
    # on a bool - while a string result is re-evaluated as an expression
    # (the `{{ cexpr }}` indirection real documents as always allowed).
    # Callers holding the raw delimited shape must come through here:
    # reading `{{ ... }}` as an expression instead makes every such
    # conditional a truthy non-empty string, so a falsy render ("False",
    # "0", an expression that itself evaluates false) silently passed
    # (issue #2812).
    #
    # *on_non_string* runs when the render produced a native value, BEFORE
    # the bool check, because real's delimiters deprecation precedes its
    # broken-conditional error.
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
          raise UndefinedVariableError.new("'#{name}' is undefined")
        end
        return false
      end
      if text = rendered.as_s?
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
      else                              "str"
      end
    end

    # Ansible's `is_possibly_all_template` is nothing more than
    # `_starts_and_ends_with_jinja_delimiters`, so this covers every
    # conditional there that is NOT one whole template: several `{{ }}`
    # spans (`"{{ item }} is defined and {{ item }}"`), adjacent spans
    # (`"{{ 'a' }}{{ 'b' }}"`), or a `{% %}` block (`"{% if x %}y{% endif %}"`).
    # Real renders all of them and only then trust-checks the result, so
    # they fail as UntrustedExpressionError with the undefined-reference
    # error winning when the render itself fails (live-verified vs
    # 2.21.6, issue #1826's lazyrichard.linux_join_ad_domain assert).
    # Callers must test this BEFORE #template_delimiter_error, which
    # reports these spans as the Jinja parse failure.
    #
    # Comment delimiters are left out: a `{# #}`-only conditional renders
    # to the empty string, which real fails as an empty conditional, not
    # a trust failure.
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
        if q = quote
          if escaped
            escaped = false
          elsif char == '\\' && q == '"'
            escaped = true
          elsif char == q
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

    # Whether the WHOLE condition is a single `is defined`-family test
    # (optionally over a filter chain feeding the test). The strict-
    # undefined probe declines this shape: real Ansible never fails a
    # conditional on it - the test's tolerance covers the entire chain
    # feeding it (live-verified vs 2.19.4: `when: d['missing'] is
    # defined` skips, never errors; and hwwilliams.duplicati's
    # `when: duplicati_release_url_list | list | first is defined`,
    # issue #730, likewise skips with an undefined head where the
    # probe's strict evaluation raised) - and the is-defined handlers
    # below answer the test leniently instead.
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

    # The variable names a conditional expression MENTIONS, in appearance
    # order. ansible compiles a conditional as a Jinja expression, and
    # jinja2 opens that expression's frame by resolving every name it loads
    # BEFORE any operator runs - so a name in an arm `and`/`or`
    # short-circuits is still read (live-verified against 2.21.6:
    # `when: false and ansible_hostname` prints the INJECT_FACTS_AS_VARS
    # block even though the first operand is false). This evaluator's
    # hand-rolled operator split never resolves such an arm, so this list
    # is what lets the executor trip the reads jinja2 would.
    #
    # Empty when the engine's parser rejects the text: this evaluator's
    # lenient grammar accepts shapes jinja2 does not, and the reads that
    # really happen still warn through their own resolution.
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

    # Whether an expression uses any variable as a WHOLE VALUE - a bare
    # name (a truthiness/comparison operand, a filter or test target)
    # rather than the receiver of a `.attr`/`[key]` subscript. ansible-core
    # finalizes every leaf of the container such a name resolves to inside
    # ONE templating operation, whose audit context keeps only the first
    # fact access, while a subscript resolves just that one leaf (see
    # VarSubstitutor.@@expression_op_scopes, issue #1827).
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

    # The top-level fact reads an expression makes by fetching one back
    # out of a `hostvars[...]` entry. ansible-core tags every injected
    # fact VALUE, and a hostvars entry hands that tagged value back, so
    # the access itself trips the deprecation even where the value is
    # only tested (`is defined`) or sized (live-verified vs 2.21.6:
    # `{{ hostvars[inventory_hostname]['ansible_default_ipv4'] }}`
    # prints the block). A render that never evaluates the access - a
    # dead `{% if %}`/ternary arm, an unentered loop body - stays silent
    # in real, which these callers cannot always tell: they
    # over-approximate rather than miss a warning. Only the FIRST key
    # after the host (a literal subscript or an attribute) can be named
    # statically; a chain built from a dynamic key stays silent.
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
    # silent, live-verified vs 2.21.6).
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
        # `map('extract', hostvars, <key>)` reads the fact through the
        # FILTER, so the name is a plain argument rather than a subscript
        # and the depth walk never sees it - real warns all the same, and
        # at the operation that renders the value (issue #2273:
        # nl2go.zookeeper's `groups['all'] | map('extract', hostvars,
        # 'ansible_default_ipv4')` default, whose block real prints when
        # the loop source that reads the default renders).
        if name = hostvars_extract_fact_name(expr, vars)
          reads << name
        end
        collect_hostvars_fact_reads_nested(expr, vars, reads)
        0
      when KrikriJinja::Nodes::CallExprNode
        # `hostvars.get(<host>)`: ansible's HostVars is a Mapping, so a
        # `.get()` funnels through `__getitem__` and hands back the very
        # same tagged per-host entry `hostvars[<host>]` does, and a first
        # key read out of the call's RESULT deprecates exactly like the
        # subscript spelling (live-verified vs 2.21.6:
        # macunha1.confluent_kafka's
        # `hostvars.get(zookeeper_host).ansible_all_ipv4_addresses`
        # prints the block Origin'd at the task's `host:` value, issue
        # #2337). Depth 2 is the fetched host entry, so the enclosing
        # key node names the fact.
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

    # The top-level fact a `map('extract', hostvars, <key>)` or
    # `x | extract(hostvars, <key>)` invocation reads out of each host's
    # entry, nil for any other filter invocation. `<key>` is the filter's
    # first morekeys entry, or the first element of a list spelling, so a
    # deeper path (`['ansible_default_ipv4', 'address']`) still names only
    # the tagged fact at the top. Reading the host entry itself
    # (`map('extract', hostvars)`) touches no key and warns about nothing.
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

    # Whether the hostvars entry the first-key node *entry_expr* walks
    # through can be known to exist. ansible hands back an undefined Marker
    # for a host the inventory does not carry, so no variable dict is ever
    # fetched and no tagged fact is read - `hostvars['nope']['ansible_os_family']`
    # prints nothing where the same read on a real host warns
    # (live-verified vs 2.21.6, round 29936766's scicore.slurm). A key only
    # known at render time (`hostvars[item]`) keeps the over-approximation
    # these callers are built on.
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
      # Ansible's per-access laziness applies to `when:` exactly as it
      # does to module-arg finalization (issue #422:
      # `when: BOOTSTRAP.install_tools` on a defaults dict carrying an
      # untouched `ssh.port: "{{ ansible_port }}"` sibling renders fine
      # on ansible-core 2.19.11 - live-verified): bracketing the
      # condition lets JinjaRenderer#prepare_rerender_walk DEFER such
      # nested leaves instead of failing the whole condition on them.
      # Access points keep failing a leaf that IS read: the strict probe
      # below re-renders bare references, the hand-rolled chain-head
      # fallback renders its deferred leaves strictly on attribute
      # extraction, and #force_whole_structure_leaves! still fires for
      # whole-container serializers.
      VarSubstitutor.enter_conditional_eval
      begin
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
      ensure
        VarSubstitutor.exit_conditional_eval
      end
    end

    private def self.evaluate_bracketed(condition : String, vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool, python_truthiness : Bool = false) : Bool
      # The strict-undefined PROBE (see Krikri.strict_undefined_probe_
      # message): when undefined references must raise, give the whole
      # condition one strict-engine evaluation first. This closes the
      # shapes this hand-rolled evaluator's own grammar leaves lenient -
      # a missing dict/list attribute consumed by a filter (`x.missing |
      # length`), an `is none`/`is match(...)` test on a missing
      # attribute, a ternary whose condition reads one, an `in`/`not in`
      # against one - each of which ansible-core 2.19 fails the task on
      # (live-verified matrix vs 2.19.11). The probe is strictly
      # additive: it only ever RAISES with ansible's own message; when it
      # declines (tolerated shape, short-circuited arm, engine syntax
      # gap, side-effecting lookup) the hand-rolled evaluation below
      # proceeds exactly as before.
      if raise_undefined && !Krikri.probe_has_side_effecting_call?(condition) &&
         !whole_condition_is_defined_test?(condition) &&
         (msg = Krikri.strict_undefined_probe_message(condition, vars))
        raise UndefinedVariableError.new(msg)
      end
      # A Python list-method call's runtime failure (".index('z') is not
      # in list") - the hand-rolled evaluator swallows it into the
      # undefined sentinel and the condition silently turns False; real
      # 2.19.11 fails "Task failed: Error rendering expression: 'z' is
      # not in list" (probed 2026-10-10). One strict raising evaluation
      # surfaces it; a clean pass falls through to the normal evaluation.
      if raise_undefined && condition.gsub(/'[^']*'|"[^"]*"/, " ").matches?(/\.(index|count|extend|insert|pop|remove|reverse|sort)\s*\(/)
        begin
          VariableSubstitutor::JinjaRenderer.evaluate_structured(condition, vars, strict: true)
        rescue e : KrikriJinja::TemplateError
          # indent's runtime TypeError on a non-string ("unsupported operand
          # type(s) for +=: 'NoneType' and 'str'") is Ansible's filter-plugin
          # failure, not an expression-rendering one: real 2.19 fails the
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
      TimingProfile.measure("controller.conditionals", "controller") do
        evaluate_measured(condition, vars, strict, raise_undefined, python_truthiness)
      end
    end

    # Supplies a condition's vars scope to krikri-jinja one name at a time.
    # Each name is converted with KrikriJinja.from_json_any on its first
    # read in this render and memoized for the rest of it, so a condition
    # pays for the variables it reads rather than for a converted copy of
    # every variable in scope (see the three render_engine_template call
    # sites). The conversion itself is the same one the old eager copy
    # made: no re-templating of a value's own `{{ }}` text and no fact
    # deprecations (JinjaVarResolver does both, which would change
    # results here). The memo keeps object identity stable within one
    # render, as the single eager copy did.
    private class RawVarsResolver < KrikriJinja::VariableResolver
      def initialize(@vars : Hash(String, JSON::Any))
        @memo = {} of String => KrikriJinja::AnyValue
      end

      def resolve(name : String) : KrikriJinja::AnyValue?
        if (memo = @memo[name]?)
          return memo
        end
        raw = @vars[name]?
        return nil unless raw
        @memo[name] = KrikriJinja.from_json_any(raw)
      end
    end

    # Renders *template* through the krikri-jinja default engine with the
    # vars scope supplied lazily (RawVarsResolver), mirroring what
    # KrikriJinja.render did with an eagerly converted hash. The
    # filter/test argument-validation TypeError is mapped to ansible's
    # plugin-failure exception (see EnginePluginArgumentError); *source* is
    # the expression text the template wraps, so alias names (default vs d)
    # resolve correctly.
    private def self.render_engine_template(template : String, vars : Hash(String, JSON::Any), source : String) : String
      engine = KrikriJinja.default_engine.with_host_context(JinjaHostContext.new(vars))
      engine.render_parsed(engine.parsed_template(template), resolver: RawVarsResolver.new(vars))
    rescue e : KrikriJinja::TemplateError
      if wrapped = Krikri::EnginePluginArgumentError.from_template_error(e, source)
        raise wrapped
      end
      raise e
    end

    private def self.evaluate_measured(condition : String, vars : Hash(String, JSON::Any), strict : Bool = false, raise_undefined : Bool = false, python_truthiness : Bool = false) : Bool
      # Strip whitespace, then unwrap a fully-parenthesized expression.
      # condition_to_string wraps each list-`when:` clause in parens
      # (`(a != 'x') and (b != 'y')`), and the recursion here hands each
      # `(...)` clause back to evaluate - so a bare `where os_family !=
      # 'Suse'` must be evaluated with its outer parens removed, or the
      # `(` breaks lookup/split (left operand becomes "(os_family "). Only
      # strip when the parens enclose the *entire* remaining expression.
      condition = condition.strip
      # YAML folded (`>`) / literal (`|`) block scalars put REAL newlines
      # (plus runs of indentation spaces) into when:/changed_when:/
      # failed_when:/until: strings whenever a continuation line is more
      # indented than the block's own base indentation (equal-indent lines
      # fold to single spaces, more-indented ones keep their line breaks).
      # Ansible evaluates conditions through a real Python/Jinja
      # parser where inter-token whitespace is irrelevant; this
      # hand-rolled evaluator splits on literal " and "/" or "/etc. and
      # so a newline INSIDE an operand silently mis-splits the condition
      # - `mrlesmithjr.network-tweaks`' own `(x is defined and\n  x) and
      # (item.set is defined and\n    item.set)` evaluated FALSE for every
      # loop item while Ansible ran them (round 189). Collapse every
      # whitespace run OUTSIDE string literals to a single space, before
      # any operator splitting happens.
      condition = normalize_condition_whitespace(condition)
      # A real Python/Jinja lexer tokenizes `or`/`and` as KEYWORD tokens
      # wherever they stand, so whitespace-free spellings next to
      # punctuation (`x != "Y" )or (y != "YES")`, `x)and(`, `x or(y)`)
      # are all valid - whitespace is grammar-irrelevant around them.
      # The hand-rolled evaluator splits on literal " or "/" and " only,
      # so the operands of such a condition survive into later handlers
      # unsplit, and the mssql EULA roles (dpredhat.ansible_role_mssql and
      # kyleabenson.mssql, round 5300000) had their `... != "Y" )or
      # (... != "YES")` failed_when come back True while real returns
      # False. Normalize each
      # well-formed keyword token so both sides carry a space; quoted
      # literals are left alone (a quoted 'or' is a string operand, not
      # a keyword) and a preceding WORD character always means the
      # sequence is part of an identifier (`morph`, `approved`), not a
      # keyword - Python/W3C tokenization agrees, and spaces must never
      # appear there.
      condition = normalize_boolean_operator_spacing(condition)
      condition = normalize_in_operator_spacing(condition)
      # A single call only strips ONE layer of enclosing parens. An
      # already-parenthesized when:-list item (`- (a or b)`) gets wrapped
      # in another layer by condition_to_string's per-clause `(#{clause})`
      # join, so the joined AND-operand can arrive double-wrapped
      # (`((a) or (b))`). One strip leaves a residual single layer whose
      # `or`/`and` now sit at depth 1, not 0 - both the `or` and `and`
      # top-level splits below then find nothing to split on and the
      # whole thing falls through to the truthy-string fallback (any
      # non-empty string reads as true), so `(a) or (b)` with a and b both
      # false was read as true instead of false. Found via
      # bodsch.dnsmasq's own `ensure dnsmasq.service.d is present` block,
      # whose 4-item `when:` list's last item is exactly this shape.
      condition = unwrap_all_outer_parens(condition)

      # A condition that is ENTIRELY one quoted string literal is a Jinja
      # CONSTANT (truthy iff its interior is non-empty), not an expression
      # to parse - check this BEFORE any and/or/comparison splitting, which
      # would otherwise slice on operators INSIDE the quotes and produce
      # unbalanced-quote operands ("'mariadb_version_check.rc" from
      # splitting `'mariadb_version_check.rc == 0'` on "==") that then fail
      # variable resolution under raise_undefined. Ansible reads
      # mrlesmithjr.mariadb_galera_cluster's own `changed_when: not
      # 'mariadb_version_check.rc == 0'` as exactly this constant
      # (non-empty string -> truthy -> `not` -> False -> changed=false,
      # task ok) - verified live against ansible-core 2.19.4 (ok=1
      # changed=0); this engine failed the whole task with
      # "'mariadb_version_check.rc' is undefined" (round 310053).
      #
      # "Entirely one string literal" means the first unescaped occurrence
      # of the opening quote character is the condition's LAST character -
      # NOT merely "no quote of any kind in the interior". The older,
      # narrower interior check rejected any interior quote, so a
      # double-quoted literal whose content itself uses single quotes fell
      # through and got parsed as an expression: konstruktoid.hardening's
      # resolvedconf.yml gates its apt task via `failed_when: [apt_resolved
      # is failed, not "'No package matching' in apt_resolved.msg"]`, and
      # the clause `"'No package matching' in apt_resolved.msg"` - a REAL
      # Jinja2 string literal (verified live against ansible-core 2.19.11:
      # `not "<string>"` is `not <truthy>` -> False, so this failed_when
      # never fires and the play continues; the UNQUOTED spelling `not
      # ('No package matching' in apt_resolved.msg)` DOES fail the task on
      # other messages, proving the quotes are semantic, not decoration) -
      # was instead fed to the quote-aware ` in ` splitter, which
      # (correctly) refuses to split inside quotes, found no top-level
      # " in ", and made #evaluate_in return false; the enclosing `not`
      # then flipped that to True and hard-failed a task Ansible
      # treats as ok (round 902000: krikri ok=14 failed=1 vs real
      # ok=283 failed=0).
      # The first-close-is-last-char rule still rejects genuine compound
      # conditions that merely start and end with the same quote char
      # (`'a' == 'a'`, `'x' in list`) - their first closing quote is
      # mid-string - so those keep parsing normally below.
      if condition.size >= 2 &&
         ((condition[0] == '\'' && condition[-1] == '\'') ||
         (condition[0] == '"' && condition[-1] == '"'))
        first_quote = condition[0]
        close_idx = (1...condition.size - 1).find { |i| condition[i] == first_quote && !escaped_quote_at?(condition, i) }
        if close_idx.nil?
          # The whole clause is one string literal, so the expression's own
          # VALUE is that str - and ansible-core type-checks the final value
          # of every conditional, literal or not: `when: "'a'"` fails the
          # task with "Conditional result (True) was derived from value of
          # type 'str'" (live-verified vs 2.21.6, issue #2899), the same
          # error the strict gate in #evaluate_truthiness emits for every
          # other non-bool shape. Returning the literal's truthiness here
          # without that check ran (or skipped) the task instead.
          # Deliberately only under `strict`: the nested-operand spellings
          # (`not 'rc == 0'`, an or/and operand) evaluate the literal with
          # strict: false, exactly as real Python hands those
          # sub-expressions their own non-bool value to `not`/`and`/`or`.
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!condition[1..-2].empty?, "str")
          end
          return !condition[1..-2].empty?
        end
      end

      # Compile-time filter-name validation - Jinja resolves every
      # filter name referenced ANYWHERE in the expression when it
      # COMPILES the template, before any and/or short-circuiting
      # happens (`jinja2`'s compiler raises "no filter named 'x'" as a
      # TemplateAssertionError for the whole source up front). This
      # evaluator instead discovers filters lazily while evaluating
      # operands, so an invalid name inside a clause that short-circuit
      # evaluation never reaches was silently skipped where
      # ansible-playbook hard-fails the task. jriguera.configdrive
      # (round 20014): `when: X is defined and not X is none and
      # Y|success and ...` with X undefined - the `|success` filter is
      # Ansible 1.x-only (removed from modern ansible-core),
      # Ansible fails with "Syntax error in expression: No filter named
      # 'success'.", here the first clause was already False so the
      # invalid filter was never touched and the task silently skipped.
      # The scan is quote-aware (a `|` inside a string literal - a
      # match() regex, a replace() argument - is not a filter) and
      # checks each extracted name against BOTH engines that can
      # actually resolve one (FilterEngine's dispatch and the krikri-jinja engine's
      # filter library), raising the same UnknownFilterError a reached
      # clause already raises - so the only behavior change is for
      # names that would fail the task anyway the moment they were
      # evaluated. Deliberately does NOT validate `map('name')` /
      # select('name') inner arguments: Jinja resolves those at
      # RUNTIME, not compile time, so an unreachable one is genuinely
      # never an error there.
      if chained_is_test?(condition)
        raise VariableSubstitutor::UnknownTestError.new("You cannot chain multiple tests with is")
      end
      validate_filter_names(condition, vars)

      # Compile-time TEST-name validation - the `is <test>`-side twin of
      # validate_filter_names just above, with the same justification:
      # Jinja resolves every test name in the whole expression when
      # it COMPILES the template, before any and/or short-circuiting.
      # Found via sunfoxcz.dkim (round 74502): its very first `fail:`
      # task's `when:` list is [dkim_domains is not defined,
      # dkim_domains is not list] - and Jinja2/ansible-core has NO
      # `is list` TEST (there is a `list` FILTER and an `is iterable`
      # test), so Ansible fails the task immediately with "Syntax
      # error in expression: No test named 'list'.". Here the first
      # clause was already False, short-circuit evaluation never reached
      # the invalid clause, and the role ran 6 tasks deep before failing
      # elsewhere - a completely different failure shape and point. The
      # scan reuses the quote-aware byte walk (a ` is ` inside a string
      # literal is not a test) and checks each name against the ONE set
      # of tests the evaluators can actually resolve - the krikri-jinja engine's test
      # library, which every special-cased `is` test here either registers
      # into or mirrors, plus a role-local (or playbook-adjacent)
      # `test_plugins/*.py` test, which Ansible loads on the controller
      # at template-compile time (Aisbergg.networkmanager's `value is
      # list`, round 2300110) - raising the same UnknownTestError a
      # reached clause already raises, so the only behavior change is for
      # names that would fail the task anyway the moment they were
      # evaluated.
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
        if strict && !allow_broken_conditionals?
          strict_conditional_value_type(VariableSubstitutor::JinjaRenderer.new(vars, true), condition, vars, raise_undefined)
        end
        if !condition.includes?("|") && !condition.match(/\bis\s+/)
          rendered = render_engine_template("{{ 'True' if (#{condition}) else 'False' }}",
            vars, condition)
          return rendered.strip == "True"
        end
        rendered = VariableSubstitutor::JinjaRenderer.new(vars, true).render("{{ 'True' if (#{condition}) else 'False' }}")
        return rendered.strip == "True"
      end

      # Operator precedence (matching real Python/Jinja2): `or` binds
      # loosest, then `and`, then `not` binds tightest. Splitting on the
      # LOWEST-precedence operator first and recursing into each side is
      # what makes that nest correctly - `a and b or c` splits on `or`
      # into ["a and b", "c"], and the recursive call on "a and b" then
      # finds *its own* top-level `and` and splits that in turn, giving
      # the correct `(a and b) or c` grouping.
      #
      # `not` used to be checked FIRST, before either split - a `not X
      # or Y` condition therefore never reached the `or` split at all;
      # `evaluate` matched the leading "not " and negated the ENTIRE
      # remaining string "X or Y" as one unit (`not (X or Y)` instead of
      # the correct `(not X) or Y`). Found benchmarking geerlingguy.helm:
      # "Download helm." gates on `when: not helm_check.stat.exists or
      # "{{ helm_version }}" not in helm_existing_version.stdout` - with
      # the binary not yet installed, `not helm_check.stat.exists` alone
      # is already true and Ansible's `or` short-circuits there
      # without ever evaluating the second (undefined-stdout) clause;
      # here the whole `X or Y` got negated as one blob first, discarding
      # short-circuiting entirely and evaluating false, so Download/Copy
      # were skipped outright and helm was never installed.
      #
      # Handle 'or' operator (split and evaluate any part)
      #
      # Each operand is evaluated non-strict first (`strict: false`) to
      # find out which one Python's real short-circuit `or`/`and`
      # semantics would actually RETURN - real Python doesn't coerce
      # `or`/`and` to a bool at all; it returns one specific operand's
      # own raw value unchanged (the first truthy one for `or`/first
      # falsy one for `and`, or the LAST operand if none qualify).
      # `evaluate_short_circuit_operator` re-checks ONLY that one
      # deciding operand under the ORIGINAL `strict` - matching
      # ansible-core 2.19's strict conditional-boolean requirement,
      # which applies to whatever value the whole expression actually
      # reduces to, not to each intermediate operand. Found via
      # ANXS.postgresql's own `when: postgresql_apt_key_url and
      # postgresql_apt_key_id and postgresql_install_repository` - the
      # first two operands are plain non-boolean strings (a URL and a
      # key ID), perfectly valid `and` operands in Ansible since
      # `and` never even looks at them once it reaches the FINAL truthy
      # bool (postgresql_install_repository) - passing strict: true to
      # every operand independently (the older, incorrect approach)
      # raised "Conditional result (True) was derived from value of
      # type 'str'" on the first one alone. The converse gap this same
      # naive "always false" approach had - stackhpc.systemd_networkd's
      # own `when: systemd_networkd_network or systemd_networkd_link or
      # systemd_networkd_netdev` (three EMPTY DICT defaults, all falsy)
      # - is exactly the case Ansible DOES reject: Python's `or`
      # falls through every falsy operand and returns the LAST one
      # unchanged (a dict, not a bool), which ansible-core correctly
      # fails on ("Conditionals must have a boolean result") while this
      # engine used to just coerce the whole expression to `false` and
      # keep running the gated task.
      if condition.includes?(" or ")
        parts = split_by_operator(condition, " or ")
        if split_progressed?(parts, condition)
          return evaluate_short_circuit_operator(parts, vars, strict, raise_undefined, is_or: true, python_truthiness: python_truthiness)
        end
      end

      # Handle 'and' operator (split and evaluate all parts).
      #
      # The `split_progressed?` guard is load-bearing, not defensive
      # tidiness: `includes?` sees an operator anywhere in the string,
      # but split_by_operator only splits on one at paren depth 0 outside
      # quotes. A condition whose only " and " sits inside quotes -
      # `["a", "b and c"]` - therefore came back as a single part
      # identical to the input, and this line recursed on that same
      # string until the stack blew (observed at ~104k frames deep, on a
      # real playbook). Falling through instead lets the rest of
      # evaluate/evaluate_truthiness deal with it, which terminates.
      if condition.includes?(" and ")
        parts = split_by_operator(condition, " and ")
        # Non-strict per operand - see the identical rationale on the
        # 'or' branch just above.
        if split_progressed?(parts, condition)
          return evaluate_short_circuit_operator(parts, vars, strict, raise_undefined, is_or: false, python_truthiness: python_truthiness)
        end
      end

      # Handle 'not' at the beginning - checked last (highest
      # precedence), after both boolean-operator splits above have had
      # a chance to peel off any top-level `and`/`or` first.
      # Deliberately NOT strict here: Python/Jinja's `not x` always
      # produces a real bool regardless of x's own type, so a None-typed
      # operand under `not` is exactly as safe in Ansible as under
      # crystal's existing truthy conversion - no divergence to guard.
      # The same leading-`not` check must also match the zero-space
      # spelling `not(...)` - Python/Jinja's `not` is a keyword, not a
      # callable, so `not(X)` is exactly `not (X)` and Ansible
      # evaluates it identically. Leaving it unmatched here is far worse
      # than merely mis-grouping: the `(...)` wrapper then survives
      # uneaten into every later handler, each of which slices the
      # string on operators INSIDE that wrapper. Found benchmarking
      # redhat_sap.sap_hana_deployment's own
      # `when: >- not(( sap_hana_deployment_zip_file_name is none ) or
      # (sap_hana_deployment_zip_file_name | trim == ''))` (vars: null):
      # Ansible skips the task (`is none` is True, `or` short-
      # circuits, `not True` is False), here the ` or ` inside the
      # wrapper sits at paren depth 1 so the or-split found nothing, the
      # `not ` match failed for lack of a space, and the `==` comparison
      # handler split the whole raw string into left operand
      # "not(( ... is none ) or (... | trim" and right operand "''))" -
      # failing the whole task with "''))' is undefined". The spaced
      # variant `not ((...) or (...))` already worked (the `not ` match
      # recursed into the parens, which unwrap_outer_parens then
      # unwrapped), as did every paren/quote combination WITHOUT a
      # leading no-space `not(` - `not(x is none)`, `(x | trim == '')`,
      # `((x | trim == ''))` all verified identical to
      # ansible-playbook before the fix. Deliberately NOT strict here,
      # same rationale as the `not ` branch below: Python/Jinja's `not`
      # always produces a real bool regardless of the operand's type.
      # Strip only the `not` itself, NOT the `(` with it: recursing on
      # `(rest)` hands the balanced parens to the unwrap_outer_parens
      # loop, exactly as the spaced `not (rest)` spelling already does.
      # (Consuming the paren too leaves `rest)` - a closing paren with
      # no opener - which then poisons every later split, e.g.
      # `not(x | trim == '')` recursed on "x | trim == '')" and failed
      # with "''')' is undefined" before this was caught in testing.)
      # The negated operand's own truthiness must be Python's under a
      # strict evaluation: a stored plain "False" STRING is truthy
      # there, so `not php_is_installed` with php_is_installed = "False"
      # is False, exactly as real ansible-core answers it (issue #1349).
      if condition.starts_with?("not(")
        return !evaluate(condition[3..-1].strip, vars, false, raise_undefined, python_truthiness: strict || python_truthiness)
      end
      if condition.starts_with?("not ")
        return !evaluate(condition[4..-1].strip, vars, false, raise_undefined, python_truthiness: strict || python_truthiness)
      end

      # Handle 'is version(comparison_version, operator)' - Ansible's own
      # test (ansible.builtin.version), not standard Jinja2. Must be
      # checked before the comparison-operator checks just below: the
      # operator argument itself is very often a quoted `'>='`/`'<='`
      # literal (ssh_hardening's own crypto_hostkeys.yml gates 3
      # different set_fact: tasks on `when: sshd_version is version(
      # '5.3', '>=')`-shaped conditions), and `condition.includes?(">=")`
      # would otherwise fire first, splitting the *entire* "X is
      # version('5.3', '>=')" string on that substring as if it were a
      # top-level comparison - a nonsensical parse. Previously entirely
      # unimplemented here (only the krikri-jinja engine, the separate evaluator backing
      # real template files, had a `version` test) - every one of those
      # three when: conditions evaluated false via the generic fallback,
      # so the version-appropriate host key list was never set, leaving
      # a `loop:` over a genuinely undefined variable three tasks later
      # (surfacing as `item` = the literal string "undefined").
      if version_test = condition.match(REGEX_VERSION_TEST)
        # The two call arguments cannot be captured by a naive `(.+?),(.*?)`
        # regex: the compare-to expression very often carries commas INSIDE
        # quoted strings or nested call parens (`is version(supported_
        # distros | selectattr("name", "equalto", ansible_facts['distribution'])
        # | map(attribute="min_version") | first, "<")`, dgibbs64.netdata,
        # round 812053) - the non-greedy capture cut at the FIRST comma
        # anywhere, handing the evaluator a truncated
        # compare-to (`... | selectattr("name"`) that hard-failed as "No
        # filter named 'selectattr("name"'." (Ansible evaluates the
        # same condition fine). Re-split the full argument text quote- and
        # paren-aware instead, mirroring how Jinja2 parses the test's
        # call arguments. A non-two-argument shape (single-arg, or 3+ args
        # Jinja accepts via operator defaults/kwargs) falls through to
        # the generic is-test delegation below, exactly as the old regex's
        # non-match did.
        rest = condition[version_test[0].size..].strip
        # The closing paren must be the condition's last character for this
        # handler to own the whole condition (`X is version(...) and Y`
        # falls through to the and-split instead, exactly as the old
        # end-anchored regex's non-match did).
        if rest.ends_with?(')')
          args = split_by_operator(rest[0...-1], ",")
          # Trailing kwargs (`is version('2.11', '<=', strict=True)`,
          # bodsch.icingaweb2 - round 5210000): previously any
          # non-two-argument shape fell through to the generic
          # comparison splitter, which split the WHOLE condition on the
          # `<=` INSIDE the quoted operator literal and hard-failed with
          # a nonsensical "'', strict=True)' is undefined". Python's
          # call binding fills positionals into the signature
          # (version, operator, strict, version_type) in order, so a
          # 3rd/4th positional is NOT an error - `version('2.11', '<=',
          # 'extra')` binds 'extra' as strict. A kwarg appearing BEFORE
          # a positional is a Jinja SyntaxError in real (different error
          # path, no test-plugin framing) - left falling through to the
          # legacy behavior, which still fails the task.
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

      # Handle comparison operators.
      #
      # Each candidate is routed on a TOKEN-level occurrence only
      # (#top_level_operator_index), never on `includes?`: a comparison
      # operator spelled INSIDE a filter argument's quoted string - the
      # `==` in ansible-lockdown.ubuntu24_stig's own gate
      # `ansible_facts['mounts'] | selectattr('mount', '==', m) | list |
      # length > 0` (issue #983) - matches `includes?` too, and splitting
      # there handed the evaluator the truncated chain `selectattr('mount', '`,
      # which hard-failed the task with "Syntax error in expression: No
      # filter named 'selectattr('mount', ''." (exit code 2 with 41 tasks
      # of the role never reached, against ansible's exit 0) where
      # ansible-core 2.19 evaluates the trailing `> 0` against the
      # filtered list, sees 0 elements, and simply skips. Falling through
      # to the NEXT candidate when only a quoted/nested occurrence exists
      # is what makes the trailing real comparison win.
      {"==", "!=", "<=", ">=", "<", ">"}.each do |operator|
        next unless condition.includes?(operator)
        next unless top_level_operator_index(condition, operator)
        return evaluate_comparison(condition, operator, vars, raise_undefined)
      end

      # Handle 'in' / 'not in' operator. `'x' not in list` must be checked
      # as its own token (a leading `not ` followed by ` in `), since the
      # generic `in` splitter would otherwise leave the `not` glued to the
      # left operand (`'x' not` / ` in list`) and never match. dev-sec
      # os_hardening gates tasks on `'"change_user" not in
      # os_security_users_allow'`.
      # Jinja2's `in` TEST (`x is in y` / `x is not in y`, added in
      # Jinja 2.10) is the same containment check as the `in` OPERATOR
      # spelled as a test, so it is normalized to the operator form
      # here - before the two handlers below, which would otherwise
      # split `item is not in ignore` on " not in " and hand
      # evaluate_in a left operand of "item is" ("'item is' is
      # undefined", failing the task outright). Found live benchmarking
      # devsec.hardening.os_hardening, whose user_accounts.yml gates
      # every interactive-user task on `item is not in
      # os_always_ignore_users`; verified against ansible-core
      # 2.19.4, which skips/runs exactly as the operator form does.
      condition = condition.gsub(" is not in ", " not in ").gsub(" is in ", " in ")

      # Both `in` routers below must confirm the operator actually EXISTS
      # at paren depth 0 outside quotes before routing: `includes?` sees
      # an " in " anywhere - including one inside a quoted string
      # literal, e.g. `("'x' in mylist" or false) is string` - and
      # evaluate_in's own quote-aware split then finds no depth-0
      # operator at all, returns false for "too few parts", and the
      # condition silently evaluated false (the task skipped) where
      # ansible-core evaluates the `is string` test on the
      # parenthesized or-result and RUNS the task. When
      # no real operator exists, fall through to the is-test/defined
      # handlers below instead.
      if condition.includes?(" not in ") &&
         split_progressed?(split_by_operator(condition, " not in "), condition)
        return !evaluate_in(condition.gsub(" not in ", " in "), vars, raise_undefined)
      end

      # Handle 'in' operator
      if condition.includes?(" in ") &&
         split_progressed?(split_by_operator(condition, " in "), condition)
        return evaluate_in(condition, vars, raise_undefined)
      end

      # Handle 'is defined' / 'is not defined' / 'is undefined' / 'is not
      # undefined' - Jinja2 provides both spellings (`undefined` is
      # simply `defined`'s own negation, not a distinct concept), and
      # real playbooks use both (ssh_hardening's own crypto_ciphers.yml/
      # crypto_macs.yml/crypto_kex.yml default-setting tasks are all
      # gated on `when: ssh_ciphers is undefined`, never `is not
      # defined`). Previously only "is defined"/"is not defined" were
      # recognized - an unrecognized "is undefined" fell through to the
      # generic #evaluate_truthiness path below, which doesn't
      # understand `is` tests at all and evaluated it as always falsy -
      # the task setting the real default value was silently skipped on
      # every run, leaving the variable genuinely undefined by the time
      # a template referenced it (a crash three tasks later, nowhere
      # near this one).
      #
      # A CALL on the test's left side (`lookup('vars', name) is
      # defined`, round 5250000 sscheib.openwrt_extroot's assert loop)
      # is not a variable-name existence check - gsub-ing the suffix off
      # and treating the call text as a name answered False for every
      # existing variable. A call-shaped operand falls through to the
      # bare-call delegation further down instead, whose engine render
      # answers the test on the call's real result (verified against
      # ansible-playbook 2.19.11: an existing name -> True/task runs, a
      # missing one -> False/task skips). A literal holds its own value
      # the same way: ansible hands `'a'`, `1`, `none` to the `defined`
      # test as values, so looking their text up as a variable name made
      # `'a' is defined` False where real runs the task (#2928).
      # `is not undefined` is ansible's `not (x is undefined)`, so it
      # asserts DEFINEDNESS (positive): an undefined operand must answer
      # false so the surrounding and/or short-circuits before evaluating
      # a later clause that reads the same undefined name.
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

      # Handle 'is mapping' / 'is sequence' (plus each "is not ..."
      # negation) - Jinja2's own type tests (a dict/Hash vs. a
      # list/Array), used e.g. as a defaults-sanity assert:
      # `grafana_security is mapping`. Entirely unimplemented before -
      # fell through to #evaluate_truthiness, which has no notion of
      # `is` tests at all and treated the whole "X is mapping" text as
      # an undefined variable lookup, always false - failing the assert
      # regardless of the variable's real type. `sequence` deliberately
      # does NOT match a bare String (Python/Jinja2's own `is sequence`
      # test technically would, since strings are iterable - but every
      # real playbook using this pattern means "is this a list", and
      # matching String too would make `is not sequence` wrongly reject
      # ordinary string variables).
      # 'boolean'/'number'/'string'/'integer'/'float'/'iterable' - the rest
      # of Jinja2's own type tests, alongside mapping/sequence above.
      # Found via robertdebock.bootstrap's own `bootstrap_wait_for_host is
      # boolean` assert (round 18) - entirely unimplemented before, same
      # failure mode as mapping/sequence originally were: fell through to
      # #evaluate_truthiness and always evaluated false, failing the
      # assert on every role that uses this idiom regardless of the
      # variable's real type.
      # 'true'/'false' are BOOLEAN IDENTITY tests (only real True/False
      # pass - not truthiness, P2.4); 'falsy' is !truthy (null, false,
      # 0, "", empty list/dict). 'abs' is the absolute-path test;
      # 'isnan'/'nan' the float-NaN test; 'uri'/
      # 'url' the URL-shaped-string test (P2.5/P2.6).
      {"true", "false", "falsy", "abs", "isnan", "nan", "uri", "url", "mapping", "sequence", "boolean", "number", "string", "integer", "float", "iterable", "none"}.each do |test_name|
        # Jinja2 accepts an empty call on a test (`x is sequence()`,
        # eagleusb.consul_acl, issue #724) as the same test; the "()" must
        # not be left glued to the variable name or it never resolves.
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip.rchop("()")
          return !matches_type_test?(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip.rchop("()")
          return matches_type_test?(vars, var_name, test_name)
        end
      end

      # Handle 'is failed' / 'is succeeded' / 'is success' / 'is changed'
      # / 'is skipped' (plus each "is not ..." negation) - Ansible's
      # own tests on a registered task result, reading the corresponding
      # boolean field out of its result dict. Entirely unimplemented
      # before (fell through to #evaluate_truthiness, which has no
      # notion of `is` tests at all and treated the whole "X is failed"
      # text as an undefined variable lookup - always falsy). Found via
      # ansible-community.ansible-vault's own `when: not vault_installation
      # is failed` (gating "Get installed Vault version" on the previous
      # task's own success) - always evaluated true (the `not` of a
      # falsy fallback), running the version-check command even on a
      # completely fresh host where "Check Vault installation" had
      # genuinely failed and left `.stdout` empty, producing a bogus
      # "-version" command with no vault binary in it at all.
      # "succeeded"/"success"/"successful" are the same test -
      # Ansible's own TestModule.tests maps all three (plus "failure",
      # "change", "skip" short aliases) to the same underlying checks.
      # "successful" specifically is the exact spelling `until:
      # result is successful` uses; with no matching test_name the
      # retry loop never saw a recognized test and exhausted its
      # retries regardless of the first attempt's success.
      # Ordered so a longer name is checked before any other name that's
      # merely its own prefix ("successful"/"success", "changed"/"change",
      # "skipped"/"skip") - same `includes?`+`gsub` substring-prefix trap
      # as "link_exists" vs "link" above: checking "success" first would
      # match inside "result is successful" too (`" is success"` is a
      # literal substring of `" is successful"`), and the `gsub` then only
      # strips that shorter substring, leaving a mangled var_name ("ful")
      # that never resolves - silently evaluating to false forever.
      {"failed", "failure", "succeeded", "successful", "success", "changed", "change", "skipped", "skip"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !result_field(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return result_field(vars, var_name, test_name)
        end
      end

      # Handle 'is exists' / 'is file' / 'is directory' / 'is link' /
      # 'is link_exists' (plus each "is not ..." negation) -
      # Ansible's own path-check tests. Like lookup('file', ...), these
      # always check the CONTROLLER's filesystem, never the target's -
      # matches Ansible's own behavior (these are plain os.path.*
      # wrappers running in the controller's own Python process).
      # "link_exists" MUST be checked before "link" - " is link_exists"
      # contains " is link" as a substring, so testing "link" first
      # would misfire on it (gsub(" is link", "") on "l is link_exists"
      # leaves the mangled var_name "l_exists", always undefined/false).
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

      # Handle 'is mount' (plus "is not ..." negation) - Ansible's
      # own test, real os.path.ismount(). Shells to the real
      # `mountpoint(8)` utility (util-linux, near-universal on Linux)
      # rather than hand-rolling a device/inode stat comparison, same
      # "trust a real system tool" approach dpkg_selections/subversion/
      # known_hosts already take. Runs on the CONTROLLER, same rule
      # every other path-check test here follows.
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

      # Handle 'is vault_encrypted' / 'is vaulted_file' (plus each "is
      # not ..." negation) - Ansible's own tests: vault_encrypted
      # checks a STRING value's own content; vaulted_file reads a path
      # (on the CONTROLLER) and checks its content.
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

      # Handle 'is started' / 'is finished' / 'is timedout' / 'is
      # reachable' / 'is unreachable' (plus each "is not ..." negation)
      # - Ansible's own tests on a registered result dict (the
      # `async_status:`/`wait_for_connection:` shape). Deliberately NOT
      # #result_field below - Ansible's own async_status result
      # (and this codebase's own plugins/async_status.cr) represents
      # `started:`/`finished:` as an INTEGER 0/1, not a JSON bool, and
      # #result_field's `.as_bool?` check silently returns false for
      # any non-bool field - always wrong for the actual real-world
      # shape these two tests exist to check. "reachable" inverts the
      # SAME `unreachable` field Ansible's own implementation
      # checks, not a separately-tracked "reachable" field.
      {"started", "finished", "timedout", "unreachable"}.each do |test_name|
        if condition.includes?(" is not #{test_name}")
          var_name = condition.gsub(" is not #{test_name}", "").strip
          return !async_field_truthy?(vars, var_name, test_name)
        elsif condition.includes?(" is #{test_name}")
          var_name = condition.gsub(" is #{test_name}", "").strip
          return async_field_truthy?(vars, var_name, test_name)
        end
      end
      if condition.includes?(" is not reachable")
        var_name = condition.gsub(" is not reachable", "").strip
        return async_field_truthy?(vars, var_name, "unreachable")
      elsif condition.includes?(" is reachable")
        var_name = condition.gsub(" is reachable", "").strip
        return !async_field_truthy?(vars, var_name, "unreachable")
      end

      # Handle 'is match(...)' / 'is search(...)' (plus each "is not ..."
      # negation) - Jinja2's own regex tests: match() anchors at
      # the START of the string only (Python's re.match, NOT a full-
      # string anchor - "latestXYZ" is match("latest") is still true),
      # search() matches anywhere in the string (re.search). Entirely
      # unimplemented before (fell through to #evaluate_truthiness,
      # which has no notion of `is` tests at all and treated the whole
      # "X is match(...)" text as an undefined variable lookup, always
      # falsy). Found via geerlingguy.node_exporter's own `when:
      # node_exporter_version is match("latest") or node_exporter_version
      # is not defined` (deciding whether to resolve "latest" to a real
      # release tag via the GitHub API) - always skipped, leaving
      # node_exporter_version as the literal string "latest" and
      # building a download URL for a release that doesn't exist
      # ("vlatest"/"node_exporter-latest..."), failing the download
      # outright.
      if test_match = condition.match(REGEX_MATCH_SEARCH_TEST)
        var_expr = test_match[1].strip
        negate = !test_match[2]?.nil?
        anchored = test_match[3] == "match"
        # Ansible's test signature is
        # `search(value, pattern='', ignorecase=False, multiline=False)`:
        # the pattern binds positionally OR as the named `pattern` kwarg,
        # and each flag binds either positionally (`search(p, True)`) or by
        # name. Reading the whole argument list as one expression - what
        # this did through round 29938266 - turned
        # `"nftables.socket", multiline=True` (RedHatOfficial.
        # rhel9_cis_server_l1's own `socket_file_exists.stdout_lines is
        # search("nftables.socket", multiline=True)`) into an EMPTY
        # pattern, and an empty regex matches every string: that role's
        # nftables.socket task ran where Ansible skips it, and failed with
        # "Could not find the requested service nftables.socket" (exit 2).
        positional, kwargs = split_test_call_args(test_match[4].strip)
        # The pattern argument is itself a Jinja2 expression - most often
        # a quoted literal, but just as validly a bare variable reference
        # (`is not search(adguardhome_version)`, a real
        # bcook254.adguardhome idempotency check comparing installed-
        # binary `--version` output against a `adguardhome_version` var).
        # `unquote_literal` alone only strips quotes and passes an
        # unquoted bare word through UNCHANGED as literal text - so the
        # regex became the four literal characters "adguardhome_version"
        # instead of the variable's actual value, could never match real
        # `--version` output, and `is not search(...)` was permanently
        # true - reinstalling the binary on every single warm run.
        # `evaluate_value` already resolves both cases correctly (quoted
        # literal -> its text, bare word -> variable lookup), so route
        # through it exactly like `var_expr` just below.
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

        # Ansible's regex test stringifies a non-string with Python str(),
        # so a null role default (`service_name:` in defaults/main.yml) is
        # the text "None" and matches `[A-Za-z0-9._-]+` - chameleon.docker_service's
        # `service_name is not match(...)` validation is skipped there.
        # A LIST left operand becomes Python's str(list) - repr items in
        # SINGLE quotes (`['a', 'b']`), True/False bools - not Crystal's
        # JSON-ish `["a", "b"]`/`true`/`false` to_s, so a real
        # `when: reg.stdout_lines is not search(item)` with a single-char
        # item matched in Ansible (the quote chars are in the stringified
        # list) and silently missed here, skipping work Ansible ran.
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

      # Handle 'is subset(...)' / 'is superset(...)' / 'is contains(...)'
      # (plus each "is not ..." negation) - Ansible's own tests
      # (ansible.builtin, not standard Jinja2), common in `assert:`-heavy
      # hardening roles checking one list/dict against another. Entirely
      # unimplemented before - fell through to the generic fallback
      # below, which has no notion of these test names either and always
      # evaluated the whole condition as an undefined (falsy) bare
      # variable lookup.
      if test_match = condition.match(REGEX_SUBSET_TEST)
        var_expr = test_match[1].strip
        negate = !test_match[2]?.nil?
        test_name = test_match[3]
        # `issubset`/`issuperset` - the `is*` spellings (P2.1); identical
        # semantics to the base names, so normalize before dispatch.
        test_name = {"issubset" => "subset", "issuperset" => "superset"}.fetch(test_name, test_name)
        arg_expr = test_match[4].strip

        left = resolve_test_operand(var_expr, vars)
        right = resolve_test_operand(arg_expr, vars)

        result = case test_name
                 when "subset"
                   left_arr = left.try(&.as_a?) || [] of JSON::Any
                   right_arr = right.try(&.as_a?) || [] of JSON::Any
                   left_arr.all? { |item| right_arr.includes?(item) }
                 when "superset"
                   left_arr = left.try(&.as_a?) || [] of JSON::Any
                   right_arr = right.try(&.as_a?) || [] of JSON::Any
                   right_arr.all? { |item| left_arr.includes?(item) }
                 else # "contains" - Python's `b in a` for whichever container shape *a* (left) actually is
                   case left.try(&.raw)
                   when Array
                     if l = left
                       l.as_a.includes?(right || JSON::Any.new(nil))
                     else
                       false
                     end
                   when Hash
                     if h = left
                       right.try(&.as_s?).try { |key| h.as_h.has_key?(key) } || false
                     else
                       false
                     end
                   when String
                     if st = left
                       st.as_s.includes?(right.try(&.as_s?) || right.to_s)
                     else
                       false
                     end
                   else
                     false
                   end
                 end

        return negate ? !result : result
      end

      # Generic fallback for any other Jinja2 `is [not] <test>`
      # built-in this module hasn't special-cased above (`divisibleby`,
      # `even`, `odd`, `equalto`, `sameas`, `escaped`, `callable`, etc) -
      # every specific `is` pattern already handled above (version,
      # defined/undefined, mapping/sequence/etc, match/search) returns
      # early, so reaching here with an " is "/" is not " substring means
      # a genuinely UNHANDLED test name, not a real bare-variable
      # truthiness check. Previously this fell straight into
      # #evaluate_truthiness below, which has no notion of `is` tests at
      # all - the whole condition string ("n is not divisibleby 2") was
      # looked up as if it were a literal (nonexistent) variable NAME,
      # always undefined -> nil -> false, regardless of the real
      # divisibility - not "usually wrong", ALWAYS wrong (both an even
      # and an odd operand evaluated identically to false). Found via
      # robertdebock.nomad's own `nomad_server_bootstrap_expect is not
      # divisibleby 2` assert (verifying an odd bootstrap_expect count).
      # Delegates the whole condition to krikri-jinja for its built-in
      # tests, while retaining the krikri-jinja engine fallback for Ansible-specific
      # tests that are not part of the new engine's built-in test library.
      if (match = condition.match(/\bis\s+(?:not\s+)?(\w+)/)) &&
         KrikriJinja::BUILTIN_TESTS.has_key?(match[1])
        rendered = render_engine_template("{{ (#{condition}) }}", vars, condition)
        return rendered.strip == "True"
      end
      if condition.match(REGEX_GENERIC_IS_TEST)
        rendered = VariableSubstitutor::JinjaRenderer.new(vars, true).render("{{ (#{condition}) }}")
        return rendered.strip == "True"
      end

      # Generic fallback for a bare Jinja FUNCTION CALL as the whole
      # condition (`lookup(...)`, `query(...)`, etc.) - #evaluate_value
      # has no notion of function-call syntax at all, so this fell
      # through to #evaluate_truthiness, which resolves the condition
      # text as a variable NAME/literal - the call itself was never
      # actually invoked, so its real return value never factored into
      # the truthiness at all (verified directly: `when: lookup(...)`
      # and `when: not lookup(...)` evaluated to the SAME result
      # regardless of what the lookup actually returned - proof the call
      # wasn't running, not just returning the wrong answer). Found via
      # devsec.hardening.os_hardening's own `when: not lookup('varnames',
      # '^' + item.key + '$')` (deciding whether to skip a `set_fact:`
      # for a name the user already defined, looping every OS-family
      # variable the role loads) - always treated as a no-op, so
      # `auditd_package` (and every other OS-family package/config name)
      # never got promoted from the loaded `os_vars` dict into a real
      # top-level variable, leaving `{{ auditd_package }}` to render this
      # codebase's own "undefined" sentinel and fail the role's very
      # first real task ("Unable to locate package undefined").
      #
      # Delegated to the krikri-jinja engine via an explicit boolean ternary - not just
      # rendering the raw expression, since a Jinja list/dict/string/int
      # result needs real Python truthiness applied to it, not just
      # non-empty-string-ness - rather than reimplementing every lookup
      # plugin's own return shape by hand.
      if condition =~ REGEX_BARE_CALL
        renderer = VariableSubstitutor::JinjaRenderer.new(vars, true)
        if strict && !allow_broken_conditionals?
          strict_conditional_value_type(renderer, condition, vars, raise_undefined)
        end
        rendered = renderer.render("{{ 'True' if (#{condition}) else 'False' }}")
        return rendered.strip == "True"
      end

      # Handle bare variable (truthiness check)
      evaluate_truthiness(condition, vars, strict, raise_undefined, python_truthiness)
    end

    # The engine's value for an expression with a test nested inside another
    # operator, failing the way ansible does when the operands do not fit.
    def self.nested_test_value(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      VariableSubstitutor::JinjaRenderer.evaluate_structured(expr, vars, strict: true)
    rescue e : KrikriJinja::TemplateError
      message = TestPrecedence.python_type_error(e.raw_message)
      raise UndefinedVariableError.new(message) if e.kind == KrikriJinja::ErrorKind::Undefined
      raise RenderExpressionError.new(message)
    end

    private def self.evaluate_nested_test(condition : String, vars : Hash(String, JSON::Any), strict : Bool) : Bool
      value = nested_test_value(condition, vars).try(&.raw)
      return value if value.is_a?(Bool)

      truthy, type = case value
                     when String then {!value.empty?, "str"}
                     when Int    then {value != 0, "int"}
                     when Float  then {value != 0, "float"}
                     when Array  then {!value.empty?, "list"}
                     when Hash   then {!value.empty?, "dict"}
                     else             {false, "NoneType"}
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

    # If *expr* is entirely wrapped in one matching pair of outer parens
    # (`(a and b)` or `(x == 1)`), return the inner expression with the
    # parens removed; otherwise return it unchanged. Quotes and inner
    # parens (e.g. `is version('1.4.0', '<')`) are balanced correctly, so
    # only a paren at the very start matched by one at the very end (with
    # depth returning to 0 only at the end) is stripped.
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

    # Evaluates an `or`/`and`-split condition the way real Python/Jinja2
    # actually does: `or` returns the first TRUTHY operand's own value
    # (or the LAST operand if every one is falsy); `and` returns the
    # first FALSY operand's own value (or the LAST operand if every one
    # is truthy) - neither ever coerces to a bool. Finds that deciding
    # operand via a non-strict pass (matching real short-circuiting,
    # never raising on an operand the real expression wouldn't even
    # look at), then re-evaluates ONLY that one operand under the
    # caller's real `strict` - so a non-bool deciding operand still
    # raises ConditionalBooleanError exactly where Ansible would,
    # while an operand the short-circuit never reaches is left alone
    # regardless of its own type. See the 'or' branch's own comment in
    # #evaluate_measured for the two real-host cases (ANXS.postgresql,
    # stackhpc.systemd_networkd) this reconciles.
    private def self.evaluate_short_circuit_operator(parts : Array(String), vars : Hash(String, JSON::Any), strict : Bool, raise_undefined : Bool, is_or : Bool, python_truthiness : Bool = false) : Bool
      deciding = short_circuit_deciding_operand(parts, is_or) do |part|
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
      evaluate(deciding.strip, vars, strict, raise_undefined, python_truthiness: python_truthiness)
    end

    # If *expr* is entirely one quoted string literal (after stripping
    # whitespace and any fully-enclosing parens - a `("'...")` operand
    # from a parenthesized `when:` clause arrives pre-wrapped), return
    # its raw content; otherwise nil. The content must not contain an
    # unescaped copy of the opening quote - `"a" in x` starts and ends
    # with a quote but is an expression, not one literal.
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

    # The strict boolean type check for the two `#evaluate` delegation
    # arms - the bare function-call arm (`lookup(...)`) and the ternary
    # arm (`X if c else Y`) - where real Jinja2/Python's final verdict is
    # the expression's own VALUE (`and`/`or` return an operand unchanged,
    # a ternary returns one branch), not the boolean truthiness those
    # arms used to render. ansible-core 2.19 type-checks that raw value:
    # real 2.19.11 fails the task with "Conditional result (False) was
    # derived from value of type 'str' at \"<environment variable
    # 'JAVA_VERSION'>\". Conditionals must have a boolean result." on
    # `when: lookup('env', 'JAVA_VERSION') is defined and
    # lookup('env', 'JAVA_VERSION')` with the env var unset (kaos2oak.java,
    # round 5300002: real aborted the play, this engine silently
    # skipped) - the boolean-truthiness render swallowed the str type
    # before any check could see it.
    #
    # Only a resolved STRING result is type-checked here, the verified
    # divergence shape. A genuine Bool passes untouched for every
    # caller, and a value the engine cannot resolve (Undefined) is left
    # to the arm's own existing lenient path, so the pinned bare-variable
    # shapes #evaluate_truthiness handles (int/list/dict/NoneType) stay
    # Real labels the value with its lineage origin when the engine tracks
    # one: a `lookup('env', X)` result on 2.19.11 carries the tagged origin
    # "<environment variable 'X'>" (round 5310002, kaos2oak.java re-check,
    # JAVA_VERSION unset - live probes on this machine), so the message
    # gains an ` at "<environment variable 'X'>"` clause. The other lookups
    # probed (`vars`, `file`, `pipe`) all carry a positional origin (the
    # playbook source's own `<file>:line:col`) that this engine never
    # tracks, so like every other untracked origin their message just
    # carries no `at ...` clause rather than guessing one. See
    # #strict_boolean_lineage_origin for the shapes this tracks.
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
      value = resolved.try(&.raw)
      return unless value.is_a?(String)
      if value == Krikri::OMIT_SENTINEL
        # Same Omit treatment #evaluate_truthiness gives a String result
        # (live-verified vs 2.19.11 there): the Omit wording, not a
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

    # The ` at "<origin>"` clause real 2.19.11 appends to the strict
    # boolean error when the failing value's lineage is trackable, empty
    # otherwise. Only the `lookup('env', X)` shape is emitted (verified
    # live vs 2.19.11, round 5310002: bare call, `or`-chain deciding
    # operand, and ternary branch all print "<environment variable 'X'>",
    # with the arg name single-quoted even when the condition wrote it
    # double-quoted); every other production path - including the non-env
    # lookups' positional `<file>:line:col` origin real tracks but this
    # engine has no source-position lineage for - stays clause-less, the
    # same don't-guess-an-untracked-origin rule the other untracked
    # origins have always followed.
    private def self.strict_boolean_origin_clause(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool) : String
      if origin = strict_boolean_lineage_origin(expr, vars, raise_undefined)
        return " at \"#{origin}\""
      end
      ""
    end

    # Walk *expr* down the semantics real Python/Jinja gives the failing
    # condition (ternary picks a branch value, `and`/`or` return one
    # operand's own value) looking for the bare `lookup('env', LITERAL)`
    # the final str actually came from - nil when the walk cannot attribute
    # it (non-literal arg, a structural shape this walk does not model, an
    # operand evaluation raising where real short-circuiting would never
    # have reached it). Every operand evaluation reuses the same non-strict
    # #evaluate the deciding-operand search #evaluate_short_circuit_operator
    # already performs, so the walk can only ever change the error MESSAGE
    # of a conditional the strict check has already failed, never the
    # boolean verdict itself.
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

    # The top-level `or`/`and` split of a condition as {is_or, operands}, or
    # nil when it holds no top-level boolean operator or mixes both. The
    # scan honors parens/brackets/quotes, so an operator nested inside a
    # parenthesized sub-expression (`(a or b) and c`) stays with its
    # operand instead of splitting (or vetoing) the outer chain.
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

    # True when the quote character at *index* is escaped by the
    # backslash run immediately before it. A single `text[i-1] != '\\'`
    # check is wrong for a DOUBLED backslash: in the Jinja string
    # literal `'\\'` (a two-backslash literal, deekayen.meshchat's own
    # assert round 5460365) the closing quote is preceded by one
    # backslash - but that backslash is itself the ESCAPED character
    # (`\\` decodes to one literal backslash), so the quote really does
    # close the literal. The naive check left the scanner inside the
    # string forever, so every later depth-0 operator (" not in ", " in
    # ", " and ", ...) went unfound and the whole condition fell through
    # to a bare variable lookup ("''\\' not in item.value' is
    # undefined"). Python/Jinja2's rule, matched here: a backslash
    # escapes the next character only when the run of backslashes
    # directly before it has ODD length.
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

    # Index of the FIRST occurrence of *operator* that a Jinja lexer would
    # read as an operator - one outside string literals and outside
    # bracket nesting - or nil when it only ever appears inside one.
    #
    # Why this exists (ansible-lockdown.ubuntu24_stig, issue #983): the
    # comparison routing and #evaluate_comparison both keyed on the raw
    # text, so the quoted `==` in `ansible_facts['mounts'] |
    # selectattr('mount', '==', m) | list | length > 0` was mistaken for a
    # top-level comparison. Splitting there left an unbalanced quote on
    # the left operand (`selectattr('mount', '`), which resolved as the
    # nonexistent filter of that whole name and hard-failed the task -
    # where ansible-core 2.19 splits nothing, compares the filtered
    # list's length against 0 and skips the task. Reporting the first
    # qualifying index (rather than a full split) keeps Python's own
    # "split at the first operator" reading for chained spellings.
    #
    # The scan tracks quotes and bracket depth exactly like
    # #split_by_operator, so the two can never disagree about which
    # occurrence is at token level.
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

    # Jinja2 call-argument parsing for the regex tests: positionals in
    # signature order, plus the trailing kwargs
    # (`search(pattern, multiline=True)` binds one of each).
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

    # The ignorecase/multiline arguments are read as plain `if flag:` inside
    # Ansible's test body, so Python truthiness applies to whatever they
    # resolved to - `multiline=True` is a literal bool, not a variable
    # lookup, and a stored "False" STRING is still truthy there.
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

    # Split *condition* by *operator* at bracket depth 0 outside quotes.
    # Bounded per-char operator comparison (no substring allocation) plus
    # a String::Builder accumulator, matching FilterEngine.split_chain.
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

    # Ansible's single-argument `default()` filter substitutes ONLY
    # for a genuinely UNDEFINED variable - never for a defined-but-null
    # one (Jinja2's `Undefined` type, not Python `None`) - so `x |
    # default(None) != None`, the standard "is this optional param
    # actually null" idiom, is FALSE whenever `x` exists at all, even as
    # a bare YAML null. #evaluate_value resolves a filter chain by
    # rendering it to TEXT via ExpressionEvaluator, and a null renders
    # as empty text outside a container (see VariableLookup#python_repr's
    # own note), so that "" reparsed as JSON::Any::String("") compared
    # unequal against the real nil the bare `None` literal resolves to -
    # the comparison answered exactly backwards. Found via ontic.git
    # (round 601424): its defaults/main.yml defines git_config/git_users
    # as bare nulls and every task in tasks/configure.yml is gated on
    # `... | default(None) != None`, which Ansible skips wholesale
    # but krikri ran (and then failed inside the git_users loop on
    # `'item.username' is undefined` for a None loop item Ansible
    # never reaches).
    #
    # Deliberately narrow: only fires for `==`/`!=` against the bare
    # `None`/`none` literal with the OTHER side a chain whose base is a
    # bare (non-dotted, non-indexed - a stricter subset of
    # Krikri::REGEX_BARE_VAR_REF) variable name and whose every filter
    # is a single-argument `default(...)`/`d(...)`. Resolution here
    # never round-trips through text, so null-ness survives intact, and
    # the single-arg default semantics are applied faithfully (substitute
    # only when the base name is genuinely absent from vars - verified
    # against ansible-playbook that a genuinely-undefined base
    # answers the same `None != None` false as a defined-null one).
    # Anything else - other operators, other filters, the 2-arg boolean
    # default form, exotic default arguments, a base whose own raw value
    # is still unrendered Jinja - returns nil here and falls through to
    # the unchanged generic path.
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

    # Evaluate comparison operators
    private def self.evaluate_comparison(condition : String, operator : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # Split at the operator's first TOKEN-level occurrence, not at
      # whatever String#split finds first: a quoted occurrence earlier in
      # the condition (`selectattr('mount', '==', m) | list | length > 0`,
      # issue #983) would otherwise truncate both operands mid-string,
      # leaving an unbalanced quote on the left one.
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
      when "<"
        compare_values(left, right) < 0
      when ">"
        compare_values(left, right) > 0
      when "<="
        compare_values(left, right) <= 0
      when ">="
        compare_values(left, right) >= 0
      else
        false
      end
    end

    # Dict-literal comparisons in `when:`/`assert:`/`failed_when:` clauses.
    # Jinja treats `{'a': 1} == {'a': 1}` as a full dict-literal
    # expression on each side; this evaluator's value model has no dict
    # type, so a bare dict literal fell through evaluate_value's quoted/
    # number/bool cases into the variable lookup, which tried to find a
    # variable literally named `{'a': 1, 'b': 2}` and raised
    # "'{'a': 1, 'b': 2}' is undefined" - found live via the
    # modules_data.yml benchmark's shapers assert
    # (`({"a": 1} | combine({"b": 2})) == {"a": 1, "b": 2}`), which
    # ansible-core 2.19 passes.
    #
    # The comparison is done over canonical JSON: a side that IS a dict
    # literal is parsed by #jinja_dict_to_json; the OTHER side (usually
    # a parenthesized filter chain producing a dict, e.g.
    # `x | combine({...})`) is resolved through the normal machinery -
    # which renders dict values as compact JSON strings (verified:
    # `{{ probe | combine({...}) }}` debug output) - and re-parsed. Both
    # sides parse to JSON::Any, whose #== is a deep structural compare.
    # Returns nil when either side isn't dict-shaped, leaving the
    # comparison to the generic path.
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

    # Last resort for a dict-shaped comparison the canonical-JSON path
    # couldn't settle - typically a filter-chain operand (`x | combine(
    # {...})`) whose dict RESULT renders as a Python-style repr
    # (`{'a': 1, 'b': 2}`, single quotes) rather than valid JSON, so the
    # side can't be re-parsed here and the caller would otherwise fall
    # through to the generic path, whose bare `{"a": 1, "b": 2}` literal
    # lookup then wrongly raises "'{...}' is undefined" (real bug found
    # live via modules_data.yml's shapers assert). Jinja evaluates
    # `X == Y` in a single pass with full dict/filter semantics. Use
    # krikri-jinja for expressions it supports.
    private def self.engine_dict_compare(left_expr : String, right_expr : String, operator : String, vars : Hash(String, JSON::Any)) : Bool
      expression = "#{left_expr} #{operator} #{right_expr}"
      if !expression.includes?("|") && !expression.includes?("hostvars") &&
         !expression.includes?("lookup(") && !expression.includes?("query(") && !expression.match(/\bis\s+/)
        rendered = render_engine_template("{{ 'True' if (#{expression}) else 'False' }}",
          vars, expression)
        return rendered.strip == "True"
      end
      rendered = VariableSubstitutor::JinjaRenderer.new(vars, true)
        .render("{{ 'True' if (#{expression}) else 'False' }}")
      rendered.strip == "True"
    end

    # Whether an operand expression is syntactically a dict literal
    # (`{...}` after unwrapping any enclosing parens) - cheap shape
    # check; #jinja_dict_to_json does the real parsing and returns nil
    # on anything it can't handle.
    private def self.dict_shaped?(expr : String) : Bool
      e = expr.strip
      e = unwrap_all_outer_parens(e)
      e.size >= 2 && e.starts_with?('{') && e.ends_with?('}')
    end

    # Resolves one comparison operand to canonical JSON text when it is
    # dict-shaped: a dict literal goes through #jinja_dict_to_json, any
    # other expression through #evaluate_value (whose filter-chain path
    # renders dict values as compact JSON strings). Returns nil when the
    # operand isn't dict-shaped or its rendering doesn't parse as JSON.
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
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(e)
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

    # Parses a Jinja dict literal (`{'a': 1, 'b': [1, 2], 'c': {'d': null}}`)
    # into canonical JSON text. Handles single- or double-quoted keys and
    # string values (with Jinja escape decoding), bare identifiers as
    # keys (a bare-identifier key is handled as a bare string), numbers,
    # true/false/none/null, and nested dicts/lists.
    # Returns nil for anything unparseable (the caller then falls back to
    # the generic comparison path rather than inventing a result).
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

    # Renders one Jinja dict VALUE as JSON text: nested dicts and lists
    # recurse, quoted strings decode escapes and re-emit JSON-safe,
    # numbers/bools/none pass through, anything else fails (nil).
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

    # Splits *text* on *separator* at top nesting level only - quote-,
    # brace-, and bracket-aware. Returns nil for unbalanced input.
    private def self.split_top_level(text : String, separator : Char) : Array(String)?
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
        when '}', ']'
          return nil if depth == 0
          depth -= 1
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

    # Evaluate 'in' operator
    # Resolves *left_expr* (a variable/dotted/filter-chain expression, the
    # same grammar #evaluate_value already handles) and compares it
    # against the quoted-literal *compare_to_expr* using *operator_expr*
    # (also a quoted literal, e.g. `'>='`) - see the call site above for
    # why this needs to run before the generic comparison-operator
    # checks.
    # Reads *test_name* ("failed"/"changed"/"skipped"/"succeeded"/
    # "success") off a registered task result. "succeeded"/"success"
    # aren't real result-dict keys - Ansible doesn't store a positive
    # "it worked" flag, only "failed" - so both spellings are the
    # inverse of "failed" instead. A field genuinely absent (a var that
    # isn't a registered result at all, or a task type whose result
    # never sets "skipped") defaults to false, matching Ansible's
    # own tests never raising for a missing field.
    private def self.result_field(vars : Hash(String, JSON::Any), var_name : String, test_name : String) : Bool
      # A registered-result test can subscript the registration first -
      # Stouts.openvpn's "Pack clients" gates on
      # `openvpn_clients_changed.results[index] is changed`, reading the
      # per-item changed flag out of a looped task's results list. A bare
      # `vars[var_name]?` (the previous implementation) never matches an
      # expression key, so such a when: silently evaluated false and the
      # whole task skipped while Ansible ran it. Resolve dotted/indexed
      # expressions through VariableLookup, the same way `defined?` above
      # already does.
      #
      # A filter chain, call or parenthesized sub-expression is an
      # EXPRESSION, and Ansible applies the test to its VALUE
      # (`service_start | default({}) is not changed` reads "changed" off
      # whatever the chain produced). Treated as a name, the literal text
      # never matched any variable, so result_field answered false:
      # samdoran.caddy's "reload caddy" handler - gated on exactly that
      # expression, with the service task registered as changed in check
      # mode - ran where ansible skips it, diverging the per-task result
      # and the recap counters (#2209). Resolve it structurally first,
      # the same way #matches_type_test? already does for the type tests.
      result =
        if expression_operand?(var_name)
          structured_operand_value(vars, var_name)
        elsif var_name.includes?(".") || var_name.includes?("[")
          VariableSubstitutor::VariableLookup.new(vars).resolve(var_name)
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

    # The operand of an `is defined`-family test when it is a plain
    # variable reference whose NAME the test asks about. A literal
    # (`'a'`, `1`, `none`) or a call/parenthesized expression carries a
    # VALUE, not a name; returning nil lets those fall through to the
    # engine delegation below, whose `defined` test answers on that
    # value (`'a' is defined` is True in ansible, #2928).
    private def self.defined_test_operand(condition : String, suffix : String, positive : Bool) : Tuple(String, Bool)?
      return nil unless condition.includes?(suffix)
      operand = condition.gsub(suffix, "").strip
      return nil if operand.includes?("(") || literal_operand?(operand)
      {operand, positive}
    end

    # Whether *expr* is a LITERAL written directly in the expression
    # rather than a variable reference: a quoted string, number, boolean,
    # none or list/dict literal. Ansible evaluates the literal and hands
    # its VALUE to the `is` test, so `'a' is string`, `1 is defined`,
    # `1.5 is float`, `none is none` and `true is boolean` are all True;
    # treating the operand text as a variable NAME found nothing (#2928).
    private def self.literal_operand?(expr : String) : Bool
      text = expr.strip
      return true if quoted_string_literal(text)
      return true if text.matches?(/\A[+-]?(?:\d[\d_]*(?:\.\d[\d_]*)?|\.\d[\d_]+)(?:[eE][+-]?\d+)?\z/)
      return true if text.matches?(/\A[+-]?0[xXoObB][0-9a-fA-F_]+\z/)
      return true if {"true", "false", "none", "True", "False", "None"}.includes?(text)
      container_literal?(text)
    end

    # Whether one bracket pair encloses the whole of *text*. `[1] + [2]`
    # starts and ends with brackets too, but `is` binds tighter than `+`,
    # so it must not be handed to the test as a single value.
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

    # Whether a test's operand is something other than a variable
    # reference - a filter chain (`java_version | int`), a function call
    # (`lookup('vars', item)`), a literal (`'a'`, `1`) or a parenthesized
    # sub-expression - and so has to be EVALUATED before the test can see
    # a value.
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

    # Whether *var_name* (a bare OR dotted/indexed variable reference,
    # e.g. `grafana_security.admin_user`) actually resolves to a real
    # value - `vars.has_key?(var_name)` (the previous, and still correct
    # for a BARE name, implementation) always returns false for a dotted
    # path, since no literal key containing a "." exists in `vars` -
    # `grafana_security.admin_user is not defined` therefore always
    # evaluated true regardless of whether admin_user was actually set,
    # found via cloudalchemy.grafana's own "Fail when grafana admin user
    # isn't set" task.
    private def self.defined?(vars : Hash(String, JSON::Any), var_name : String) : Bool
      # A dotted/indexed access is only defined if what it STARTS from
      # is: ansible defers the whole reference onto the base variable's
      # own value, so a base whose stored `{{ }}` bottoms out at a name
      # set nowhere answers the test undefined. Without this the dotted
      # resolution below walks a LENIENT render of that value and finds
      # the member anyway - ansibleguy.linux_users' own
      # `when: SYS_AUTH.groups is defined`, over a role default built
      # from an unset `system_auth` (issue #2394), where real skips the
      # task: the lenient render drops the failing
      # `combine(system_auth, ...)` argument, so `SYS_AUTH` still renders
      # and `.groups` still hits.
      if (base = base_variable_name(var_name)) && base != var_name && !defined?(vars, base)
        return false
      end

      resolved =
        if var_name.includes?(".") || var_name.includes?("[")
          VariableSubstitutor::VariableLookup.new(vars).resolve(var_name)
        else
          vars[var_name]?
        end
      return false unless resolved

      # A variable whose own stored value is `{{ }}` text bottoming out
      # at a name set nowhere is undefined, not defined - the same
      # distinction `JinjaRenderer.convert_var` draws for the krikri-jinja engine
      # side (see its comment for the full case). This evaluator is
      # independent of that one (see AGENTS.md - the two Jinja
      # evaluators share no implementation, so this bug class has to be
      # found and fixed once in each), so `when: phpmyadmin_mysql_
      # password is defined` answered True here even after the krikri-jinja engine
      # side started answering False, and any role gating a
      # set-the-real-default task on `is undefined` skipped it.
      #
      # The probe RENDERS the value, and real answers the test the same
      # way - by templating the name, which reads every top-level fact the
      # value names. Those reads must deprecate at the VALUE's own
      # declaration, so the value registers itself as the one being
      # re-rendered for the probe's duration (issue #2162: an included
      # vars file's two values both spelling
      # `ansible_distribution_major_version` print one block each at their
      # own line, live-verified vs 2.21.6, while krikri's hand-rolled
      # is-defined path rendered them with no Origin to attribute).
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

    # An `is defined`-family test whose left side is a FILTER CHAIN
    # rather than a bare/dotted variable name - hwwilliams.duplicati's
    # own `duplicati_release_url_list | list | first is defined`
    # (tasks/find_release.yml, issue #730) - asks about the chain's
    # RESULT, not about a variable literally named with pipes:
    # #defined?'s key lookup never matched such a name, so the
    # condition answered false and the task silently skipped where
    # Ansible ran it. Ansible applies the test to the chain's value: a
    # chain that resolves is defined; an undefined head, or `first` of
    # an empty list, collapses to undefined (false) WITHOUT erroring,
    # even under a strict task-level when: - an `is defined` guard is
    # lenient by definition.
    private def self.defined_operand?(vars : Hash(String, JSON::Any), operand : String) : Bool
      return defined?(vars, operand) unless operand.includes?("|")
      begin
        # the krikri-jinja engine's raw-value path answers definedness directly: nil when
        # the chain bottoms out at a name set nowhere, a real value
        # (even a defined null - a defined None IS defined in Jinja2)
        # when it resolves - the same distinction #evaluate_value's own
        # None handling draws.
        !VariableSubstitutor::JinjaRenderer.evaluate_structured(operand, vars).nil?
      rescue
        # the krikri-jinja engine couldn't evaluate the chain at all - fall back to the
        # hand-rolled lenient render and read its "undefined" sentinel.
        begin
          rendered = VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(operand)
          rendered != "undefined" && !rendered.empty?
        rescue
          false
        end
      end
    end

    # An `is defined`-family test is lenient only about an undefined that
    # PROPAGATES to the value it tests - one ansible's own template
    # evaluation could carry that far. An undefined CONSUMED as a subscript
    # key/index fails the task first, before the test ever runs: round
    # 29905151, jedimt.kubernetes_create_cluster's
    # `hostvars[groups['k8s_master'][0]]['loadbalancer'] is not defined`
    # hard-fails "object of type 'dict' has no attribute 'k8s_master'" where
    # answering "undefined" skipped the task and left the whole role's
    # remaining tasks running against a cluster that was never created.
    # Only strict (task-level when:/assert:) callers raise - the lenient
    # changed_when:/until: paths keep their long-standing skip.
    private def self.raise_consumed_undefined!(operand : String, vars : Hash(String, JSON::Any), resolved : Bool) : Nil
      return if resolved
      if msg = Krikri.consumed_undefined_message(operand, vars)
        raise UndefinedVariableError.new(msg)
      end
    end

    # Re-renders *value* if its raw form is still a String containing
    # `{{` - Ansible's recursive re-templating applied to whatever a
    # caller already resolved. Thin delegate to the ONE shared
    # implementation (VariableSubstitutor::Rerender).
    private def self.rerender_if_templated(vars : Hash(String, JSON::Any), value : JSON::Any?, source_expr : String? = nil) : JSON::Any?
      VariableSubstitutor::Rerender.if_templated(vars, value, source_expr)
    end

    private def self.render_raw_template_string(vars : Hash(String, JSON::Any), raw : String, source_expr : String? = nil) : String
      VariableSubstitutor::Rerender.render_raw(vars, raw, source_expr)
    end

    # Container variant of #rerender_if_templated (which only sees a
    # String's own raw form): renders an Array/Hash variable's still-
    # unrendered Jinja leaves recursively - Ansible's recursive
    # re-templating reaches every level of a container's value
    # (l3d.dotfiles round 5250154: `accounts: ["{{ myuser }}"]` compared
    # in `when: accounts != ['root']` by its literal template text,
    # running the gated task instead of skipping). Deliberately LENIENT
    # on failure, matching the filter-chain head's laziness (round
    # 952484): a leaf that bottoms out at a name set nowhere is left in
    # its raw form (defer_unresolved) rather than failing a comparison
    # that never touches it, so the untouched-undefined-sibling cases
    # live-verified vs ansible-playbook 2.19.11 keep running the task.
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

    # When this evaluation traces back to a task-level `when:`/`assert:`
    # (raise_undefined), a resolved value whose own raw form is still
    # unrendered Jinja must render STRICTLY - Ansible's recursive
    # re-templating raises the moment the value bottoms out at a name set
    # nowhere, with the innermost missing name in the message. Every other
    # caller keeps the long-standing lenient render (see Rerender.if_
    # templated): `default()`/`is defined`/never-referenced leniency is
    # correct everywhere a strict task-condition caller isn't asking.
    private def self.strict_probe_templated_value(vars : Hash(String, JSON::Any), value : JSON::Any?, raise_undefined : Bool, source_expr : String? = nil) : Nil
      return unless raise_undefined
      return unless (raw = value.try(&.raw)).is_a?(String) &&
                    (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
      return if VarSubstitutor.unsafe_root?(vars, source_expr)
      return if VarSubstitutor.verbatim_value?(vars, source_expr, raw)
      Krikri::VarSubstitutor.new(vars: vars).strict_render(raw)
      nil
    end

    # Resolves *var_name* (a bare or dotted variable reference, the same
    # grammar #evaluate_value's own dotted-access branch handles) and
    # checks whether its real JSON type matches "mapping" (Hash) or
    # "sequence" (Array only, not a bare String). Found in the audit
    # pass above, not from a real-host round: a variable whose own raw
    # value is itself unrendered Jinja (e.g. a role default computed
    # from another default) would resolve to a String here, always
    # failing `is mapping`/`is sequence` regardless of what it actually
    # renders to.
    # Resolves an `is subset(...)`/`is superset(...)`/`is contains(...)`
    # operand (either side - the value being tested, or the argument
    # inside the parens) to its real JSON::Any structure - handles a
    # quoted literal, a filter-chain expression (`|`, same
    # ExpressionEvaluator delegation #matches_type_test? uses), and a
    # bare/dotted/indexed variable reference. Does NOT parse a `[...]`
    # list literal (`is subset(['a', 'b'])`) - same pre-existing gap
    # FilterEngine's own union filter has (see its comment); real
    # playbooks almost always pass a variable here instead.
    private def self.resolve_test_operand(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      expr = expr.strip
      if (expr.starts_with?('"') && expr.ends_with?('"')) || (expr.starts_with?('\'') && expr.ends_with?('\''))
        return JSON::Any.new(decode_jinja_escapes(expr[1..-2]))
      end

      if expr.includes?("|")
        rendered = VariableSubstitutor::ExpressionEvaluator.new(vars, true).evaluate(expr)
        return Krikri.parse_json_or_python_literal(rendered)
      end

      value = if expr.includes?(".") || expr.includes?("[")
                VariableSubstitutor::VariableLookup.new(vars).resolve(expr)
              else
                vars[expr]?
              end
      rerender_if_templated(vars, value, expr)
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
      Process.run("mountpoint", ["-q", path]).success? rescue false
    end

    private def self.matches_vault_test?(vars : Hash(String, JSON::Any), var_expr : String, test_name : String) : Bool
      value = resolve_test_operand(var_expr, vars).try(&.as_s?)
      return false unless value

      if test_name == "vaulted_file"
        begin
          return Vault.encrypted?(File.read(value))
        rescue File::NotFoundError
          # Real's vaulted_file re-raises the open() OSError as its own
          # failure, so a missing path fails the task instead of reading as
          # "not vaulted" (issue #2873).
          raise TestPluginError.new(
            PluginFailure.message("test", "ansible.builtin.vaulted_file",
              "Cannot test if the file '#{value}' is a vault: " \
              "[Errno 2] No such file or directory: b'#{value}'"))
        end
      end
      Vault.encrypted?(value)
    end

    private def self.matches_urn?(vars : Hash(String, JSON::Any), var_expr : String) : Bool
      value = resolve_test_operand(var_expr, vars)
      return false unless value
      KrikriJinjaFilters.uri_test("urn", value, nil)
    end

    # `started`/`finished`/`timedout`/`unreachable` fields are a plain
    # INTEGER 0/1 in Ansible's own async_status/wait_for_connection
    # result shape (and this codebase's own plugins/async_status.cr) -
    # not a JSON bool like #result_field's own `.as_bool?` check
    # assumes. Truthy for either a real bool `true` or a non-zero
    # number, matching real Python truthiness for the values these
    # fields actually take.
    private def self.async_field_truthy?(vars : Hash(String, JSON::Any), var_name : String, field : String) : Bool
      result = vars[var_name]?
      return false unless result
      field_value = result[field]?
      return false unless field_value

      case raw = field_value.raw
      when Bool  then raw
      when Int64 then raw != 0
      else            false
      end
    end

    # Compile-time-invalid filter/test name check for the strict-undefined
    # PROBE (Krikri.strict_undefined_probe_message): true when the condition
    # carries a name the evaluators cannot resolve. ansible-core COMPILES the
    # whole template before evaluating any operand, so real fails such an
    # expression with the Syntax error wording no matter which clause would
    # have been reached first - the probe must decline (not raise an
    # undefined-value message over it) so #evaluate_measured's own
    # validate_filter_names/validate_test_names wording surfaces unchanged.
    def self.compile_time_name_error?(condition : String, vars : Hash(String, JSON::Any)) : Bool
      validate_compile_time_names(condition, vars)
      false
    rescue VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
      true
    end

    # Whether real ansible can compile *condition* at all: a name nothing
    # implements (#compile_time_name_error?) or text Jinja's parser rejects
    # (`x >= {{ y }}`, `x >=`). Either fails before any variable resolves, so
    # real prints no fact-read deprecation for the clause - chriswayg.mailcow's
    # assert preflight got an INJECT_FACTS_AS_VARS block only from krikri
    # (issue #2936). A clause wrapped in delimiters end to end is left alone:
    # real renders that shape as a template first, reading its facts. This
    # decides warnings only; error wording stays with each caller's own path.
    def self.uncompilable_clause?(condition : String, vars : Hash(String, JSON::Any)) : Bool
      return true if compile_time_name_error?(condition, vars)
      stripped = condition.strip
      return false if stripped.empty? || (stripped.starts_with?("{{") && stripped.ends_with?("}}"))
      KrikriJinja.parse_expression(stripped)
      false
    rescue KrikriJinja::TemplateError
      true
    end

    # Raises the compile-time failure for an unresolvable filter or test
    # NAME in *expression* - the shared body of the strict-undefined
    # probe's #compile_time_name_error? above and the `{{ }}`-span gate in
    # VarSubstitutor#raise_if_strict_undefined. Both need the same rule:
    # Jinja resolves every name while COMPILING the template, so a name
    # nothing implements fails the task even when the clause holding it is
    # never evaluated (`x == 'Debian' and y | nogone`, live-verified vs
    # 2.21.6). The wording is a reached name's own ("No filter named
    # 'x'." / "No test named 'x'."), leaving the caller to wrap it
    # exactly like any other compile-time name failure.
    def self.validate_compile_time_names(expression : String, vars : Hash(String, JSON::Any)) : Nil
      if chained_is_test?(expression)
        raise VariableSubstitutor::UnknownTestError.new("You cannot chain multiple tests with is")
      end
      validate_filter_names(expression, vars)
      validate_test_names(expression, vars)
    end

    # Whether *expr* chains two `is` tests with no operator between them
    # (`'x' is string is defined`), which Jinja's parser rejects with
    # "You cannot chain multiple tests with is" (live-verified vs
    # ansible-core 2.21.6, FT-014). Quote- and bracket-aware: tests inside
    # separate parenthesized operands (`(a is defined) and (b is defined)`)
    # and `is` words in strings are not chains.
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

    # Quote-aware compile-time scan for `| filtername` references - see
    # the call site in #evaluate_measured for the full motivation. Runs
    # over the condition's BYTES rather than chars: every byte this
    # scanner keys on ('|', quotes, identifier characters) is ASCII, and
    # the continuation bytes of any multi-byte UTF-8 sequence are all
    # >= 0x80, so they can never collide with an ASCII key - a
    # non-ASCII condition (a comparison against a UTF-8 literal) scans
    # correctly without any char/byte-index juggling.
    private def self.validate_filter_names(condition : String, vars : Hash(String, JSON::Any)) : Nil
      return unless condition.includes?("|")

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
            # Jinja's compiler asks ansible's loader for the name, and the
            # loader imports the whole plugins/filter package of the
            # collection that owns it BEFORE it can find (or fail to find)
            # the name - so a clause naming one of that collection's
            # filters prints the directory's deprecated module_utils import
            # lines even when no such filter exists and the clause then
            # fails (issue #2371: jtprogru.hosts' `when: host_prefix |
            # ansible.netcommon.network_in_usable(item)`, a filter netcommon
            # 8.1.0 no longer ships - real still printed its three lines).
            PythonFilterRunner.emit_collection_filter_import_deprecations([name])
            unless VariableSubstitutor::FilterEngine.known_filter_name?(name) ||
                   VariableSubstitutor::JinjaRenderer.known_filter?(name) ||
                   UnknownFilter.ensure_shared_python_filter(name, vars)
              UnknownFilter.raise_error(name)
            end
            # Resume ON the byte after the name, not one past it: when a
            # chain's filter takes no arguments the name is followed
            # DIRECTLY by the next `|` (`x|join|search(...)`), and jumping
            # past it let the loop's own `i += 1` swallow that pipe, so
            # every later link in the chain escaped this validation. Real
            # Jinja compiles the WHOLE chain and rejects every name in it
            # (vrischmann.java issue #867: `java_versions is defined and
            # ... java_versions|join|search("oracle")` with java_versions
            # undefined - the False `is defined` clause short-circuits
            # before `|search` is ever evaluated, yet ansible-core 2.19
            # still hard-fails "Syntax error in expression: No filter
            # named 'search'." while this engine silently skipped).
            i = after - 1
          end
        end
        i += 1
      end
    end

    # Reads the filter name starting at byte offset *start* (just past a
    # `|`): optional whitespace, then a Jinja identifier that may carry
    # collection-qualification dots (`community.general.lists_mergeby`,
    # `nephelaiio.plugins.sorted_get`). Returns {name, index-past-the-name}
    # for the caller to resume from, or nil when what follows the `|` is
    # not a filter name at all (end of string, another `|`, an operator
    # character).
    #
    # The name is normalized through the SAME FQCN-prefix rules
    # FilterEngine#apply dispatches under (`ansible.builtin.` always
    # stripped; `community.general.` stripped only when the bare name
    # beneath is one that engine implements; the ansible.utils family is
    # checked under its FQCN spelling, no strip) so the pre-pass and the
    # dispatch can never disagree about a collection-
    # qualified spelling the dispatch accepts - previously the scanner
    # read only up to the first dot, so an implemented
    # `community.general.lists_mergeby` in a `when:` hard-failed as the
    # nonexistent filter "community" even though the same chain inside a
    # task param ran fine. A genuinely-unknown dotted name is returned
    # whole, so the error names it as Ansible does
    # ("No filter named 'nephelaiio.plugins.sorted_get'.").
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

    # Mirrors FilterEngine#apply's own FQCN-prefix rules for the pre-pass:
    # returns the bare name when the dotted spelling is one the dispatch
    # accepts under its bare name, the full dotted name otherwise (so an
    # unknown collection filter errors under its complete FQCN, as Ansible
    # names it). *after* is the index just past the name, unchanged for a
    # bare name. The ansible.utils ipaddr family has NO entry here since
    # issue #335: the dispatch accepts only its FQCN spellings (bare
    # `ipaddr` etc. are not core filters), so the FQCN is checked whole
    # against KNOWN_FILTER_NAMES and the bare spelling stays unknown.
    # The ansible.netcommon spellings of those same names are unknown
    # whole for the same pinned release, which ships no such plugin and
    # no onward redirect either (issues #2064 and #2499).
    private def self.normalize_filter_fqcn(name : String, after : Int32) : {String, Int32}?
      return {name, after} unless name.includes?(".")

      if bare = name.lchop?("ansible.builtin.")
        return {bare, after}
      end
      if bare = name.lchop?("community.general.")
        return {bare, after} if VariableSubstitutor::FilterEngine::KNOWN_FILTER_NAMES.includes?(bare)
      end
      {name, after}
    end

    # Quote-aware byte walk over *condition* for every `is [not] <name>`
    # test use - the test-side twin of validate_filter_names above (see
    # the call site's comment for the sunfoxcz.dkim motivation). Reads
    # each name (dotted FQCN spellings allowed, `ansible.builtin.`
    # stripped like the filter pre-pass does) and checks it against the
    # shared engine environment's test library, raising
    # VariableSubstitutor::UnknownTestError ("No test named 'x'.") for
    # one nothing can resolve - exactly the names the generic
    # REGEX_GENERIC_IS_TEST engine delegation would fail on at runtime,
    # just at COMPILE time like Jinja, before short-circuiting can
    # hide them. Like the filter pre-pass, a name a role-local (or
    # playbook-adjacent) `test_plugins/*.py` defines is accepted (and
    # registered on the shared engine for the runtime delegation to find)
    # instead of hard-failing - Ansible resolves those on the controller
    # at template-compile time (Aisbergg.networkmanager's `value is
    # list`, round 2300110). An `is` with no identifier after it (`is (`,
    # end of string) is left alone for the runtime paths to interpret.
    private def self.validate_test_names(condition : String, vars : Hash(String, JSON::Any)) : Nil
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
            raise VariableSubstitutor::UnknownTestError.new("No test named '#{name}'.")
          end
          i = after
        end
        i += 1
      end
    end

    # If the bytes at offset *start* are a standalone `is` (word-
    # delimited on both sides), reads the optional `not` and the test
    # name that follows; returns {name, index-past-the-name}, or nil
    # when there is no `is`-test here (wrong word, no name after it).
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

    # Quote-aware whitespace normalization for condition strings - see
    # evaluate's own comment for the YAML folded-scalar motivation.
    # Whitespace INSIDE single/double-quoted string literals is preserved
    # byte-for-byte (a comparison against a multi-word literal is
    # unaffected); only inter-token whitespace runs are collapsed to one
    # space. Backslash escapes inside quotes don't terminate the quote.
    private def self.normalize_condition_whitespace(condition : String) : String
      # Python's str-pattern `\s` (what the real Jinja2 lexer uses to skip
      # inter-token whitespace) matches the whole Unicode whitespace class,
      # not just ASCII - so a when:/changed_when: condition carrying a
      # non-breaking space (U+00A0) between two tokens lexes fine in real
      # ansible (netzwirt.mysql-server's `when: "'mariadb' in\u00a0
      # mysql_server_package"` skipped the task), while the ASCII-only
      # guard below used to leave the NBSP in place and the literal
      # " in "/" not in " splits downstream never fired - the whole
      # condition text then fell through to the bare-variable fallback and
      # failed the task as "is undefined". Whitespace INSIDE quoted
      # literals stays byte-for-byte (the loop below is quote-aware), so
      # only the inter-token spots are widened.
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

    # Insert whitespace around JUXTAPOSED `or`/`and` keyword tokens
    # (`)or(`, `)and(`, `or(`, `or("x")`, `)or "x"`), so the literal "
    # or "/" and " paddings every downstream split relies on are always
    # present. Where NOT to touch: inside quoted literals (a quoted
    # 'or' is an operand, never a keyword), after a word-character side
    # (letters/digits/underscore on either side mean the sequence is
    # part of an identifier - `morph`, `approved`, `sort_order` - so the
    # tokenization contract `1 or 2` may not insert anything there).
    # Idempotent: re-normalizing an already-spaced copy produces it
    # unchanged, which matters because evaluate_measured recurses after
    # splitting and re-enters this whole path.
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

    # Insert whitespace around a whitespace-free `in`/`not in` operator
    # token (`'present'in item.state`): real Python/Jinja lexing treats
    # `in` as a keyword wherever it stands, so no surrounding whitespace
    # is required (caduri.ohmyzsh issue #1100's `when: "item.state is
    # not defined or 'present'in item.state"` is valid Jinja2 and
    # ansible-core 2.19.11 evaluates the membership test for every loop
    # item), but the literal " in "/" not in " paddings the in-router
    # and #evaluate_in below split on are then absent, the whole
    # condition fell through to the bare-variable fallback and failed
    # the task as "''present'in item.state' is undefined" (exit 2)
    # where Ansible ran it (exit 0). Where NOT to touch: inside quoted
    # literals (a quoted 'in' is an operand, never a keyword), after a
    # word character on the `in` side (that means the sequence is part
    # of an identifier - `print`, `min` - not a keyword), and a `not`
    # with no whitespace before its `in` (that is the identifier
    # `notin` in both Python and Jinja, never the operator pair).
    # Idempotent: re-normalizing an already-spaced copy produces it
    # unchanged, which matters because evaluate_measured recurses after
    # splitting and re-enters this whole path.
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
      # var_name may itself be a filter-chain expression, not a bare
      # variable reference - e.g. `java_version | int is number`
      # (robertdebock.java's own assert.yml, round 45). The bare
      # hash/dotted-path lookup below has no notion of a `|` filter
      # pipe at all, so `vars["java_version | int"]?` (the literal
      # string, pipe included) always misses - undefined, always
      # failing the type test regardless of what the filtered value
      # actually is. Route anything containing a filter pipe through
      # ExpressionEvaluator instead, the same "evaluate then
      # JSON.parse the result" pattern rerender_if_templated already
      # uses just above for re-rendering an already-resolved value.
      # A PARENTHESIZED sub-expression needs the same treatment -
      # `("'x' in mylist" or false) is string`: the parenthesized or short-
      # circuits to the truthy string literal itself, and `is string`
      # must see that STRING - the bare lookup below found no variable
      # named "(\"...\" or false)" and answered false, skipping a task
      # ansible-core 2.19.11 runs (live-verified).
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
                  VariableSubstitutor::VariableLookup.new(vars).resolve(var_name)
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
        # !truthy: null, false, 0, "", empty list/dict (P2.4)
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
        # Ansible's path test (os.path.isabs), not a number check -
        # live-verified: `'/etc/x' is abs` is True, `5 is abs` fails.
        path = value.as_s?
        raise "expected str, bytes or os.PathLike object, not #{value.raw.is_a?(Int64) ? "int" : value.raw.class.name.downcase}" unless path
        path.starts_with?("/")
      when "isnan", "nan"
        value.raw.is_a?(Float64) && value.raw.as(Float64).nan?
      when "uri", "url"
        # uri.py's own urlparse semantics - every string a parse accepts
        # (and `none`) answers `is uri`, while `is url` adds the
        # netloc-or-file rule (issue #3108, live-verified vs 2.21.6; the
        # old scheme://regex answered False for `'x'` where real answers
        # True). Shared with the engine-side registration.
        KrikriJinjaFilters.uri_test(test_name, value, nil)
      when "mapping"
        value.raw.is_a?(Hash)
      when "sequence"
        value.raw.is_a?(Array)
      when "boolean"
        value.raw.is_a?(Bool)
      when "number", "integer", "float"
        # Jinja2's own `number` matches both int and float; `integer`/
        # `float` are narrower Jinja2 tests for just one or the other.
        # JSON::Any stores whole numbers as Int64 and fractional ones as
        # Float64, matching Ansible's own YAML/JSON type inference.
        # A BIGINT_SENTINEL_PREFIX-marked string (an integer too wide for
        # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) tests as the int it
        # represents.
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
        # Jinja2's `none`/`null` test - real Python `None`/YAML `null`,
        # distinct from "undefined" (a key that isn't present at all).
        # Found via robertdebock.mysql's own `mysql_bind_address is not
        # none` assert (round 18) - entirely unimplemented before, same
        # failure mode every other type test here originally had: fell
        # through to #evaluate_truthiness, always false, so `is not none`
        # on a real, correctly-set string default failed the assert.
        value.raw.nil?
      else
        false
      end
    end

    # The uniform test-failure framing for every version-test validation
    # error: ansible-core wraps test exceptions as "The test plugin
    # 'ansible.builtin.<name>' failed: <inner>".
    private def self.version_test_fail(test_name : String, inner : String) : NoReturn
      text = PluginFailure.message("test", "ansible.builtin.#{test_name}", inner)
      _, cause = PluginFailure.split_chain(text)
      raise TestPluginError.new(text, cause)
    end

    private def self.evaluate_version_test(left_expr : String, test_name : String, positional : Array(String), kwargs : Hash(String, String), vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # ansible-core 2.19.11's version_compare validation order, each
      # message byte-pinned against the live engine: unknown kwargs,
      # binding conflicts, missing version, the strict/version_type
      # mutual exclusion, empty operands, the version-type map, the
      # operator map, and only then the comparison itself.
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
      # Positionals past the operator bind to strict/version_type, in
      # signature order - `version('2.11', '<=', 'extra')` really does
      # treat 'extra' as strict (live-verified: condition true).
      strict_expr = positional[2]?
      version_type_expr = positional[3]?
      if positional.size > 4
        version_test_fail(test_name, "version_compare() takes from 2 to 5 positional arguments but #{positional.size + 1} were given")
      end
      strict_expr = kwargs["strict"] if kwargs.has_key?("strict") && !strict_expr
      version_type_expr = kwargs["version_type"] if kwargs.has_key?("version_type") && !version_type_expr

      resolve_arg = ->(expr : String) : JSON::Any {
        if quoted_literal?(expr)
          JSON::Any.new(unquote_literal(expr))
        elsif expr == "True" || expr == "False" || expr == "None"
          JSON::Any.new(expr == "True" ? true : (expr == "False" ? false : nil))
        else
          # evaluate_value returns a union of scalar/list values, not
          # JSON::Any - re-wrap it for the truthiness helpers below.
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

      left_value = evaluate_value(left_expr.strip, vars, raise_undefined)
      # ansible hands the operand to `to_text()`, which for a container is
      # Python's `str()`: the bare `ansible_version` magic-var dict comes
      # out as its own repr and the LooseVersion comparison then dies on
      # the mixed components (timorunge.sssd's `update_cache:` gate,
      # "Version comparison failed: '<' not supported between instances of
      # 'str' and 'int'", live-verified vs 2.21.6). Stringifying it as
      # compact JSON instead left this comparison answering a branch and
      # running tasks Ansible never reached.
      left = if (resolved = resolve_json(left_expr, vars)) && (resolved.raw.is_a?(Hash) || resolved.raw.is_a?(Array))
               ResultDisplay.python_repr(resolved)
             else
               left_value.to_s
             end
      if left_value.nil? || left.empty?
        version_test_fail(test_name, "Input version value cannot be empty")
      end
      compare_to_raw = compare_to_expr.try(&.strip)
      if compare_to_raw.nil?
        version_test_fail(test_name, "version_compare() missing 1 required positional argument: 'version'")
      end
      compare_to = resolve_arg.call(compare_to_raw)
      if compare_to.raw.nil? || compare_to.to_s.empty?
        version_test_fail(test_name, "Version parameter to compare against cannot be empty")
      end

      mode = "loose"
      if (strict_resolved = strict_value) && strict_given && python_truthy?(strict_resolved)
        mode = "strict"
      elsif (version_type_resolved = version_type_value) && version_type_given
        vt = version_type_resolved.to_s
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

      # The operator map is validated AFTER the version-type selection
      # (an invalid version_type wins over an invalid operator, as in
      # real's own ordering).
      op_map = {
        "==" => "eq", "=" => "eq", "eq" => "eq",
        "<" => "lt", "lt" => "lt",
        "<=" => "le", "le" => "le",
        ">" => "gt", "gt" => "gt",
        ">=" => "ge", "ge" => "ge",
        "!=" => "ne", "<>" => "ne", "ne" => "ne",
      }
      # The operator is always spelled inline (quoted literal or bare
      # identifier like `ge`) - resolve a quoted literal but never treat
      # a bare word as a variable reference.
      op_text = quoted_literal?(operator_expr.strip) ? unquote_literal(operator_expr.strip) : operator_expr.strip
      op = op_map[op_text]?
      unless op
        version_test_fail(test_name, "Invalid operator type (#{op_text}). Must be one of '==', '=', 'eq', '<', 'lt', '<=', 'le', '>', 'gt', '>=', 'ge', '!=', '<>', 'ne'")
      end

      cmp = case mode
            when "strict" then VariableSubstitutor::FilterCore.strict_version_cmp(left, compare_to.to_s)
            when "semver" then VariableSubstitutor::FilterCore.semver_cmp(left, compare_to.to_s)
            when "pep440" then VariableSubstitutor::FilterCore.pep440_cmp(left, compare_to.to_s)
            else               VariableSubstitutor::FilterCore.loose_version_cmp(left, compare_to.to_s)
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
      # Everything FilterCore's comparison cores raise arrives wrapped
      # in Ansible's own "Version comparison failed: ..." framing.
      version_test_fail(test_name, "Version comparison failed: #{ex.message}")
    end

    # Python truthiness for a resolved kwarg value (None/False/0/"" are
    # falsy, everything else truthy) - `strict=""` really does select
    # StrictVersion in real, because the test's body is a plain `if
    # strict:`, not Ansible's boolean() coercion.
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

    # Decodes Jinja2/Python string-literal escape sequences inside a
    # quoted literal's interior - Jinja's lexer decodes \n, \t,
    # \\, \', \", \x##, \u#### (and friends) when it tokenizes a string
    # literal in an EXPRESSION context, so a when:/assert:/failed_when:
    # clause like
    #   out.stdout == 'line-one\nline-two'
    # (the \n arriving as literal two characters - a plain YAML scalar
    # keeps backslash-n verbatim) compares against a real newline and
    # passes. Previously the interior was returned verbatim, so the
    # right-hand side held literal backslash-n and every such
    # comparison evaluated false while ansible-core 2.19 passed
    # (found live via the modules_systems.yml benchmark's payload
    # byte-diff assert). Only escape sequences Jinja's own STRING
    # lexer honors are decoded; unknown backslash sequences are kept
    # literally (lenient, same posture as LineEditor's backref-template
    # expander - real Python raises "bad escape" there).
    private def self.decode_jinja_escapes(text : String) : String
      return text unless text.includes?('\\')

      String.build do |buf|
        i = 0
        while i < text.size
          char = text[i]
          if char != '\\' || i + 1 >= text.size
            buf << char
            i += 1
            next
          end

          case text[i + 1]
          when '\\' then buf << '\\'
          when '\'' then buf << '\''
          when '"'  then buf << '"'
          when 'n'  then buf << '\n'
          when 't'  then buf << '\t'
          when 'r'  then buf << '\r'
          when 'a'  then buf << '\a'
          when 'b'  then buf << '\b'
          when 'f'  then buf << '\f'
          when 'v'  then buf << '\v'
          when 'x'
            if i + 3 < text.size && text[i + 2].hex? && text[i + 3].hex?
              buf << (text[i + 2].to_i(16) * 16 + text[i + 3].to_i(16)).chr
              i += 4
              next
            end
            buf << '\\'
            buf << 'x'
          when 'u'
            hex = text[(i + 2)..].chars.first(4)
            if hex.size == 4 && hex.all?(&.hex?)
              buf << (hex.join.to_i(16)).chr
              i += 6
              next
            end
            buf << '\\'
            buf << 'u'
          else
            buf << '\\'
            buf << text[i + 1]
          end
          i += 2
        end
      end
    end

    # Loose-version comparison delegated to FilterCore (shared with the
    # krikri-jinja filters) with the test-plugin framing around its error.
    private def self.compare_versions(a : String, b : String, test_name : String) : Int32
      VariableSubstitutor::FilterCore.loose_version_cmp(a, b)
    rescue ex : VariableSubstitutor::FilterCore::VersionCompareError
      text = PluginFailure.message("test", "ansible.builtin.#{test_name}",
        "Version comparison failed: #{ex.message}")
      _, cause = PluginFailure.split_chain(text)
      raise TestPluginError.new(text, cause)
    end

    private def self.evaluate_in(condition : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false) : Bool
      # #split_by_operator (already used above for and/or) is quote- and
      # paren-depth-aware; a plain `condition.split(" in ", 2)` is not,
      # so a quoted literal that happens to contain the word "in" as
      # its own word - `'already in peer list' not in probe2.stdout`,
      # a real geerlingguy.glusterfs-cluster peer-probe idempotency
      # check (`gluster peer probe` prints exactly that phrase for an
      # already-probed peer) - split at the FIRST " in " it found,
      # which was the one INSIDE the quoted string ("already[ in ]peer
      # list"), not the real `in` operator - producing a nonsensical
      # item/container pair and silently evaluating changed_when as
      # true on every single run, never converging.
      parts = split_by_operator(condition, " in ")
      return false if parts.size < 2

      item_expr = parts[0].strip
      container_expr = parts[1..].join(" in ").strip

      # A Hash-valued container - most commonly the `vars` magic
      # variable itself (`item.var_name not in vars`,
      # inmotionhosting.monit's own "Remove nonexistent services" task)
      # - needs a real KEY-membership test. #evaluate_value's own return
      # union has no Hash case at all, so a Hash falls through to
      # #json_any_to_value's `else -> value.to_s` branch below and gets
      # stringified into one big compact-JSON dump; the generic
      # `container.includes?(item.to_s)` string branch then does a raw
      # SUBSTRING search over that whole dump instead of a key lookup -
      # spuriously true whenever the substring happens to appear
      # ANYWHERE inside another variable's own value, not just as a key.
      # Found live: `monitored_services` (itself one of the vars in
      # scope) holds the literal string "apache_daemon" nested inside
      # it, so `'apache_daemon' in vars` substring-matched the whole
      # vars-dump text and came back true even though "apache_daemon"
      # is not itself a variable name - inverting `not in vars` to
      # false and leaving the service in the list instead of removing
      # it, so a later task's template referencing the (genuinely
      # undefined) `apache_daemon` variable failed outright where
      # Ansible had already filtered it out.
      if (resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(container_expr)) && resolved.raw.is_a?(Hash)
        item = evaluate_value(item_expr, vars, raise_undefined)
        return resolved.raw.as(Hash).has_key?(item.to_s)
      end

      # Jinja2 evaluates `x in y` as `y.__contains__(x)` with the
      # LEFT operand evaluated first - the ordering below keeps that,
      # and the rescue only reshapes the failure message for one
      # specific case: a plain-STRING container. A Python
      # str.__contains__ requires its argument to itself be a `str` -
      # an Undefined marker isn't one (Jinja2 defers the undefined
      # raise to force time, so the marker object reaches __contains__
      # intact) - so Ansible hard-fails the task with Python's own
      # TypeError text ("'in <string>' requires string as left operand,
      # not UndefinedMarker") rather than the generic "'node_1' is
      # undefined" the strict raise below used to surface first
      # (`when: node_1 in
      # hostvars[inventory_hostname]['ansible_nodename']` with `node_1`
      # never defined). That TypeError is ansible's RenderExpressionError,
      # so every clause boundary words it "Error rendering expression:"
      # (issue #3229: acikogun.winit's `go_rmt_ver.content not in
      # go_local_ver.stdout | default('notinstalled')` in check mode).
      # Deliberately NOT widened to the undefined-in-*list* path
      # (list.__contains__ compares by equality and returns False for an
      # Undefined without raising - Ansible skips such a task) or to any
      # raise_undefined=false (lenient) caller: both keep their existing
      # behavior untouched.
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

      # A container Python cannot iterate at all raises TypeError instead
      # of answering: real ansible fails the clause with "Error rendering
      # expression: argument of type 'NoneType' is not iterable"
      # (live-verified vs 2.21.6 for null, int, float, bool variables and
      # a `none` literal). The `false` arm below answered instead, which
      # turned `not in` into a silent true and ran a task real dies on:
      # issue #1911, srikalyan.docker's `regex_search` over an empty
      # stdout stores null, then `... not in docker_compose_current_version`
      # ran where ansible's clause failed. Only strict (task-level
      # when:/assert:/changed_when:/failed_when:) callers raise; the
      # lenient ternary/inventory-filter fallbacks keep their
      # long-standing false, the same split as
      # #raise_consumed_undefined!.
      if raise_undefined && !iterable_container?(container)
        raise RenderExpressionError.new(
          "argument of type '#{container_type_name(container_expr, vars, container)}' is not iterable")
      end

      # Check if item is in container (string or array). Every array
      # value this evaluator ever produces - whether from a literal
      # `[0, 3, 4]` or a real variable - is Array(String), since
      # evaluate_value/json_any_to_value both stringify every element
      # (Array(String) is the only array shape this method's own return
      # type allows). `item` itself, though, keeps its real type (an
      # Int64 for something like a registered command's `.rc`) - so
      # comparing it against the container unstringified
      # (`container.includes?(item)`) compared an Int64 against String
      # elements, which Crystal's `==` never treats as equal, so
      # membership always came back false. `failed_when: result.rc not
      # in [0, 3, 4]` (openstack.ansible-hardening's own kdump-service
      # check, "not in" is `!evaluate_in`) therefore always evaluated
      # true regardless of the real rc, hard-failing a task
      # Ansible treats as a legitimate rc=3/4 success and halting the
      # rest of the play for that host.
      if container.is_a?(String)
        container.includes?(item.to_s)
      elsif container.is_a?(Array)
        # Python's list membership compares with ==, so a numeric item
        # matches its element by VALUE: `5|float in [3, 3.0, 4, 4.0, 5, 5.1]`
        # is true because 5.0 == 5. The elements are stringified ("5"),
        # so the plain string compare misses "5.0" - a bare `when:` with
        # that expression ran a task Ansible skips.
        #
        # But stringification ALSO erased each element's original type,
        # and Python's == never crosses the str/number boundary: `8 in
        # ["7", "8"]` is False in real Jinja2 (int 8 != str "8"), while
        # the all-strings compare below answered True. bodsch.php's own
        # prepare.yml asserts exactly that shape (`php_version | int not
        # in ["7", "8"]` - an assert Ansible passes, this engine
        # fatals). Where the container's real element types are still
        # recoverable (the structured Jinja path evaluates the same
        # expression to typed values), compare against the TYPED
        # elements with Python's own equality rules - authoritative
        # when available, so a non-match is NOT re-checked against the
        # stringified view (which would re-match int 8 against "8").
        # Anything the structured path can't type keeps the
        # pre-existing stringified compare below, so the rc/float
        # cases above stay answered the way they always were.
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

    # Python's `in` calls the container's __contains__, so only a str,
    # list, tuple, dict (or other sequence/mapping) answers at all;
    # None/int/float/bool raise TypeError before any comparison happens.
    private def self.iterable_container?(container : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      container.is_a?(String) || container.is_a?(Array)
    end

    # The type name Python's TypeError prints for a non-iterable `in`
    # container. Ansible's yaml loader tags the scalars it read from a
    # file (`_AnsibleTaggedInt`/`_AnsibleTaggedFloat`), while a literal
    # in the clause and a gathered fact arrive untagged (plain
    # `int`/`float`) - live-verified vs 2.21.6 across all four, so the
    # name comes from the container's own stored value when the operand
    # is a plain reference and from the evaluated type otherwise.
    private def self.container_type_name(container_expr : String,
                                         vars : Hash(String, JSON::Any),
                                         container : String | Int64 | Float64 | Bool | Nil | Array(String)) : String
      if (resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(container_expr))
        case raw = resolved.raw
        when Nil, Bool, Int64, Float64
          return Krikri.python_scalar_type_name(JSON::Any.new(raw))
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

    # The container of an `in`/`not in` test, re-evaluated STRUCTURALLY
    # (typed JSON::Any elements) instead of this evaluator's own
    # stringified Array(String) view. Returns nil whenever the typed
    # view is unavailable or untrustworthy - a structured evaluation
    # failure, a non-list result, a list holding a nested list/dict
    # (this evaluator's value model has no structural == to compare a
    # membership item against), or an element that is still unrendered
    # Jinja (the structured path does not perform Ansible's recursive
    # re-templating of a variable's own value, so comparing such an
    # element raw would test the literal template text) - and the
    # caller keeps its pre-existing stringified comparison.
    private def self.typed_membership_elements(container_expr : String, vars : Hash(String, JSON::Any)) : Array(JSON::Any)?
      # A lookup runs real side effects; the stringified view above has
      # already evaluated the container once, so a second full
      # evaluation here would run them twice.
      return nil if container_expr.includes?("lookup(") || container_expr.includes?("query(")

      typed = structured_value_or_nil do
        VariableSubstitutor::ExpressionEvaluator.new(vars).evaluate_structured(container_expr)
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

    # Python's own `==` semantics for one `in`-list membership check: a
    # str never equals a number or bool (`8 == "8"` is False - the
    # assert bodsch.php's prepare.yml gates its php-version sanity on,
    # which the stringified compare wrongly matched), numbers compare
    # across int/float by value (`8 == 8.0` is True), and bool is
    # Python's int subclass (`True == 1`). None only equals None.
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

    # Ansible's own escape hatch for the strict-boolean-conditional
    # rule it introduced in 2.19; this project's benchmark harness has
    # set it on the real-Ansible side since round 20, so honouring it
    # here keeps both engines comparable under the same environment.
    @@broken_conditionals_warned = false
    # Where the one-time warning goes. STDERR in production; a test swaps in
    # a buffer to count how many times it prints.
    class_property broken_conditionals_warning_io : IO = STDERR
    # Parsed once per process: this predicate runs on hot conditional
    # paths (every strict check), and ENV cannot change mid-process in
    # the engine. Tests that flip the variable must also reset this
    # cache (see ConditionalEvaluator.reset_broken_conditionals_cache_for_test).
    @@broken_conditionals_cached : Bool? = nil

    # Race-free for the reason the regex cache is (see cached_regex): one OS
    # thread, and no fiber switch between the `warned` test and its set. So
    # the warning prints exactly once per process, and the flag is already
    # set if the write below yields, so a fiber that interleaves there cannot
    # print a second copy. Two fibers that both miss the parsed cache
    # compute the same boolean from ENV, so the cache write is harmless too.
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

    # Test-only: forget that the warning already printed, so a test can
    # observe the first print again. Does not touch the parsed-value cache.
    def self.reset_broken_conditionals_warning_for_test : Nil
      @@broken_conditionals_warned = false
    end

    # Evaluate truthiness of a value. *python_truthiness* selects real
    # Python/Jinja string truthiness (see the String case below).
    private def self.evaluate_truthiness(condition : String, vars : Hash(String, JSON::Any), strict : Bool = false, raise_undefined : Bool = false, python_truthiness : Bool = false) : Bool
      # Ansible/Python `bool([])` and `bool({})` are both False -
      # but #evaluate_value's own return union (String | Int64 | Bool |
      # Nil | Array(String)) has no Hash case at all (an empty Hash's
      # own #to_s, "{}", is a non-empty STRING - always truthy under the
      # String case below) and every Array collapses to Array(String)
      # with no truthiness case in the `case` below either (silently
      # falling through to the unconditional `else -> true`). Checked
      # directly against the resolved JSON::Any (VariableLookup#resolve,
      # the same simple/dotted/indexed resolver {{ }} substitution
      # already uses) before ever going through that lossy conversion.
      # Found in the audit pass following the krikri-jinja engine `Value#truthy?`
      # fix (same bug class - empty-container truthiness - in a
      # completely separate, hand-rolled evaluator this codebase also
      # maintains): `when: my_list` with `my_list: []` (or `my_dict:
      # {}`) always ran the task, verified directly against real
      # Python's own `bool([])`/`bool({})`.
      # Real renders the deciding container's own stored template text
      # (each lazily-templated item/value) at conditional-decision time,
      # so an undefined reference inside a list's item surfaces there:
      # ansible-core 2.19 fails the task with
      # "Task failed: Error while evaluating conditional: 'sudoer' is
      # undefined" (issue #218, arnobirchler.docker's
      # `docker_users: ["{{ sudoer }}"]` under a bare
      # `when: docker_users`), not with the container-type
      # ConditionalBooleanError this engine used to raise straight off
      # the unrendered raw shape (with `sudoer` defined both engines
      # already agree on that container-type error). Rendering only
      # decides raise-vs-pass; the rendered values are discarded -
      # per-item rendering never changes a container's own length or
      # type, so the decision below stays on the raw shape, and
      # execution-resolved leaves keep their never-rerendered gate.
      if resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(condition)
        case raw = resolved.raw
        when Hash
          render_container_leaves_strictly(resolved, vars)
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!raw.empty?, "dict")
          end
          return !raw.empty?
        when Array
          render_container_leaves_strictly(resolved, vars)
          if strict && !allow_broken_conditionals?
            raise ConditionalBooleanError.for_result(!raw.empty?, "list")
          end
          return !raw.empty?
        end
      end

      value = evaluate_value(condition, vars, raise_undefined, strict)

      # ansible-core 2.19 requires a conditional to end in a REAL
      # boolean: anything else fails the task with "Conditional result
      # (X) was derived from value of type 'T'. Conditionals must have a
      # boolean result." - even the very common bare-truthy-variable
      # idiom (`when: some_string`, `when: some_int`). Differentialed
      # over six shapes against 2.19.4: only a genuine bool passes.
      #
      # `ANSIBLE_ALLOW_BROKEN_CONDITIONALS` turns it back off, exactly as
      # it does there - which is also what keeps this project's own
      # benchmark harness comparable, since it has set that variable for
      # the real-Ansible side since round 20.
      if strict && !allow_broken_conditionals?
        case raw_value = value
        when Bool
          # The only shape Ansible accepts.
        when String
          # "undefined" is this codebase's own unresolved-lookup
          # sentinel, reported below as the NoneType it stands for.
          #
          # A raw value of exactly "True"/"False" is this codebase's own
          # string rendering of a variable whose ENTIRE value is a `{{
          # boolean-expression }}` (e.g. jdauphant.dns's own
          # `dns_forced_in_dhclientconf: "{{ansible_os_family == 'Debian'
          # or ansible_os_family == 'Redhat'}}"`, used bare or combined
          # via `and` in a when:). Ansible's Jinja2-native templating
          # preserves the boolean TYPE all the way through variable
          # storage for a whole-value template like this, so `when:
          # dns_forced_in_dhclientconf` never sees anything but a real
          # bool there; this codebase's string-based substitution loses
          # that typing, rendering the SAME semantic value as the text
          # "True" instead - previously indistinguishable from a
          # genuinely non-boolean string (`when: some_string_var`, which
          # Ansible DOES correctly reject under ansible-core 2.19's
          # strict conditional-boolean requirement) and always raised,
          # even for the common bare-variable idiom, not just the `and`
          # case found benchmarking jdauphant.dns.
          #
          # The carve-out now only covers values that reach this gate
          # ALREADY stringified (an earlier pipeline stage rendered the
          # template before the conditional ever saw it) - a bare
          # variable whose stored value is still raw `{{ }}` template
          # text gets its result type recovered structurally first (see
          # #strict_typed_whole_span_value in #evaluate_value's
          # bare-variable branch), so a template whose expression
          # genuinely yields a string raises there instead of slipping
          # through here (issue #73).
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

      # Python's `bool()` of a CONTAINER is its emptiness, but
      # #evaluate_value's own return union carries a list only as
      # Array(String) - with no truthiness arm in the `case` below, so it
      # fell through to the unconditional `else -> true` - and cannot
      # carry a Hash at all: an empty one stringifies to the text "{}",
      # which the String arm reads as truthy. Both shapes therefore
      # answered "truthy" for an EMPTY result, so `not (x | selectattr(
      # 'image', 'defined'))` over a list of plain image-name strings (real
      # Jinja2's selection stays an empty list, and Python's `not []` is
      # True) skipped the task real runs - issue #2409's
      # ikke_t.podman_container_systemd "Convert container_image_list to
      # new form". Sits AFTER the strict boolean-type gate above, which
      # keeps owning real's container-type error for a bare `when: []`.
      if value.is_a?(Array)
        return !value.empty?
      end
      # A Hash result needs its TYPE recovered structurally, not guessed
      # from the text: a string-PRODUCING filter can legitimately render
      # "{}" (`x | to_json`) and real Jinja keeps that a truthy str.
      if value == "{}" && (container = structural_container_value(condition, vars))
        return container_python_truthy?(container)
      end

      case value
      when Bool
        value
      when String
        # An Omit result can never legitimately truthify a conditional:
        # ansible-core 2.19 fails the task with "A template was resolved
        # to an Omit scalar." when a when:/changed_when:/failed_when:
        # condition resolves to the omit sentinel (live-verified matrix
        # vs 2.19.11, `d.missing | default(omit)` in both contexts).
        # Checked before the strict boolean-type gate so the Omit error -
        # not a generic type error - is what the task reports.
        if value == Krikri::OMIT_SENTINEL
          raise ConditionalBooleanError.omit_scalar
        end
        # "undefined" - this codebase's own sentinel for an unresolved
        # lookup/filter result (e.g. `regex_search()`'s own "no match"
        # return, per its own doc comment) - must be FALSY here, matching
        # Jinja2's `Undefined`/Python's `None` (`bool(None)` is
        # False). Found via robertdebock.mount's own handler condition
        # `when: mount_requests | regex_search("swap")`: no "swap"
        # anywhere in `mount_requests` correctly produced the "undefined"
        # sentinel, but this String case only special-cased "false"/
        # "False" - a non-empty, not-literally-"false" string is truthy
        # by the general rule, so the handler fired unconditionally
        # regardless of whether `mount_requests` actually mentioned swap.
        if strict && value == "undefined"
          raise ConditionalBooleanError.for_result(false, "NoneType")
        end
        if python_truthiness
          # Real Python/Jinja truthiness: EVERY non-empty string is
          # truthy, the literal text "False"/"false" included - only
          # this engine's own unresolved-lookup sentinel stands for
          # None/Undefined and is falsy. `not php_is_installed` with
          # php_is_installed = "False" (a genuine str: ansible keeps a
          # block-tag set_fact template's rendered text a str, issue
          # #469) is False in real ansible-core and was True here, which
          # let idealista.php_role's install block run where ansible
          # fails the strict-conditional check (issue #1349).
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

    # Strictly renders every template-bearing string leaf of a resolved
    # container *resolved* (item of a list, value of a dict, recursively),
    # the way real renders the deciding value when a bare `when:` reaches
    # it. The rendered values are discarded - a leaf render that CONSUMED
    # an undefined reference raises (its UndefinedVariableError propagates
    # to the caller, so the task fails with real's
    # "Error while evaluating conditional: 'X' is undefined" instead of
    # this engine's container-type error), a leaf that renders cleanly
    # contributes nothing. The unsafe gate mirrors VariableLookup#
    # rerender_if_templated's: execution-resolved text (registered
    # results, facts, task-resolved values) is verbatim content, never
    # re-rendered.
    private def self.render_container_leaves_strictly(resolved : JSON::Any, vars : Hash(String, JSON::Any)) : Nil
      case raw = resolved.raw
      when Array
        raw.each { |item| render_container_leaves_strictly(item, vars) }
      when Hash
        raw.each_value { |value| render_container_leaves_strictly(value, vars) }
      when String
        return unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
        return if UnsafeValues.verbatim?(raw)
        VarSubstitutor.new(vars: vars).substitute(raw, strict: true)
      end
    end

    # The STRUCTURED value of *condition*, consulted only where
    # #evaluate_value's own return union cannot carry a container type -
    # so an empty-dict result ("{}" as text) can be told apart from a
    # string-producing filter that merely renders "{}" (see the
    # container-truthiness note in #evaluate_truthiness). nil when the
    # chain cannot be resolved structurally or resolves to a scalar.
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

    # ansible-core distinguishes two undefined-reference shapes, and
    # the distinction is the whole point of the message: a reference whose
    # ROOT variable doesn't exist is "'x' is undefined", while a dotted
    # attribute miss on a variable that DOES exist and IS a dict is
    # "object of type 'dict' has no attribute 'diff'" (verified against
    # ansible-core 2.19). The latter is what a `changed_when: result.diff`
    # against a module result carrying no `diff` key produces - naming the
    # dict, not the whole path, is what tells a role author the variable
    # resolved fine and only the attribute is missing.
    private def self.undefined_reference_message(expr : String, vars : Hash(String, JSON::Any)) : String
      # Ask the shared chain walker first: it names the miss's container the
      # way Ansible actually types it, which the dot-only check below can't
      # tell - a miss on a hostvars per-host entry reports Ansible's
      # HostVarsVars wrapper, not a plain dict (v0112358.redis_cluster
      # round 29884671's `when: hostvars[master_item].redis_role ==
      # "master"`; live-verified vs 2.19.11). Where the walker fully
      # resolves the chain it declines, so every shape this check was
      # written for still lands on the same wording as before.
      if (missing_key = Krikri.dict_attribute_miss_name(expr, vars))
        return Krikri.dict_attribute_miss_message(missing_key, Krikri.miss_type)
      end
      if (idx = expr.rindex('.')) && idx > 0 && idx < expr.size - 1
        attr = expr[(idx + 1)..]
        if attr.matches?(/\A\w+\z/)
          parent = VariableSubstitutor::VariableLookup.new(vars).resolve(expr[0...idx])
          return Krikri::AttributeMissWording.attribute_miss_wording("dict", attr) if parent && parent.as_h?
        end
      end
      # The shared walker extends the same real-Ansible wording to the
      # bracket forms this dot-only check never covered (`d['missing']`,
      # and a dynamic key like rke2's `groups[rke2_servers_group_name]`
      # -> "... no attribute 'masters'") - same message Ansible
      # raises there (live-verified against 2.19.4).
      Krikri.strict_undefined_message(expr, vars)
    end

    # Evaluate a value (variable lookup or literal)
    private def self.evaluate_value(expr : String, vars : Hash(String, JSON::Any), raise_undefined : Bool = false, strict : Bool = false) : String | Int64 | Float64 | Bool | Nil | Array(String)
      expr = expr.strip

      # Handle quoted strings
      if (expr.starts_with?('"') && expr.ends_with?('"')) ||
         (expr.starts_with?('\'') && expr.ends_with?('\''))
        return decode_jinja_escapes(expr[1..-2])
      end

      # Handle booleans
      if expr == "true" || expr == "True"
        return true
      elsif expr == "false" || expr == "False"
        return false
      end

      # The Python/Jinja2 `None`/`none` literal - a real keyword, not a
      # variable reference, so it must be recognized BEFORE the
      # raise_undefined check below or a condition as ordinary as `myvar
      # == None` would spuriously raise "'None' is undefined" (the bare-
      # word grammar this literal happens to share with a real variable
      # name is otherwise indistinguishable). Previously this had no
      # explicit case at all - it fell through to the plain "undefined
      # variable" lookup below, which returned `nil` for the same reason
      # a genuinely-missing variable did (there's essentially never a
      # real variable actually named `None`/`none`) - accidentally
      # correct for comparisons, but only because raise_undefined didn't
      # exist yet to tell the two apart.
      return nil if expr == "None" || expr == "none"

      # `omit` - Ansible's magic bareword (a unique per-run sentinel
      # object), same special-case VariableSubstitutor already carries for
      # `{{ omit }}` template interpolation (see its own OMIT_SENTINEL) -
      # but that carve-out never reached a bare `when:`/`assert:`
      # comparison. Previously fell through to the plain variable lookup
      # below, which found no real variable named "omit" and raised
      # "'omit' is undefined" under raise_undefined - found via oasis_
      # roles.rhsm's own `when: rhsm_username != omit or rhsm_
      # activationkey != omit` (the standard "was this optional param
      # actually given" idiom), which Ansible evaluates fine since
      # `omit` is always a defined global there. Reusing the same
      # sentinel string as VariableSubstitutor's keeps `x != omit`
      # correct regardless of which evaluator resolved `x`'s own
      # omit-default.
      return Krikri::OMIT_SENTINEL if expr == "omit"

      # Handle numbers
      if int_val = expr.to_i64?
        return int_val
      end

      # A bare float literal (`5.1`) on one side of a comparison, e.g.
      # `when: zsh_version.stdout | float < 5.1` (buluma.p10k's own
      # minimum-version gate). Returned as a real Float64 - same reason
      # an arithmetic result keeps its Float64 (see #json_any_to_value):
      # stringifying it used to force values_equal?'s numeric-string
      # fallback (which also made `"9" == 9` true). Previously this fell
      # through to the dotted-path guard just below,
      # which only excludes float literals from the DOTTED lookup branch
      # (correctly) but doesn't itself resolve them - execution continued
      # to the plain "vars.has_key?" lookup, found no variable literally
      # named "5.1", and raised "'5.1' is undefined" under raise_undefined
      # - a real bug, not a hypothetical one: found live via
      # buluma.p10k's own ZSH-version check, which Ansible evaluates
      # fine (integer literals already worked; only non-integer numeric
      # literals were missing this case).
      if float_val = expr.to_f64?
        return float_val
      end
      # A filter chain (`mylist | length > 0`, or a bare `when: mylist |
      # length` truthiness check), a parenthesized sub-expression
      # (possibly with trailing dotted/indexed access - dev-sec
      # os_hardening's own password-ageing assert: `( expiry_date.stdout |
      # trim | to_datetime(...) - ansible_facts.date_time.date |
      # to_datetime(...) ).days == 60`), or a top-level `-`/`*`/`/`
      # arithmetic operator - delegates to ExpressionEvaluator, the same
      # evaluator {{ }} substitution uses and the only one of the two
      # that understands nested filter calls inside a parenthesized
      # operand, datetime subtraction, `*`/`/`/`//` arithmetic, and
      # dotted access on a sub-expression's *result* (not just on a
      # plain variable). Previously this module had its own separate,
      # far less capable filter-chain-only handling here, which - among
      # other gaps - had no concept of `|` nested inside an unclosed
      # paren at all, so a condition shaped like the one above always
      # evaluated to undefined. `*`/`/` specifically were missing from
      # this guard even after ExpressionEvaluator itself gained
      # arithmetic support - found via geerlingguy.swap's own
      # check-size.yml doing its own `{{ stat.size / 1024 / 1024 }}`
      # comparison as a bare `when:`/`assert:`-style value, not just
      # inside `{{ }}` template interpolation. `+` was missing too -
      # found via wunzeco.consul-template (round 811188), whose
      # `when: "'v' + consul_template_version in version.stderr.split('
      # ')"` fell through to the bare variable lookup below, which
      # tried (and failed) to find a variable literally named
      # "'v' + consul_template_version" and hard-failed the task
      # ("Error while evaluating conditional: ''v' +
      # consul_template_version' is undefined") where Ansible
      # concatenates and evaluates the membership test cleanly.
      # A bare `(` anywhere (not
      # just a leading one) also needs routing here - real bug found
      # benchmarking robertdebock.squid (round 48): its own assert.yml
      # has `squid_cache_dir.split(" ")[0] in [...]`, a Python-style
      # `.split(...)` METHOD call (not a `| split` filter) followed by
      # indexing. `{{ squid_cache_dir.split(" ")[0] }}` alone already
      # rendered correctly through ExpressionEvaluator (the `{{ }}`
      # path), but this bare (unwrapped) `assert: that:` condition fell
      # through to the naive dotted/indexed-access splitter below
      # instead, which has no concept of a parenthesized method call at
      # all - it just tried (and failed) to treat `split(" ")` as a
      # literal, nonexistent hash key, always undefined.
      # A Python-style slice index (`item[8:]`, `list[:5]`, `list[1:3]`,
      # `list[:-2]`) - the naive dotted/indexed splitter below can't
      # parse a `:`-bearing bracket at all (VariableLookup#resolve treats
      # it as a literal hash key, misses, and under raise_undefined
      # raises "'item' is undefined"), but ExpressionEvaluator's
      # ArraySlicer handles slices on both lists and strings. Found via
      # sdarwin.nagios's own `when: item[8:] not in query('varnames',
      # '.*')` looped set_fact (round 5210000): every item failed with
      # "'item' is undefined" while Ansible set the fact (ok=1).
      # An empty start (`[:3]`) is as valid as an empty stop (`[8:]`):
      # Ansible evaluates `when: ver[:3] == "8.5"` on a defined var to
      # false (skipping), while the naive splitter hard-failed "'ver' is
      # undefined" (ecgalaxy.php, issue #488).
      if expr.matches?(/\[[^\[\]]*\s*:\s*[^\[\]]*\]/) || expr.includes?("|") || expr.includes?("(") || expr.includes?(" - ") || expr.includes?("~") ||
         expr.includes?("*") || expr.includes?("/") || expr.includes?("+") || top_level_percent?(expr)
        # A filter chain fed by a genuinely undefined variable is fatal
        # for a `when:`/`assert:` in Ansible exactly as a bare
        # undefined reference is ("Error while evaluating conditional:
        # 'nope' is undefined" for `when: nope | length > 0`, verified
        # against ansible-core 2.19.4) - the strict path below only ever
        # reached the BARE-lookup branches, so anything with a filter in
        # it stayed lenient and silently skipped the task. Same
        # allowlist-driven check the templating and loop-source entry
        # points use; `nope | default(...)` stays lenient, as it must.
        if raise_undefined && (undefined_name = Krikri.undefined_filter_chain_source(expr, vars))
          raise UndefinedVariableError.new("'#{undefined_name}' is undefined")
        end

        # The head is DEFINED but its own raw value is unrendered Jinja
        # bottoming out at a name set nowhere (`site_errorlog: "/home/{
        # { system_user }}/..."` with no system_user anywhere) -
        # Ansible's recursive re-templating renders that value strictly
        # before the first filter applies, failing with the innermost
        # missing name, where the lenient re-render inside the
        # ExpressionEvaluator delegation below baked the "undefined"
        # sentinel into the string and this conditional silently
        # answered falsy (inmotionhosting.php_fpm, round 82024).
        Krikri.raise_if_chain_source_value_undefined(expr, vars) if raise_undefined

        # A `+` expression that reached this delegation ONLY because of
        # the `+` guard (no filter chain, no parens, no other operator)
        # has no filter-chain probe above that can catch an undefined
        # bare operand: ExpressionEvaluator's render is lenient, baking
        # the undefined in as "", so `when: "'v' + no_such_var in ..."`
        # would silently skip where Ansible fatally fails
        # ("'no_such_var' is undefined" - live-verified against
        # ansible-playbook). Probe the top-level `+` operands - only for
        # this narrow newly-routed shape, leaving every
        # previously-routed shape's lenient behavior untouched.
        raise_if_plus_operand_undefined(expr, vars) if raise_undefined &&
                                                       !expr.includes?("|") && !expr.includes?("(") && !expr.includes?("~") &&
                                                       !expr.includes?("*") && !expr.includes?("/") && !expr.includes?(" - ")

        evaluator = VariableSubstitutor::ExpressionEvaluator.new(vars, true)
        rendered = evaluator.evaluate(expr)

        # An empty render is ambiguous between two real-Ansible shapes
        # this string-based delegation can no longer tell apart: a
        # genuine empty-string result AND a DEFINED None passed straight
        # through a filter chain. The second is dev-sec.os-hardening's
        # own `when: sysctl_overwrite | default()` (tasks/sysctl.yml)
        # with the role's bare-key `sysctl_overwrite:` null default:
        # Jinja2's `default()` only substitutes on an UNDEFINED
        # value, so the defined None passes through and ansible-core
        # 2.19's strict type check fails with NoneType - live-verified.
        # This codebase's the krikri-jinja engine delegation also passes the None through
        # correctly, but #format_value then stringifies JSON null as ""
        # (a bare `{{ none_var }}` really does render empty text, so
        # that method is right for output rendering), and the strict
        # check below rejected the resulting "" as type 'str' instead.
        # The "undefined"-sentinel route can't be used either - that
        # string IS this delegation's legitimate empty-string result for
        # an actually-substituted `default('')`. Re-resolves the chain
        # STRUCTURALLY (the krikri-jinja engine's raw-value path, which returns JSON null
        # for a defined None and raises/returns nil otherwise) only when
        # the render came back empty, so a defined None returns Nil
        # here - which #evaluate_truthiness's own strict check reports
        # as the NoneType it stands for - while a genuinely substituted
        # empty string keeps failing as type 'str', exactly like
        # Ansible.
        if rendered.empty?
          begin
            structured = evaluator.evaluate_structured(expr)
            return nil if structured && structured.raw.nil?
          rescue
            # Deliberate lenient fallback: the krikri-jinja engine couldn't
            # evaluate this chain at all (unknown feature, etc.) - the string
            # render above is the same answer the pre-fix code gave, keep it.
          end
        end

        # #evaluate's own output is Python/Jinja2-repr text ("True"/
        # "False", capitalized - matching what a real `{{ }}` span
        # renders), not JSON - so a filter chain that resolves to a
        # boolean (`x | bool`, `x is defined`, ...) must be recognized
        # here BEFORE the JSON.parse fallback below, or it silently
        # becomes the STRING "True"/"False" instead of a real Bool.
        # Found via andrewrothstein.docker_engine's own reconfigure
        # handler: `when: [docker_engine_manage_service | bool,
        # docker_engine_config_reload | bool, ...]` - JSON.parse("True")
        # raises (not valid JSON), so the fallback wrapped the literal
        # text "True" in a JSON::Any::String, and the strict boolean
        # check two callers up then hard-failed the handler with
        # "Conditional result (True) was derived from value of type
        # 'str'" even though every operand really was boolean.
        return true if rendered == "True"
        return false if rendered == "False"

        # The lowercase spellings are the reverse case: a real boolean or
        # None operand renders capitalized ("True"/"False", handled just
        # above; "None", handled below as a bareword), so text reading
        # exactly "true"/"false"/"null" can only have come out of a
        # string-producing filter (`| lower`, `| to_json`, `| join`).
        # Letting the JSON fallback re-type it into a real Bool/Nil lost
        # that string-ness: stafwag.proxy_env's own gate
        # `proxy.etc_profile_proxy | default(false) | lower not in ['false']`
        # then compared Bool false against the string element 'false',
        # found no match, and answered `not in` true (issue #1518).
        # ansible-core keeps
        # the str: `(false | lower) == 'false'` and `false | lower in
        # ['false']` are both true there (live-verified).
        return rendered if rendered == "true" || rendered == "false" || rendered == "null"

        parsed = Krikri.parse_json_or_python_literal(rendered)
        # Render-then-parse cannot tell a numeric-looking STRING result
        # from a real number: "7" off dev-sec os_hardening's
        # `expiry_warndays.stdout | trim` re-parses as Int64 7, where
        # real Jinja keeps a string-producing filter's result a str
        # (`(expiry_warndays.stdout | trim) == '7'` is str-vs-str, and
        # `'9' == 9` is False like Python's own `==`). When the
        # structured (the krikri-jinja engine) path CAN resolve the same chain and says
        # the result is a String, the string render's re-typing lost
        # that - recover it. Anything the structured path cannot
        # evaluate keeps the re-typed value, exactly as before.
        #
        # A container-shaped result has the same problem for its TYPE
        # (`x | to_json` renders the text "[]"/"{}" but real keeps the
        # str, while `x | list` really is the container), and the
        # truthiness decided downstream depends on it: a str "[]" is
        # truthy, an empty list is not (issue #2409).
        if parsed.raw.is_a?(Int64) || parsed.raw.is_a?(Float64) ||
           parsed.raw.is_a?(Array) || parsed.raw.is_a?(Hash)
          structured = begin
            evaluator.evaluate_structured(expr)
          rescue
            # Deliberate lenient fallback: keep the render-then-parse value.
            nil
          end
          parsed = structured if structured && structured.raw.is_a?(String)
        end
        # A filter chain that RESOLVES to a dict (`reboot_required |
        # default(false)` with the name bound to a registered task result
        # - in check mode the registered result is the skipped dict, so
        # dtoch56.upgrade_packages' `when:
        # upgrade_packages_reboot_if_needed and reboot_required |
        # default(false)` lands here, issue #1148) keeps that dict as
        # its strict-conditional verdict in ansible-core 2.19: "Conditional
        # result (True) was derived from value of type 'dict'". This
        # delegation's render-to-text detour stringifies the dict here
        # (json_any_to_value's Hash-less else branch), and the strict
        # String gate in #evaluate_truthiness then mis-reported 'str' for
        # the very same truthy value. Raise the dict verdict at this one
        # point the type is still known, exactly as the bare-variable
        # container arm in #evaluate_truthiness already does; every
        # non-strict caller keeps the stringified passthrough.
        #
        # The text render alone cannot tell a dict result from a STRING
        # whose text merely parses as JSON (`x | trim` over a variable
        # holding a JSON document stays a str in real Jinja, and the
        # strict gate must keep reporting 'str' for it), so the verdict
        # is confirmed against the krikri-jinja engine's structured result - the
        # authoritative type - and the stringified passthrough is kept
        # whenever the krikri-jinja engine disagrees or cannot evaluate the chain at all.
        if strict && !allow_broken_conditionals? && parsed.raw.as?(Hash)
          structured_dict = begin
            structured = evaluator.evaluate_structured(expr)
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

      # Handle the empty-dict literal (`when: my_dict == {}`) - a dict
      # variable's own left-hand resolution falls through to
      # #json_any_to_value's `else: value.to_s` branch (this function's
      # return type has no Hash case at all, so a Hash raw value is
      # stringified to compact JSON, e.g. `"{}"` for an empty Hash - see
      # the `check_json_any.cr` probe that verified `JSON::Any.new(Hash
      # (String, JSON::Any).new).to_s == "{}"` exactly). Without this
      # branch, the literal `{}` on the right side fell all the way
      # through to "not a variable" -> nil, so `dict_var == {}` compared
      # a String against nil and was always false - found via
      # prometheus.prometheus.alertmanager's own preflight check `when:
      # alertmanager_route == {}` (alertmanager_route defaults to `{}`),
      # which should fail the play (no route configured) but instead
      # silently skipped. Only the empty-literal shape is special-cased,
      # not general dict-literal parsing (`{'a': 1}` in a `when:` is not
      # a pattern seen in any role benchmarked so far).
      return "{}" if expr == "{}"

      # Handle arrays (simple list syntax). An empty literal `[]`'s inner
      # text is "", and `"".split(',')` returns `[""]` (one empty-string
      # element), not `[]` - without this guard, `mylist != []` compared
      # a real empty array against a bogus 1-element array and always
      # evaluated true (and `mylist == []` always evaluated false),
      # found via willshersystems.sshd's own `when: sshd_trusted_user_ca_
      # keys_list != []` guard always passing regardless of the real
      # (empty-by-default) list.
      if expr.starts_with?('[') && expr.ends_with?(']')
        inner = expr[1..-2].strip
        return [] of String if inner.empty?

        # A trailing comma is legal Python/Jinja list syntax and yields no
        # element - split(',') alone appends a final empty element that then
        # got looked up as the variable '' and failed the whole conditional
        # (`ansible_distribution in ['Debian', 'Ubuntu', ] and ...`; round
        # 5250000, cans.package-install). The split itself is quote- and
        # nesting-aware so a comma INSIDE a quoted element
        # (`['a,b', 'c']`) stays part of that element.
        items = (split_top_level(inner, ',') || inner.split(',')).map(&.strip).reject(&.empty?)
        return items.map { |item|
          val = evaluate_value(item, vars, raise_undefined)
          val.is_a?(String) ? val : val.to_s
        }
      end

      # Dotted and/or indexed variable access (e.g. result.rc,
      # stat_result.stat.exists, ansible_facts.getent_passwd[item][1] -
      # dev-sec os_hardening's own way of pulling a getent entry's UID
      # field, gating every account-management task in that role) -
      # previously only the {{ }}-wrapped ComparisonEvaluator path
      # supported this at all, and even the dotted-only case here never
      # understood a trailing `[...]` (treating "getent_passwd[item][1]"
      # as one literal, nonexistent hash key). Delegates to
      # VariableLookup#resolve, the same chained dotted+indexed resolver
      # {{ }} substitution uses. Guarded against float literals ("1.5")
      # also containing a "." - those aren't variable paths, and the
      # first segment of a real one ("result") won't itself parse as a
      # float.
      if (expr.includes?(".") || expr.includes?("[")) && !expr.to_f64?
        parts = expr.split(/[.\[]/)
        if !parts.empty? && vars.has_key?(parts[0])
          # Same recursive-re-templating gap as the bare "Variable
          # lookup" case just below (which already has this fix) -
          # found in the audit pass, not a real-host round: a dotted
          # path (`result.stdout`, `x.y`) whose resolved value's own
          # raw form is itself still unrendered Jinja was returned
          # as-is, un-rendered.
          resolved = VariableSubstitutor::VariableLookup.new(vars).resolve(expr)
          strict_probe_templated_value(vars, resolved, raise_undefined, expr)
          resolved = rerender_if_templated(vars, resolved, expr)
          # Exactly the container variant of the gap just above: a dotted
          # path whose resolved value is an Array/Hash with still-unrendered
          # Jinja leaves (`conf.users == ['root']` over
          # `conf: {users: ["{{ myuser }}"]}`, round 5250154) used to pass
          # through unrendered here, since Rerender.if_templated handles
          # only a String's raw form.
          if resolved && (resolved.raw.is_a?(Array) || resolved.raw.is_a?(Hash))
            resolved = rerender_container_templated(vars, resolved, raise_undefined, expr)
          end
          return json_any_to_value(resolved) if resolved
          raise UndefinedVariableError.new(undefined_reference_message(expr, vars)) if raise_undefined
          return nil
        end
      end

      # Variable lookup
      if vars.has_key?(expr)
        value = vars[expr]

        # Ansible's recursive re-templating: a variable whose own
        # raw value is itself unrendered Jinja (a role default defined in
        # terms of another default, e.g. ansible-community.ansible-vault's
        # `vault_enterprise: "{{ lookup('env', 'VAULT_ENTERPRISE') |
        # default(false, true) }}"`) must be evaluated before its
        # truthiness is checked - otherwise the raw, non-empty template
        # text itself is treated as a truthy string, so `vault_enterprise`
        # always evaluated true regardless of the real (false) default.
        if (raw = value.raw).is_a?(String) &&
           (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#"))
          # Same nested-undefined strictness as the filter-chain branch:
          # under a task-level `when:`/`assert:` (raise_undefined) the
          # value's own unrendered Jinja must render STRICTLY - the
          # lenient render below bakes the "undefined" sentinel into the
          # string, so a bare `when: site_errorlog` truthiness check
          # answered a non-boolean string (its own downstream strict
          # check failing with the wrong message) instead of
          # Ansible's "'system_user' is undefined" (inmotionhosting.
          # php_fpm, round 82024).
          strict_probe_templated_value(vars, value, raise_undefined, expr)
          # Same bare-indirection native typing the {{ }}-wrapped
          # ComparisonEvaluator path got (Rerender.bare_indirection_value):
          # without it, `when: bind_python_version == '3'` re-typed the
          # rendered "3" as Int64 and the strict == answered False where
          # Ansible keeps the string. Deliberately skipped under strict -
          # there a whole-value template whose result is a str must still
          # reach the strict boolean gate below and raise.
          unless strict
            if typed = VariableSubstitutor::Rerender.bare_indirection_value(vars, raw)
              return json_any_to_value(typed)
            end
          end
          rendered = render_raw_template_string(vars, raw, expr)
          # ansible-core 2.19's native typing keeps a WHOLE-value
          # `{{ expr }}` variable's own result TYPE through variable
          # storage: `when: b` on `b: "{{ p != '' }}"` sees a real bool
          # and passes, while `when: c` on `c: "{{ 'True' }}"` or
          # `c: "{{ p and 'x' }}"` sees the STRING 'True'/'x' (Jinja's
          # `and`/`or` return an operand unchanged, never a bool) and
          # fails with "derived from value of type 'str'" - live-verified
          # matrix vs 2.19 (issue #73). This codebase's render-to-text
          # detour below loses exactly that distinction (every one of
          # those templates renders to text that parse_json_or_python_
          # literal re-types as a bool), which is why the strict String
          # gate's "True"/"False" carve-out had to accept them ALL.
          # Where the type CAN be decided here, decide it here - a
          # genuinely-string result must raise like Ansible, and only a
          # genuinely-bool one may take the bool shortcut; everything the
          # helper cannot decide (escape hatch set, engine gap, undefined)
          # returns nil and keeps the pre-existing render-then-retype
          # behavior byte-identical, so the change is strictly additive.
          if strict && (typed = strict_typed_whole_span_value(vars, raw, rendered, raise_undefined))
            case typed_raw = typed.raw
            when Bool
              # The only shape Ansible accepts, recovered at the one
              # point the type is still known.
              return typed_raw
            when Nil
              # A block-tag-only template with zero output nodes is None
              # in real ansible (issue #2991), and the strict gate below
              # reports it as NoneType.
              return nil
            when String
              # The template's result is genuinely a str - the same
              # non-boolean shape the strict String gate below rejects,
              # raised here because the re-typed text "True"/"False"
              # would otherwise be exempted as if it were a preserved
              # bool. The sentinels keep their own handling further down.
              unless typed_raw == "undefined" || typed_raw == Krikri::OMIT_SENTINEL
                raise ConditionalBooleanError.for_result(!typed_raw.empty?, "str")
              end
            end
          end
          json_any_to_value(Krikri.parse_json_or_python_literal(rendered))
        elsif raw.is_a?(Array) || raw.is_a?(Hash)
          # Ansible's recursive re-templating reaches EVERY level of a
          # container variable's value, not just a top-level scalar:
          # `accounts: ["{{ myuser }}"]` compared in a `when:` (`accounts
          # != ['root']`, l3d.dotfiles round 5250154) must compare the
          # RENDERED list `['root']`, never the literal template text -
          # which used to compare unequal and then ran the gated task on
          # every host instead of skipping it.
          json_any_to_value(rerender_container_templated(vars, value, raise_undefined, expr))
        else
          # A stored String exactly "True"/"False" here is a genuine str,
          # not this engine's whole-`{{ }}` bool rendering: a whole-value
          # `{{ expr }}` takes the templated branch above (where issue
          # #73's structural typing recovers the real bool), and a YAML
          # bare bool is stored as a JSON bool - the only producers left
          # are block-tag/multi-node templates (`{% if x %}True{% endif
          # %}`, set_fact's stored render) whose result real
          # ansible-core 2.19 keeps a plain str (Template.render()
          # stringifies the moment the AST is more than one output node),
          # so `when:` on it must fail like any other string. Raised here
          # rather than left to the strict String gate's "True"/"False"
          # carve-out above, which exists for values stringified before
          # the conditional ever saw them and cannot tell these apart.
          # Result text stays "True" even for "False" - a non-empty str
          # is truthy, the same wording the 'str' gate emits.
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
        raise UndefinedVariableError.new("'#{expr}' is undefined") if raise_undefined
        nil
      end
    end

    # Whether *expr* carries a `%` OUTSIDE quotes and brackets, i.e. a real
    # modulo/printf operator as Jinja2's grammar sees it, as opposed to one
    # merely sitting inside a string literal (`match(".*%")`, `'50%'`,
    # `"100%% done"`). `#evaluate_value`'s other arithmetic guards are plain
    # `includes?` checks, which is safe for `*`/`/`/`~`/`(` (never inside an
    # ordinary identifier or literal a conditional would keep intact) but
    # NOT for `%` - quoted-percent operands are common in real playbooks.
    # A top-level `%` must reach ExpressionEvaluator exactly like `*`/`/`
    # do, or it falls through to the bare-name lookup: ansible-playbook
    # evaluates eirikns.apt's `apt_periodic_update_package_lists % 1 == 0`
    # assert clause as ok, while that lookup answered with
    # "'apt_periodic_update_package_lists % 1' is undefined" and failed the
    # whole task (issue #967).
    private def self.top_level_percent?(expr : String) : Bool
      depth = 0
      quote = nil.as(Char?)
      expr.each_char do |char|
        if q = quote
          quote = nil if char == q
        elsif char == '\'' || char == '"'
          quote = char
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

    # The typed verdict for a bare conditional variable whose stored
    # value is itself unrendered `{{ }}` template text - the one point
    # where that variable's native type is still recoverable. Real
    # ansible-core 2.19 keeps a whole-value `{{ expr }}` template's own
    # result type through variable storage, so a whole-value template
    # whose expression yields a bool is a bool, and one whose expression
    # yields a string (`{{ 'True' }}`, `{{ p and 'x' }}`,
    # `{{ (...) | to_json }}` - vaibhavpage.ansible_proxify's own
    # proxify_it) is a str that the strict boolean check must reject,
    # issue #73.
    #
    # Returns nil whenever the type cannot be decided HERE - the escape
    # hatch is set, the template is not one whole span the engine can
    # evaluate, or the evaluation failed - and the caller keeps its
    # pre-existing render-then-retype behavior (the "True"/"False"
    # carve-out) for those shapes. A template that is anything OTHER
    # than one whole `{{ expr }}` span (multi-span/mixed text, block
    # tags) is likewise decided WITHOUT the engine: real
    # ansible-core's Template.render() returns a plain str the moment
    # the template's AST is more than a single output node, so the
    # stored value is a str no matter what the rendered text says -
    # "True" from `{% if x %}True{% endif %}` is still a str and still
    # fails the strict check there; the caller gets that rendered text
    # itself as the typed value. A block tag template that renders ZERO
    # output nodes is None instead (shared Rerender gate, issue #2991).
    private def self.strict_typed_whole_span_value(vars : Hash(String, JSON::Any), raw : String, rendered : String, raise_undefined : Bool) : JSON::Any?
      return nil if allow_broken_conditionals?
      stripped = raw.strip
      unless (raw.split("{{").size - 1) == 1 && (raw.split("}}").size - 1) == 1 &&
             stripped.starts_with?("{{") && stripped.ends_with?("}}")
        return VariableSubstitutor::Rerender.rendered_value(raw, rendered)
      end
      # One whole span: the same memoized structured evaluation the
      # re-render paths already use (`Rerender.whole_span_structured`)
      # recovers the expression's own type (`{{ p != '' }}` -> bool,
      # `{{ 'True' }}` -> str). An engine failure is a capability gap,
      # not a verdict - nil sends the caller down the untouched legacy
      # path rather than inventing a type Ansible never observed.
      begin
        VariableSubstitutor::Rerender.whole_span_structured(vars, raw)
      rescue e : UndefinedVariableError
        raise e if raise_undefined
        nil
      end
    end

    # Strict-undefined probe for a bare `+` expression routed to the
    # lenient ExpressionEvaluator by #evaluate_value's operator guard
    # (round 811188, wunzeco.consul-template). Ansible fails the
    # task when any bare operand of such an expression is genuinely
    # undefined - `when: "'v' + no_such_var in list"` dies with
    # "'no_such_var' is undefined" - so the top-level (outside
    # quotes/brackets) `+` segments are checked for plain bare/dotted/
    # indexed references missing from *vars* and raised on BEFORE the
    # lenient render can bake the undefined in as "". Deliberately
    # narrow, same allowlist spirit as
    # Krikri.undefined_filter_chain_source: only segments matching
    # REGEX_BARE_VAR_REF are probed, so none of the expression-syntax
    # gaps in this heuristic evaluator can turn into a spurious task
    # failure here.
    private def self.raise_if_plus_operand_undefined(expr : String, vars : Hash(String, JSON::Any)) : Nil
      segments = [] of String
      current = String::Builder.new
      depth = 0
      quote : Char? = nil
      expr.each_char do |char|
        if (q = quote)
          current << char
          quote = nil if char == q
          next
        end
        case char
        when '\'', '"'
          quote = char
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
        # Quoted string literal, number, boolean/None/omit bareword -
        # none of these can be an undefined variable reference.
        next if (segment.starts_with?('"') && segment.ends_with?('"') && segment.size >= 2) ||
                (segment.starts_with?('\'') && segment.ends_with?('\'') && segment.size >= 2)
        next if segment.to_i64? || segment.to_f64?
        next if segment.in?("true", "True", "false", "False", "None", "none", "omit")
        next unless segment.matches?(REGEX_BARE_VAR_REF)
        root = segment.split(/[.\[]/, 2)[0]
        next if Krikri::NON_VAR_ROOT_NAMES.includes?(root)
        next if vars.has_key?(root)
        raise UndefinedVariableError.new("'#{root}' is undefined")
      end
    end

    # Resolves a simple, dotted, and/or indexed expression (the head of a
    # filter chain, e.g. "mylist", "result.stdout" in "result.stdout |
    # trim", or "ansible_facts.getent_passwd[item][1]" in "...|int") to
    # its raw JSON::Any value - delegates to VariableLookup#resolve, the
    # same chained dotted+indexed resolver {{ }} substitution uses.
    private def self.resolve_json(expr : String, vars : Hash(String, JSON::Any)) : JSON::Any?
      # Same recursive-re-templating gap as #evaluate_value's own two
      # copies above - found in the audit pass, not a real-host round.
      rerender_if_templated(vars, VariableSubstitutor::VariableLookup.new(vars).resolve(expr.strip), expr)
    end

    # Converts a resolved JSON::Any into the same union evaluate_value
    # already returns for a bare variable lookup. A Float64 keeps its
    # real type (the union carries it for the same reason an arithmetic
    # result does): stringifying it here is what used to force
    # values_equal?'s numeric-string fallback - and made `"9" == 9`
    # answer true.
    private def self.json_any_to_value(value : JSON::Any) : String | Int64 | Float64 | Bool | Nil | Array(String)
      case value.raw
      when String
        value.as_s
      when Int64, Int32
        # Same overflow bug class as VariableLookup#format_value: `#as_i`
        # always narrows through Int32 first, raising `OverflowError` for
        # any real Int64 value outside Int32's range (byte-scale disk/
        # memory facts) even though the final target type here IS Int64.
        # `value.raw.as(Int64 | Int32).to_i64` reads the correctly-typed
        # union member directly, no narrowing round-trip.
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

    # Compare two values (for <, >, <=, >=)
    # `==`/`!=`: strict on operand type, matching real Python/Jinja2
    # (live-verified against ansible-playbook - arikkert.nrpe's
    # `ansible_facts['distribution_major_version'] == 9` is SKIPPED on
    # RHEL9, not run): `'9' == 9` and `'a' == 7` are plain False, so
    # only type-equal values compare equal. The one cross-type equality
    # Python does allow here is Bool against int (True == 1, False == 0:
    # bool is an int subclass) - and int against float. The old
    # numeric-string fallback made `"9" == 9` answer True and ran tasks
    # Ansible skips; the filter-chain case that motivated it (a string-
    # producing filter's result re-typed as Int64 by the render-then-
    # parse round trip) is fixed at that source instead.
    private def self.values_equal?(left : String | Int64 | Float64 | Bool | Nil | Array(String), right : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      return true if left == right

      # A BIGINT_SENTINEL_PREFIX-marked string (an integer too wide for
      # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) IS a Python int for
      # equality: against another wide int exactly by digits, against an
      # Int64/Bool operand numerically, against a float through the
      # float's exact mantissa*2^exp value (Python's int/float equality
      # is exact; converting the wide digits to Float64 both rounds and
      # overflows). Against a plain string or anything else - unequal,
      # Python never equates an int with a str.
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

      left_num = numeric_or_nil(left)
      right_num = numeric_or_nil(right)
      !left_num.nil? && !right_num.nil? && left_num == right_num
    end

    # Only the operand classes Python cross-compares numerically - a
    # String is deliberately absent, because Python never answers
    # `'7' == 7` true (and a numeric string against a real number is
    # exactly that comparison).
    private def self.numeric_or_nil(value : String | Int64 | Float64 | Bool | Nil | Array(String)) : Float64?
      case value
      when Int64   then value.to_f64
      when Float64 then value
      when Bool    then value ? 1.0 : 0.0
      end
    end

    # Python never orders a str against a number, so ansible fails the task
    # on `'10' >= 1` where the numeric-string cascade below would answer
    # it (issue #219). Two strings, two numbers and the Nil/Array cases
    # keep their existing behaviour. The operand expressions ride along
    # because ansible names each operand in that error by where the value
    # came from, not just what class it is.
    private def self.ordering_type_check!(left : String | Int64 | Float64 | Bool | Nil | Array(String),
                                          right : String | Int64 | Float64 | Bool | Nil | Array(String),
                                          operator : String,
                                          left_expr : String,
                                          right_expr : String) : Nil
      # A BIGINT_SENTINEL_PREFIX-marked string is a real Python int, not
      # a string - it orders numerically against numbers instead of
      # raising here (see #compare_values for the comparison itself).
      left_marked = left.is_a?(String) && !!Krikri.bigint_digits(left)
      right_marked = right.is_a?(String) && !!Krikri.bigint_digits(right)
      mixed = (left.is_a?(String) && !left_marked && ordering_number?(right)) ||
              (ordering_number?(left) && right.is_a?(String) && !right_marked)
      return unless mixed

      raise OrderingTypeError.new(
        "'#{operator}' not supported between instances of '#{ordering_type_name(left, left_expr)}' and '#{ordering_type_name(right, right_expr)}'")
    end

    private def self.ordering_number?(value : String | Int64 | Float64 | Bool | Nil | Array(String)) : Bool
      value.is_a?(Int64) || value.is_a?(Float64) || value.is_a?(Bool)
    end

    # Ansible names a YAML-sourced string '_AnsibleTaggedStr' in these
    # messages (its loader tags every string it read from a yaml file),
    # not Python's plain 'str'. Tags only carry the provenance ansible
    # knows from load time, where a gathered fact does not exist yet -
    # so a fact string (`ansible_*`, `ansible_facts`) arrives untagged
    # and reports as plain 'str' (issue #344).
    private def self.ordering_type_name(value : String | Int64 | Float64 | Bool | Nil | Array(String),
                                        operand_expr : String) : String
      case value
      when String
        # A BIGINT_SENTINEL_PREFIX-marked string is an integer too wide
        # for Int64 (see Krikri::BIGINT_SENTINEL_PREFIX) - Python names
        # it 'int' in the TypeError, never '_AnsibleTaggedStr'.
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

    private def self.compare_values(left : String | Int64 | Float64 | Bool | Nil | Array(String),
                                    right : String | Int64 | Float64 | Bool | Nil | Array(String)) : Int32
      # A BIGINT_SENTINEL_PREFIX-marked string (an integer too wide for
      # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) orders as the number
      # it represents: wide-vs-wide exactly by digit text, wide-vs-Int64
      # exactly, wide-vs-float through the float's exact mantissa*2^exp
      # value. The helper compares BIG vs OTHER - the asked ordering
      # when the wide value is on the left, its negation when it sits on
      # the right.
      lbig = left.is_a?(String) ? Krikri.bigint_digits(left) : nil
      rbig = right.is_a?(String) ? Krikri.bigint_digits(right) : nil
      if lbig && rbig
        return Krikri.bigint_cmp(lbig, rbig)
      elsif big = (lbig || rbig)
        other = lbig ? right : left
        cmp = case other
              when Int64   then Krikri.bigint_cmp(big, other.to_s)
              when Bool    then Krikri.bigint_cmp(big, other ? "1" : "0")
              when Float64 then Krikri::BigJson.bigint_cmp_float(big, other)
              end
        return lbig ? cmp : -cmp if cmp
      end

      # Try numeric comparison first
      if left.is_a?(Int64) && right.is_a?(Int64)
        return left <=> right
      end

      # A String operand never parses as a number: Python's own
      # str-vs-str ordering is always lexicographic ('24.04' >= '6.4' is
      # False because '2' < '6' - fogartyp.ora-host's version gate,
      # issue #1136, where the parse-as-number cascade here answered
      # True and ran tasks real ansible's assert stops), and
      # str-vs-number was already refused by #ordering_type_check!
      # above (issue #219).
      if left.is_a?(String) || right.is_a?(String)
        return left.to_s <=> right.to_s
      end

      # Neither side is a String - try float (`zsh_version.stdout
      # | float < 5.1`: the left side a Float64 from the `float` filter,
      # the right a bare float literal). Checked only after the integer
      # attempt above so two genuine integers still compare via
      # Int64 <=> (avoids any float-precision surprise on large values)
      # exactly as before this case was added.
      left_f = left.to_s.to_f64?
      right_f = right.to_s.to_f64?
      if left_f && right_f
        # Float64#<=> returns Int32 | Nil (nil only for a NaN operand,
        # which a real version/numeric literal from a playbook never is)
        # - the `|| 0` is unreachable in practice, just satisfying the
        # method's declared Int32 return type.
        return (left_f <=> right_f) || 0
      end

      # Fall back to string comparison
      left.to_s <=> right.to_s
    end
  end
end
