require "json"
require "../unsafe_values"
require "../test_precedence"
require "../plugin_failure"
require "../no_else_undefined"
require "base64"
require "http/client"
require "uri"
require "../conditional_evaluator"
require "./comparison_evaluator"
require "./quote_scan_state"
require "./filter_engine"
require "./array_slicer"
require "./variable_lookup"
require "./jinja_renderer"
require "../jinja_datetime"
require "../python_lookup_runner"
require "./undefined"
require "../variable_substitutor"
require "../lookups/lookup_dispatch"
require "../lookups/lookup_scalar"
require "../lookups/lookup_file"
require "../lookups/lookup_list"
require "../lookups/lookup_misc"
require "../lookups/lookup_first_found"

module Krikri
  module VariableSubstitutor
    # Raised when the hand-rolled evaluator delegates into the Jinja engine
    # more deeply than the guard allows (#3449) - a typed failure so probe
    # rescues can narrow to evaluation errors without hiding real bugs.
    class JinjaDelegationDepthError < Exception
      def initialize
        super("jinja delegation depth exceeded")
      end
    end

    # ExpressionEvaluator - Orchestrates evaluation of all expression types
    # Delegates to specialized evaluators based on expression type
    class ExpressionEvaluator
      @vars : Hash(String, JSON::Any)
      @comparison : ComparisonEvaluator
      @filter : FilterEngine
      @slicer : ArraySlicer
      @lookup : VariableLookup
      @jinja_renderer : VariableSubstitutor::JinjaRenderer?
      # Set by #evaluate_lookup's dispatch when the result it returns kept
      # its LIST form (ansible-core's ",".join raised TypeError and the
      # sequence came back as-is) rather than comma-joining - the
      # embedded-rendering decision in #evaluate_bare_lookup_call reads it
      # straight after its own #evaluate_lookup call. Provenance from the
      # dispatch, never from the returned text's shape: a lookup('file')
      # whose content merely looks like a JSON array is a joined/str
      # result and stays verbatim text (issue #695).
      property? lookup_list_form : Bool
      # Set by the env lookup's dispatch when a missing env variable's
      # `default=` option ITSELF evaluated to the "undefined" sentinel (the
      # `default=undef()` shape): the lookup's real value is ansible's
      # undefined marker, not the sentinel as an ordinary degraded result.
      # The strict consumers raise with the plugin's own hint (see
      # evaluate_bare_lookup_call); a lenient consumer (`| default(...)`)
      # keeps consuming the sentinel, which the filter engine's undefined?
      # already treats as a miss. Reset at every #evaluate_lookup entry,
      # like #lookup_list_form.
      property lookup_undef_default : String?
      # Set when a lookup TERM itself was an undefined name: ansible returns
      # that undefined marker as the lookup result, so a tolerant consumer
      # (default()/is defined) rescues it while a strict one fails naming
      # the missing variable (issue #3576). Reset per #evaluate_lookup.
      property lookup_undefined_term : String?
      # When true this evaluator resolves its engine-delegated operands
      # (method-call args like `.split('\n')`, `~` concat operands) against
      # the decoding environment instead of the inline verbatim one - set
      # only for the conditional/assert path by ConditionalEvaluator.
      @decode : Bool

      def initialize(@vars : Hash(String, JSON::Any), @decode : Bool = false)
        @comparison = ComparisonEvaluator.new(@vars)
        @filter = FilterEngine.new(@vars)
        @slicer = ArraySlicer.new(@vars)
        @lookup = VariableLookup.new(@vars)
        @lookup_list_form = false
        @lookup_undef_default = nil
        @lookup_undefined_term = nil
      end

      # Built lazily - most `{{ }}` spans never reach the boolean_logic?
      # branch below, so most `ExpressionEvaluator`s never need this.
      private def jinja_renderer : VariableSubstitutor::JinjaRenderer
        @jinja_renderer ||= VariableSubstitutor::JinjaRenderer.new(@vars, @decode)
      end

      # Guards the engine-first delegation branches below against
      # genuine infinite recursion: `JinjaRenderer#prepare_var`
      # re-templates any variable whose OWN value still contains `{{` by
      # building a fresh `VarSubstitutor`/`ExpressionEvaluator` and
      # calling back into `#evaluate` - if THAT evaluation also delegates
      # to the engine (any of the branches below), it builds ANOTHER fresh
      # `JinjaRenderer`, which calls `prepare_var` again on the
      # same variables, which re-templates again, forever - each level
      # constructing entirely new objects, so no single instance's own
      # state could ever detect the cycle. A process-wide depth counter
      # (not a per-instance one, since every recursion level IS a new
      # instance), same shape as `VarSubstitutor`'s own
      # `@@block_tag_escalation_depth` guard.
      @@jinja_delegation_depth = 0
      MAX_JINJA_DELEGATION_DEPTH = 20

      # Text delegation: renders the expression through the engine's
      # `render!` (the `{{ expr }}` text path), so the result is the
      # engine's stringified output. The structured sibling is
      # #render_via_jinja_value (`evaluate_value!`); any construct whose
      # result might be an Array/Hash must use that one instead (see
      # its comment) - this text form stringifies containers through
      # the engine's Python-repr Finalizer.
      private def render_via_jinja_text(expr : String) : String
        delegate_to_jinja { jinja_renderer.render!("{{ #{expr} }}") }
      rescue ex : KrikriJinja::TemplateError
        if ex.is_a?(Krikri::VariableStorageError) && VarSubstitutor.strict_span_active?
          raise UndefinedVariableError.storage_refusal(ex)
        end
        raise_lookup_undefined_from_engine(ex, expr)
        raise ex
      end

      # Same delegation-depth guard as #render_via_jinja_text, but returns
      # the engine's RAW structured result (nil for undefined) instead of a
      # pre-stringified String - see `JinjaRenderer#evaluate_value!`'s
      # own comment for the full "why" (this codebase's internal
      # render-then-`JSON.parse`-back round trip breaks if a container-
      # valued engine result is stringified via the engine's Python-repr
      # `Finalizer` instead of this codebase's JSON-compact
      # `VariableLookup#format_value`). Any construct whose result might
      # be an Array/Hash (not just a scalar) must go through this, not
      # #render_via_jinja_text directly.
      private def render_via_jinja_value(expr : String) : JSON::Any?
        render_via_jinja_value_typed(expr).try(&.[1])
      end

      # Same delegation as #render_via_jinja_value, keeping the engine's
      # own typed value alongside the JSON form for the native-typed task
      # arg wire, which must tell a host datetime from its ISO text.
      private def render_via_jinja_value_typed(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        delegate_to_jinja { jinja_renderer.evaluate_value_typed!(expr) }
      rescue ex : KrikriJinja::TemplateError
        if ex.is_a?(Krikri::VariableStorageError) && VarSubstitutor.strict_span_active?
          raise UndefinedVariableError.storage_refusal(ex)
        end
        raise_lookup_undefined_from_engine(ex, expr)
        raise ex
      end

      # A lookup with an undefined term returns ansible's undefined marker
      # (issue #3576). krikri-jinja fails every consumer of that marker, but
      # its TemplateError must not be swallowed by this class's hand-rolled
      # fallbacks: those carry only the string "undefined" sentinel and would
      # silently compare/concat/filter it. Surface the engine's own verdict
      # as the same UndefinedVariableError the hand-rolled lookup call raises.
      private def raise_lookup_undefined_from_engine(ex : KrikriJinja::TemplateError, expr : String) : Nil
        return unless Krikri.probe_has_side_effecting_call?(expr, @vars)
        msg = ex.raw_message
        if msg.matches?(/\A'in <string>' requires string as left operand, not (?:Undefined|UndefinedMarker)\z/)
          raise RenderExpressionError.new("'in <string>' requires string as left operand, not UndefinedMarker")
        end
        return unless ex.kind == KrikriJinja::ErrorKind::Undefined
        return unless msg.matches?(/\A'[^']+' is undefined\z/)
        if failure = Krikri.chain_failure_failure(msg, @vars)
          raise LookupUndefinedMarkerError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
        end
        raise LookupUndefinedMarkerError.new(Krikri.jinja_attribute_miss_wording(msg), Krikri.undefined_message_blamed_name(msg))
      end

      # Formats the raw engine result through this codebase's own JSON-compact
      # formatter, keeping the "undefined" sentinel for a nil result - shared
      # by every engine-first construct that falls back to hand-rolled code on
      # a TemplateError.
      private def render_via_jinja_formatted(expr : String) : String
        value = render_via_jinja_value(expr)
        value ? @lookup.format_value(value) : "undefined"
      end

      # The shared depth guard around one delegation into the Jinja engine.
      private def delegate_to_jinja(& : -> T) : T forall T
        raise JinjaDelegationDepthError.new if @@jinja_delegation_depth >= MAX_JINJA_DELEGATION_DEPTH
        @@jinja_delegation_depth += 1
        begin
          yield
        ensure
          @@jinja_delegation_depth -= 1
        end
      end

      # Structured (raw JSON::Any) evaluation of a full expression, for
      # callers outside this class - Krikri.bracket_index_failure_message's
      # strict-probe use, which must
      # see a JSON-null result as a real None value, not as the
      # "undefined"-sentinel string the String-returning #evaluate collapses
      # it to. Deliberately does NOT rescue: the caller decides what a
      # the engine failure means on its own path.
      def evaluate_structured(expr : String) : JSON::Any?
        render_via_jinja_value(expr)
      end

      def evaluate_structured_typed(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        render_via_jinja_value_typed(expr)
      end

      # #evaluate_structured's boxed twin (the engine's own value next to its
      # JSON form, for a caller that must keep the Python type the JSON form
      # demotes), keeping an undefined result as its engine
      # value, so a stored variable template that bottoms out at an unset
      # name is told apart from a genuine None (see whole_span_evaluation).
      def evaluate_structured_with_undefined(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        delegate_to_jinja { jinja_renderer.evaluate_value_with_undefined_typed!(expr) }
      end

      # The same boxed form for a stored variable value: a false
      # else-less inline conditional comes back as its engine value instead
      # of nil, so the variable keeps Jinja's Undefined (issue #2889).
      def evaluate_structured_typed_preserving_cond_undefined(expr : String) : Tuple(KrikriJinja::AnyValue, JSON::Any)?
        delegate_to_jinja { jinja_renderer.evaluate_value_typed_preserving_cond_undefined!(expr) }
      end

      # #render_via_jinja_text, but re-routed through the JSON-compact
      # `#render_via_jinja_string` path ONLY when the result is
      # actually a container; every other case keeps
      # #render_via_jinja_text's own stringification untouched. A ternary's
      # chosen branch can be an arbitrary sub-expression - a filter chain
      # producing a real Array (`x | regex_findall(...) if y else []`,
      # RedHatOfficial.rhel8_pci_dss's own "Set gpgcheck=1 for each yum
      # repo" loop source) is a real counter-example to this file's own
      # "ternary is provably scalar-only" claim near
      # #render_via_jinja_value. Plain #render_via_jinja_text alone stringifies
      # a container result through the engine's own Python-repr Finalizer
      # (`[['a.repo', 'sec1'], ...]`, single-quoted, not valid JSON)
      # instead of this codebase's JSON-compact `VariableLookup#format_
      # value` - the internal render-then-`JSON.parse`-back round trip
      # every loop-template caller relies on (`resolve_loop_template`'s
      # own `parse_list_result`) then fails to parse it, falls through to
      # the array-wrapped scalar fallback, and the WHOLE unparsed repr
      # string became ONE loop item instead of the real list of tuples.
      #
      # `undefined_sentinel` controls what an UNDEFINED result renders as.
      # A ternary WITH an else clause whose CHOSEN branch is undefined
      # (`missing_var if bool_true else 'x'`) renders the codebase's
      # standard "undefined" sentinel - the same thing a bare undefined
      # reference produces on both evaluator entry points (VariableLookup,
      # `JinjaRenderer#evaluate_value!`'s nil convention) - not the empty
      # string the krikri-jinja render Finalizer produces for a top-level
      # Undefined, which made the two entry points disagree with each
      # other (found by bin/differential_fuzz; Ansible fails the task
      # in either shape under StrictUndefined). The else-less ternary
      # (`TRUTHY if COND` with a FALSE cond) passes false and keeps the
      # Finalizer's "": there the empty render is load-bearing for real
      # roles (`{{ '+ent' if
      # vault_enterprise }}{{ '.hsm' if vault_enterprise_hsm }}` suffix
      # concatenation must NOT grow a literal "undefined" text).
      #
      # Formats the value from the ONE evaluation above for every shape -
      # a second render_via_jinja_text pass re-ran the whole expression, so
      # a chosen branch calling a side-effecting lookup (`lookup('pipe',
      # ...)`) ran the command twice instead of Ansible's once.
      private def render_via_jinja_container_safe(expr : String, undefined_sentinel : Bool = true) : String
        value = render_via_jinja_value(expr)
        return undefined_sentinel ? "undefined" : "" if value.nil?
        @lookup.format_value(value)
      end

      # Parses a rendered operand back into structured data, falling
      # back to the raw text as a String when it is not JSON. The
      # parenthesized rescue matters: `return X rescue Y` attaches the
      # rescue to the whole statement in Crystal, discarding Y - every
      # unparseable rendered operand ("local-modules" is not valid JSON)
      # silently fell through instead of returning the String.
      private def parse_rendered(text : String) : JSON::Any
        begin
          BigJson.parse(text)
        rescue JSON::ParseException | ArgumentError
          # ArgumentError is invalid UTF-8 (BigJson's hint regexes and
          # JSON.parse both reject it that way); arbitrary rendered text
          # must fall back to a string rather than raise.
          JSON::Any.new(text)
        end
      end

      # A scalar lookup() hands its plugin's text verbatim to a chained
      # Python method (ansible applies .upper() to the string "true", never
      # to a JSON bool), while a list-form lookup() (wantlist=True/query())
      # keeps its structured sequence. #evaluate_lookup marks the latter, so
      # only then may the rendered text be parsed back as JSON.
      private def lookup_result_value(lookup_rendered : String) : JSON::Any
        return JSON::Any.new(lookup_rendered) unless @lookup_list_form
        @lookup_list_form = false
        parse_rendered(lookup_rendered)
      end

      # #evaluate, but formatting a CONTAINER result the way Ansible
      # renders one into final text - Python's `repr` (`['a', 'b']`),
      # not this codebase's internal JSON-compact form (`["a","b"]`).
      #
      # Deliberately narrow: only a plain variable reference (bare,
      # dotted or indexed) is re-resolved structurally here, because
      # those are the shapes whose value is available WITHOUT re-running
      # the evaluation, and `{{ some_list }}` is where this difference
      # actually shows up. A filter chain still renders through
      # #evaluate's JSON form - see KNOWN_MISSING.md; closing that needs
      # the evaluator to carry structured results out to the final
      # boundary, which is the round trip JinjaRenderer#evaluate_value!
      # warns about.
      #
      # Only VarSubstitutor's outermost `{{ }}` expansion may call this.
      def evaluate_output(expr : String) : String
        # Mixed-text (literal text around a `{{ }}` span) and other final
        # text output renders a datetime through Python's str(datetime)
        # (space-separated), while a whole-span task argument keeps its
        # isoformat JSON form (issue #3613). The context must live on the
        # original method: a reopened `previous_def` patch in another file
        # depends on require order and lost to this definition in the
        # krikri-playbook binary (the krikri_jinja_filters require cycle
        # parsed it first).
        JinjaDateTime.enter_str_output
        begin
          evaluate_output_body(expr)
        ensure
          JinjaDateTime.exit_str_output
        end
      end

      private def evaluate_output_body(expr : String) : String
        rendered = evaluate(expr)

        # Only a result that LOOKS like a container is worth a second,
        # structural look - which keeps the common scalar render at
        # exactly one evaluation.
        return rendered unless container_shaped?(rendered)

        if value = structured_container(expr)
          return @lookup.format_value_output(value)
        end

        # query()/q() always return lists (and lookup(..., wantlist=True) does
        # too), but structured_container deliberately skips lookup calls so a
        # side-effecting lookup never runs twice. The already-rendered result
        # string is the JSON-compact form, so parse THAT and print it as
        # Python repr like Ansible's `[1, 2]` in mixed text. A plain
        # lookup('file', ...) whose content merely looks like JSON is NOT
        # converted: only the list-forcing forms are.
        if list_forcing_lookup?(expr)
          parsed_rendered = begin
            BigJson.parse(rendered)
          rescue JSON::ParseException | ArgumentError
            nil
          end
          if parsed_rendered && parsed_rendered.as_a?
            return @lookup.format_value_output(parsed_rendered)
          end
        end
        rendered
      end

      private def list_forcing_lookup?(expr : String) : Bool
        stripped = expr.strip
        return true if stripped.starts_with?("query(") || stripped.starts_with?("q(")
        return true if stripped.starts_with?("lookup(") && stripped.matches?(/wantlist\s*=\s*(True|true)/)
        # The config lookup returns a NATIVE list for pathspec-typed options
        # (DEFAULT_ROLES_PATH) even without wantlist=True - ansible-core 2.19
        # renders a role's embedded
        # "These are the configured role paths: {{ lookup('config',
        # 'DEFAULT_ROLES_PATH') }}" as Python list repr, not the JSON-compact
        # form. Scalar config lookups (COLOR_OK etc.) never reach this
        # conversion: evaluate_output only consults list_forcing_lookup? when
        # the rendered result is already container-shaped.
        stripped.starts_with?("lookup(") && stripped.matches?(/lookup\(\s*(['"])(ansible\.builtin\.|ansible\.legacy\.)?config\1/)
      end

      # The undefined-typed form of #evaluate: Undefined::INSTANCE when the
      # expression genuinely does not resolve to any value, the rendered
      # String otherwise - which may itself be the literal text
      # "undefined" when a real stored value collides with the sentinel.
      #
      # This is the seam the "undefined"-string sentinel architecture
      # could not cross (KNOWN_MISSING.md's dotted-index collision entry):
      # #evaluate's String return type cannot distinguish a genuine miss
      # from a real value that happens to BE the text "undefined", so any
      # caller that re-checks its own output (`rendered == "undefined"`)
      # misreads the collision as a miss and, under strict-undefined,
      # fails a task Ansible runs. The disambiguation here never
      # compares strings: a rendered "undefined" is demoted to Undefined
      # only when the undefined-typed structural resolver
      # (VariableLookup#resolve - nil on a miss, JSON::Any otherwise)
      # ALSO finds no value. For the plain dotted/bracket chain shapes
      # its strict-undefined and dynamic-dict-key callers feed it, that
      # resolver is complete (quoted/integer/bare/bracket index keys,
      # numeric dot-indexing into lists, dynamic keys via recursion,
      # recursive re-templating of templated bases). Shapes resolve can't
      # parse degrade to the old behavior rather than to a regression:
      # they only reach the ambiguous branch when the render was already
      # the sentinel text.
      def evaluate_or_undefined(expr : String) : String | Undefined
        rendered = evaluate(expr)
        return rendered unless rendered == "undefined"
        @lookup.resolve(expr).nil? ? Undefined::INSTANCE : rendered
      end

      private def container_shaped?(rendered : String) : Bool
        return false if rendered.size < 2
        (rendered.starts_with?('[') && rendered.ends_with?(']')) ||
          (rendered.starts_with?('{') && rendered.ends_with?('}'))
      end

      # Re-resolves *expr* to its structured value, to tell a real
      # container apart from a STRING that merely looks like one (a var
      # holding the text `{"a": 1}` renders identically but must not be
      # reformatted). A plain reference is answered straight from the
      # variable table; anything else goes back through the engine, which
      # evaluates any expression structurally.
      #
      # Skipped entirely for an expression with a side effect
      # (`lookup('pipe', ...)` and friends), which must never run twice.
      # Delegates to the shared guard so this path cannot drift and miss
      # non-pipe lookups, the q() alias or custom filter plugins: a second
      # render would run those side effects twice.
      private def side_effecting_call?(expr : String) : Bool
        Krikri.probe_has_side_effecting_call?(expr, @vars)
      end

      private def structured_container(expr : String) : JSON::Any?
        value =
          if expr.matches?(REGEX_PLAIN_REFERENCE)
            resolved = @lookup.resolve(expr)
            # resolve on a bare name returns a lazily-templated var's own
            # stored `{{ }}` text (a STRING, never a container), so the
            # container test below would always miss and the output path
            # would fall back to the JSON-compact render. Ansible's templar
            # resolves a lazily-templated value recursively at the use site
            # (tehtbl.ntp's `ntp_packages` default chain shows Python repr
            # `['ntp']` in the task banner, not `["ntp"]`), so re-run the
            # stored template through the same re-render entry the vars
            # lookup uses - but never for a value whose own template calls
            # a lookup, which must not run twice.
            if resolved && (rv = resolved.raw).is_a?(String) && !side_effecting_call?(rv)
              @lookup.rerender_var_value(resolved, expr)
            else
              # A stored CONTAINER is resolved here raw - but its
              # elements can still carry their own unrendered `{{ }}`
              # strings, and Ansible resolves a referenced variable
              # recursively, rendering each nested string BEFORE the
              # repr interpolation: a var
              # `dirs: ["{{ prefix }}", "{{ prefix }}/build"]`
              # (timorunge.custom_nginx, GitHub issue #282) reprs into
              # mixed text as `['/usr/local/nginx', ...]`, never as
              # `['{{ prefix }}', ...]`; the role then hashes that repr
              # text, so every raw leaf hashed differently from ansible.
              # Re-render through the same helper the plain-lookup
              # fallback uses (unsafe gates + hostvars scope included);
              # a nil from its unsafe gates - the render refused on
              # purpose - must leave the verbatim raw in place
              # (ansible-core's AnsibleUnsafe semantics), and non-string
              # scalars never entered it at all.
              retemplated_lookup_value(resolved, expr) || resolved
            end
          elsif side_effecting_call?(expr)
            nil
          else
            render_via_jinja_value(expr)
          end

        return nil unless value
        raw = value.raw
        (raw.is_a?(Array) || raw.is_a?(Hash)) ? value : nil
      rescue KrikriJinja::TemplateError | Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | Krikri::PythonLookupRunner::LookupError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError
        nil
      end

      # A plain variable reference: name, dotted path, bracket index.
      # No filters, operators, calls or literals - matching
      # REGEX_BARE_VAR_REF's spirit in variable_substitutor.cr.
      # Dotted NUMERIC parts (`.0`, Jinja's list-index shorthand) are
      # plain references too: excluding them sent `l.0.0` to the Jinja
      # fallback, whose stringification loses the container's native
      # shape (`structured_container` saw a JSON TEXT string, not a
      # dict, so a mixed-text `parent={{ l.0.0 }}` rendered
      # `{"name":"s1"}` where Ansible renders Python repr
      # `{'name': 's1'}`
      # apply_dotted_parts owns the Array-vs-Hash-key decision.
      REGEX_PLAIN_REFERENCE = /\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\.[0-9]+|\[(?:-?\d+|'[^']*'|"[^"]*")\])*\z/

      # Evaluate any expression and return its string result. #evaluate_text
      # splits out the inline ternary first: its COND commonly contains a
      # comparison, which must stay scoped to COND rather than being
      # evaluated against the whole expression.
      def evaluate(expr : String) : String
        result = evaluate_text(expr)
        VarSubstitutor.taint_result(@vars, expr, JSON::Any.new(result))
        result
      end

      private def raise_ternary_undefined(ex : KrikriJinja::TemplateError, expr : String) : Nil
        return unless Krikri.probe_has_side_effecting_call?(expr, @vars)
        return unless ex.kind == KrikriJinja::ErrorKind::Undefined
        wording = Krikri.jinja_attribute_miss_wording(ex)
        raise UndefinedVariableError.new(wording, Krikri.undefined_message_blamed_name(ex.raw_message))
      end

      private def evaluate_text(expr : String) : String
        return evaluate_nested_test(expr) if nested_test?(expr)

        if ternary = split_ternary(expr)
          # engine-first delegation, ternary construct (after boolean_logic?
          # below): Jinja2's inline ternary is right-associative
          # (`a if b else c if d else e` chains) and its condition can
          # itself be any expression, including one this hand-rolled
          # evaluator's OWN #split_ternary/#evaluate_ternary don't fully
          # agree on (they recurse back into #evaluate for the chosen
          # branch, which happens to make simple right-associative
          # chaining work, but the split is still a string heuristic,
          # not a real parse). `omit` and the `is failed`/etc.
          # register-result tests - the two things that had to be ported
          # to the engine before the first construct (boolean_logic? below)
          # could safely swap - are already available here for free,
          # since they're bound in `JinjaRenderer`'s own shared vars
          # context, not specific to that branch. See
          # #render_via_jinja_container_safe's own comment for why a
          # ternary needs it instead of plain #render_via_jinja_text.
          begin
            render_via_jinja_container_safe(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            raise Krikri.slice_render_error(ex) if Krikri.slice_template_error?(ex)
            raise_ternary_undefined(ex, expr)
            evaluate_ternary(ternary)
          end
        elsif ternary_no_else = split_ternary_no_else(expr)
          begin
            render_via_jinja_container_safe(expr, undefined_sentinel: false)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            raise Krikri.slice_render_error(ex) if Krikri.slice_template_error?(ex)
            raise_ternary_undefined(ex, expr)
            evaluate_ternary_no_else(ternary_no_else)
          end
        elsif boolean_logic?(expr)
          # A full boolean expression (`X is failed or Y != Z`, `A and
          # B`) as a `{{ }}` span's entire content, most commonly a
          # set_fact: value - Ansible/Jinja2 evaluates `or`/`and`/
          # `is` tests identically whether they sit inside a bare when:
          # or a `{{ }}` substitution, but this evaluator (the "plain"
          # one used for {{ }} spans) had no concept of any of the
          # three; only ConditionalEvaluator (used for bare when:/
          # failed_when:/assert conditions) did. Without engine delegation
          # here a bare boolean expression fell through to a plain variable
          # lookup on the literal text.
          #
          # BUT: Jinja2's `or`/`and` are value-selectors, not pure
          # boolean operators - `X or Y` evaluates to X itself (not
          # "True") when X is truthy, only falling through to Y when X
          # isn't. `ConditionalEvaluator.evaluate(...) ? "True" :
          # "False"` is only correct when every operand is ALREADY a
          # boolean condition (comparisons/is-tests) - it's wrong the moment an operand is a plain
          # value expression, e.g. `groups | default([]) | join(',') or omit`,
          # which must resolve to the joined string (or the omit sentinel),
          # not the literal text "True"/"False". #evaluate_value_or_and
          # only engages for that plain-value shape (single top-level
          # `or`, neither side looking like a real boolean condition)
          # and returns nil otherwise, leaving the boolean-coercion
          # fallback below untouched for genuine conditions.
          #
          # Engine-first: the engine's recursive-descent parser gets
          # precedence right by construction, unlike string-heuristic
          # dispatch. Tries the engine first (`render!`, which raises
          # instead of `JinjaRenderer#render`'s give-back-the-text
          # failure mode); falls back to the hand-rolled path on any
          # failure. `is failed`/`changed`/`skipped`/`succeeded`/
          # `success` and the `omit` magic variable are bound in the
          # engine's context (see jinja_filters.cr's `result_field`
          # tests and JinjaRenderer#prepare_var's `omit` binding).
          begin
            render_via_jinja_text(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            raise Krikri.slice_render_error(ex) if Krikri.slice_template_error?(ex)
            evaluate_value_or_and(expr) || (ConditionalEvaluator.evaluate(expr, @vars) ? "True" : "False")
          end
        else
          evaluate_expr(expr)
        end
      end

      # Whether *expr* has a top-level (outside quotes/brackets/parens)
      # ` or `, ` and `, or ` is ` - the three Jinja/Ansible boolean-logic
      # keywords ConditionalEvaluator natively understands but this
      # evaluator otherwise doesn't. Depth-aware for the same reason
      # #top_level_keyword_index already is elsewhere in this file: a
      # nested `(a is defined) or b`'s own " is " inside the parens must
      # not trip this at the outer level (ConditionalEvaluator's own
      # recursive descent already handles that correctly once the whole
      # expression is handed to it).
      # Memoized by literal `expr` text, process-wide: the ternary and
      # boolean_logic? shape checks below are pure string scans (only
      # #top_level_keyword_index) with no `@vars` access, so which of the
      # dispatch shapes an expr's TEXT has is a constant - but the render
      # outcome is not (whether the engine render raises depends on a
      # variable's runtime TYPE), so only the classification is cached,
      # never the render result; each call still renders fresh.
      @@split_ternary_cache = Hash(String, {String, String, String}?).new
      @@split_ternary_no_else_cache = Hash(String, {String, String}?).new
      @@boolean_logic_cache = Hash(String, Bool).new

      # All three caches are keyed on raw expression TEXT, and an
      # expression can legitimately vary per loop item (`assert:`'s
      # `that: "{{ item.a }} == 'x'"` finalizes to different text per
      # item) - unbounded growth over a long run. The memoized values
      # are PURE functions of the text, so resetting is always safe; a
      # reset only costs re-computation.
      MEMO_CACHE_MAX_ENTRIES = 10_000

      private def memo_cache_full?(*caches : Hash) : Bool
        caches.any?(&.size.>=(MEMO_CACHE_MAX_ENTRIES))
      end

      # `and`/`or`/inline-if expressions are split first; their parts come
      # back through #evaluate on their own.
      private def nested_test?(expr : String) : Bool
        TestPrecedence.nested?(expr) && !top_level_keyword_index(expr, " or ") &&
          !top_level_keyword_index(expr, " and ") && !top_level_keyword_index(expr, " if ")
      end

      private def evaluate_nested_test(expr : String) : String
        value = ConditionalEvaluator.nested_test_value(expr, @vars)
        value ? @lookup.format_value(value) : "undefined"
      rescue e : RenderExpressionError
        # The `{{ }}` surfaces word an operand TypeError through this class.
        raise PlusMinusOperandError.new(e.message.to_s)
      end

      private def boolean_logic?(expr : String) : Bool
        return @@boolean_logic_cache[expr] if @@boolean_logic_cache.has_key?(expr)

        result = !top_level_keyword_index(expr, " or ").nil? ||
                 !top_level_keyword_index(expr, " and ").nil? ||
                 !top_level_keyword_index(expr, " is ").nil?
        @@boolean_logic_cache.clear if memo_cache_full?(@@boolean_logic_cache)
        @@boolean_logic_cache[expr] = result
        result
      end

      # Tokens whose presence on one side of a top-level `or`/`and` mean
      # that side is a genuine boolean condition (comparison, is-test,
      # negation, or another nested or/and) rather than a plain value -
      # in that case the whole expression must keep going through
      # ConditionalEvaluator's boolean coercion instead of #evaluate_
      # value_or_and's value-passthrough semantics.
      BOOLEAN_CONDITION_TOKENS = [" is ", " in ", " not ", "==", "!=", "<=", ">=", " and ", " or "]

      private def looks_like_condition?(expr : String) : Bool
        stripped = expr.strip
        BOOLEAN_CONDITION_TOKENS.any? { |tok| stripped.includes?(tok) } || stripped.starts_with?("not ")
      end

      # Real Python/Jinja2 truthiness of an already-rendered string
      # value (this evaluator's #evaluate always returns String) - only
      # an empty string and the canonical falsy rendered forms ("False",
      # "None", "0", "[]", "{}", the omit sentinel) are falsy; a lowercase
      # "false"/"none" can only be a genuine string (rendered booleans/None
      # are capitalized, see VariableLookup#format_value), so Python treats
      # it as truthy. Everything else is truthy.
      private def truthy_string?(value : String) : Bool
        return false if value.empty?
        !{"False", "None", "0", "[]", "{}", OMIT_SENTINEL}.includes?(value)
      end

      # Value-selector `or`/`and` (`X or Y` returns X itself when X is
      # truthy, not the literal text "True") - only engages for the
      # single-top-level-operator, no-nested-condition shape; returns
      # nil for anything else so the caller falls back to full boolean
      # coercion via ConditionalEvaluator.
      private def evaluate_value_or_and(expr : String) : String?
        if idx = top_level_keyword_index(expr, " or ")
          evaluate_value_or(expr, idx)
        elsif idx = top_level_keyword_index(expr, " and ")
          evaluate_value_and(expr, idx)
        end
      end

      private def evaluate_value_or(expr : String, idx : Int32) : String?
        return nil if top_level_keyword_index(expr, " and ") || top_level_keyword_index(expr, " is ")
        left = expr[0...idx].strip
        right = expr[(idx + 4)..].strip
        return nil if looks_like_condition?(left) || looks_like_condition?(right)

        left_val = evaluate_operand(left)
        return left_val if truthy_string?(left_val)
        evaluate_operand(right)
      end

      private def evaluate_value_and(expr : String, idx : Int32) : String?
        return nil if top_level_keyword_index(expr, " is ")
        left = expr[0...idx].strip
        right = expr[(idx + 5)..].strip
        return nil if looks_like_condition?(left) || looks_like_condition?(right)

        left_val = evaluate_operand(left)
        return left_val unless truthy_string?(left_val)
        evaluate_operand(right)
      end

      # `omit` isn't a real variable - it's a magic bareword sentinel
      # (Ansible's own way to conditionally drop a module param
      # entirely), only ever meaningful as an operand here, never
      # resolvable via a normal variable lookup.
      private def evaluate_operand(expr : String) : String
        return OMIT_SENTINEL if expr == "omit"
        evaluate_expr(expr)
      end

      private def evaluate_expr(expr : String) : String
        if result = evaluate_expr_bare_literal(expr)
          return result
        end
        if result = evaluate_expr_bare_call(expr)
          return result
        end
        if result = evaluate_expr_operator(expr)
          return result
        end
        evaluate_expr_access(expr)
      end

      private def evaluate_expr_bare_literal(expr : String) : String?
        # A bare boolean literal (`true`/`false`/`True`/`False`), as
        # opposed to a quoted string one - Ansible/Jinja2 accepts
        # both spellings as literals. Checked before anything else falls
        # through to a plain variable lookup on the literal identifier
        # text itself (always undefined).
        #
        # engine-first delegation, "bare literals" construct (first
        # #evaluate_expr sub-piece): tries the engine first, same
        # render_via_jinja_text/rescue pattern as constructs 1-3. Found a
        # latent inconsistency doing this: the old unconditional
        # `expr.downcase` returned lowercase "true"/"false" here, at odds
        # with every other boolean-producing path in this codebase
        # (ConditionalEvaluator, ComparisonEvaluator's own construct-3
        # convergence, VariableLookup) which all produce capitalized
        # "True"/"False" (real Python/Jinja2 `str(bool)` convention) -
        # this branch was simply never reached with the engine unavailable
        # for a bare literal, since the engine renders `{{ true }}`/
        # `{{ false }}` as "True"/"False" like Ansible does, so the
        # divergence never showed up in practice. Kept as the fallback
        # (unchanged) for the case the engine itself is ever unavailable.
        if expr == "true" || expr == "false" || expr == "True" || expr == "False"
          return begin
            render_via_jinja_text(expr)
          rescue KrikriJinja::TemplateError
            expr.downcase
          end
        end

        # A bare numeric literal as the WHOLE expression (`{{ 5 }}`,
        # `{{ 5.7 }}`) or a leading-paren-wrapped one that recurses back
        # here (`{{ (5) | int }}`'s own `evaluate("5")` re-entry) - never
        # checked anywhere in this dispatch chain on its own (only ever
        # as an *operand* inside a `+`/`-`/`*`/`/` expression, via
        # #resolve_plus_operand's own identical check), so it fell all
        # the way through to a plain variable-name lookup on the literal
        # digit text itself, always undefined - e.g. a literal float/int
        # piped straight into a filter (`{{ 256.0 | int }}`).
        if literal = numeric_literal(expr)
          # Engine-first, same pattern as above: the engine's lexer
          # accepts the full Jinja2 number grammar (decimal and float
          # literals, scientific notation like `1e10`, `_` separators
          # like `1_000`, and 0x/0o/0b radix prefixes), rendering the
          # same values Ansible does. A genuine engine TemplateError
          # falls back to the already-parsed literal value.
          return begin
            render_via_jinja_text(expr)
          rescue KrikriJinja::TemplateError
            @lookup.format_value(literal)
          end
        end

        # A bare quoted string literal (`{{ 'some.url/with.dots' }}`,
        # the whole `{{ }}` span, no filter/operator at all) - previously
        # unchecked anywhere in this dispatch chain, so a literal
        # containing a `.` (routine for a URL or IP address, e.g. a
        # `lookup('url', ...)` argument built via `+` concatenation and
        # re-evaluated as its own bare operand) fell through to the
        # `expr.includes?(".")` dotted-lookup branch further down, which
        # treated the literal text - quotes included - as a dotted
        # variable PATH rather than a string value, always undefined.
        #
        # `sole_quoted_literal?` (not the plain `quoted_string_literal`
        # every other bare-literal check in this file already uses)
        # matters here specifically: this check runs before the `+`
        # splitter below, and `quoted_string_literal` only looks at the
        # FIRST and LAST characters - `'a' + var + 'b'` also starts and
        # ends with `'`, so the plain check wrongly swallowed the whole
        # `+` chain as one "literal", stripping just the outer quotes
        # and leaving the middle ` + var + ` as literal garbage text.
        # (A URL argument built as `'https://...v' + version + '/...'`
        # is exactly this shape.)
        if literal = sole_quoted_literal?(expr)
          # Engine-first, same pattern as above. `sole_quoted_literal?` itself never
          # unescapes anything (a literal `\'` inside the string comes
          # back with the backslash still attached) - the engine's real
          # string-literal parsing does unescape, so a successful engine
          # render is MORE correct than the fallback here, not just
          # equivalent; the fallback (this method's own raw extraction)
          # only engages if the engine itself fails on the literal.
          return begin
            render_via_jinja_text(expr)
          rescue KrikriJinja::TemplateError
            literal
          end
        end

        nil
      end

      private def evaluate_expr_bare_call(expr : String) : String?
        # Each `name(args)` shape gets its own predicate-and-evaluate
        # method below; the first match wins, exactly as the original
        # inline if-chain did. (Kept as separate methods rather than one
        # big if/elsif to keep this dispatch readable - and under ameba's
        # cyclomatic-complexity ceiling.)
        evaluate_bare_lookup_call(expr) ||
          evaluate_bare_lookup_chained_call(expr) ||
          evaluate_bare_query_call(expr) ||
          evaluate_bare_range_call(expr) ||
          evaluate_bare_dict_call(expr)
      end

      # A `default=undef()` env lookup that stayed undefined is a strict
      # failure only when the span is strict and the consuming shape does not
      # tolerate an undefined - a leading default()/d()/type_debug or an
      # is-defined test consumes the sentinel like ansible's undefined marker.
      private def enforce_strict_lookup_undefined(tolerant : Bool = false) : Nil
        if undef_var = @lookup_undef_default
          @lookup_undef_default = nil
          if !tolerant && VarSubstitutor.strict_span_active?
            raise UndefinedVariableError.new("The environment variable '#{undef_var}' is not set.")
          end
        end
        if term = @lookup_undefined_term
          @lookup_undefined_term = nil
          if !tolerant
            raise LookupUndefinedMarkerError.new("'#{term}' is undefined", term)
          end
        end
      end

      # `lookup('first_found', ffparams)` - Ansible's lookup()
      # function call syntax (distinct from a `|` filter chain), used
      # to pick an OS-version-specific vars file:
      # `include_vars: "{{ lookup('first_found',
      # ffparams) }}"` where ffparams is `{files: [...], paths: [...]}`.
      # Checked first (function-call syntax, not an operator) since
      # nothing else in this dispatch chain understands `name(args)` at
      # all - it fell through everywhere else to a plain variable
      # lookup on the literal text "lookup('first_found', ffparams)",
      # always undefined.
      private def evaluate_bare_lookup_call(expr : String) : String?
        return nil unless bare_call?(expr, "lookup(")
        lookup_rendered = evaluate_lookup(expr[7..-2])
        # A `default=undef()` env lookup on a missing variable is
        # genuinely undefined in ansible-core, with the plugin's own hint
        # as the failure message ("The environment variable 'X' is not
        # set."): a strict consumer must fail
        # the task and an `is defined` guard must answer False (the
        # guard's unresolvable-template probe renders this same span
        # strictly and turns the raise into the False verdict), never
        # sail on with an empty-string value the way the lenient sentinel
        # alone reads. A bare call has no downstream filter to tolerate
        # the undefined, so the raise is unconditional under an active
        # strict span - the `| default(...)`-guarded shape is decided at
        # #evaluate_with_filter_fallback instead, where the consuming
        # filter is visible.
        enforce_strict_lookup_undefined
        # A scalar lookup() whose result ansible-core could not ",".join
        # (a non-string element - an int, or a BIGINT_SENTINEL_PREFIX-
        # marked wide int) keeps the real LIST (issue #695), and since
        # issue #698 a length-1 non-string result unwraps to its element
        # outright. Inside rendered text both shapes must render the way
        # Ansible renders the value: Python repr ("X [1, 2] Y" / a bare
        # dict or int), not this codebase's internal JSON-compact form.
        # The list-kept decision comes from the dispatch itself
        # (#evaluate_lookup's list_form branches set #lookup_list_form) -
        # never from the returned text's shape, so a lookup('file') whose
        # content merely looks like JSON keeps its verbatim text exactly
        # as before (its result is a joined str, and joined results never
        # set the flag).
        if @lookup_list_form
          @lookup_list_form = false
          lookup_parsed = begin
            BigJson.parse(lookup_rendered)
          rescue JSON::ParseException | ArgumentError
            nil
          end
          if result = lookup_parsed
            return @lookup.format_value_output(result) unless result.raw.is_a?(String)
          end
        end
        lookup_rendered
      end

      # `lookup(...).method()` chained directly with no `|` filter at
      # all (a bare `{{ }}` mustache, not a filter chain - the sibling
      # bug to filter_chain_special_head's own lookup( branch, same
      # root cause: bare_call? above requires lookup(...)'s own
      # matching close paren to be expr's LAST character, which is
      # false once a method call like `.splitlines()` follows it, so
      # this bare-mustache shape fell through to a plain variable-name
      # lookup on the whole literal text and always resolved
      # "undefined").
      private def evaluate_bare_lookup_chained_call(expr : String) : String?
        return nil if !expr.starts_with?("lookup(") || top_level_pipe?(expr)
        return nil unless close_idx = matching_close_paren_index(expr, 6)
        suffix = expr[(close_idx + 1)..]
        # Only a genuine `.method()` continuation, not a ` | filter`
        # chain (that's a different expression shape entirely,
        # already handled by top_level_pipe?/split_chain further
        # down this dispatch - `lookup(...) | default(...)` and
        # `lookup(...).splitlines() | length` (a method call
        # FOLLOWED by a filter, top_level_pipe? is true for both)
        # must fall through to it unchanged, not be swallowed here;
        # filter_chain_special_head's own lookup( branch has the
        # equivalent fix for the pipe case).
        return nil unless suffix.lstrip.starts_with?('.')

        lookup_rendered = evaluate_lookup(expr[7...close_idx])
        # Same strict-undefined raise as the bare call above: a chained
        # `.method()` call consumes the value just as strictly in ansible
        # (an attribute/method access on an undefined value raises there).
        enforce_strict_lookup_undefined
        result = lookup_result_value(lookup_rendered)
        result = @lookup.apply_method_suffix(result, suffix) || result
        result.raw.is_a?(String) ? result.as_s : result.to_json
      end

      # `query('first_found', params)` - Ansible's OTHER lookup-
      # invocation syntax; unlike `lookup(...)` (which comma-joins a
      # multi-result lookup into a scalar string unless `wantlist=True`
      # is passed explicitly), `query(...)` is Ansible's own
      # `lookup(..., wantlist=True)` shorthand and ALWAYS returns a
      # real list - the standard modern idiom for `loop: "{{
      # query('first_found', params) }}"` (picking an OS-specific vars
      # file to include, one candidate per iteration). Previously
      # entirely unrecognized - `bare_call?` only ever matched
      # "lookup(", so this fell through to a plain variable-name
      # lookup on the literal text, always "undefined".
      private def evaluate_bare_query_call(expr : String) : String?
        # `q(...)` - Ansible's documented short alias for `query(...)`
        # (same lookup-plugin dispatch, always the list form). Previously
        # unrecognized - this fell through to a plain variable-name lookup
        # on the literal text `q('first_found', include_files, ...)`,
        # always "undefined" - found live benchmarking nephelaiio.devtools.
        # No prefix collision with `query(` itself ("query(" does not start
        # with "q(") nor with any other builtin (`quote(` etc. lack the
        # paren right after the q).
        result = if bare_call?(expr, "query(")
                   evaluate_query(expr[6..-2])
                 elsif bare_call?(expr, "q(")
                   evaluate_query(expr[2..-2])
                 end
        # Strict-undefined provenance, consumed exactly like the bare
        # lookup() sites above (verified vs ansible-core 2.21.6):
        # `query('env', 'X', default=undef())` returns a LIST holding
        # the undefined element, so a bare strict consumer fails the
        # task with the env plugin's own hint ("The environment
        # variable 'X' is not set."). The guarded shapes never reach
        # here - `| default(...)` fails the same way in real ansible
        # (the list is defined, its element is undefined), and
        # `is defined` answers True on the list - so clearing here
        # only keeps this call's provenance from leaking into a
        # later lookup on this evaluator.
        enforce_strict_lookup_undefined
        result
      end

      # `range(...)` - Jinja2/Python's function-call range syntax,
      # commonly used as a `loop:` source (`loop: "{{ range(1, 11) |
      # list }}"`) rather than the engine's own `with_sequence:`
      # keyword. Checked here (bare, no filter chain) for the no-filter
      # case; the filter-chain case (`range(...) | list`) is handled in
      # evaluate_with_filter's own base-value resolution, since a bare
      # `range(` prefix check there would otherwise never be reached -
      # top_level_pipe? routes any expression with a `|` straight past
      # this method into evaluate_with_filter before this line runs.
      private def evaluate_bare_range_call(expr : String) : String?
        return nil unless bare_call?(expr, "range(")

        # Engine-first via #render_via_jinja_value: `range()`'s raw-value
        # Unlike `dict()` just below, `range()`'s raw-value output matches
        # the hand-rolled path.
        begin
          render_via_jinja_formatted(expr)
        rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
          raise ex
        rescue KrikriJinja::TemplateError
          @lookup.format_value(evaluate_range(expr[6..-2]))
        end
      end

      # `dict(iterable)` - Ansible's Templar exposes actual
      # Python's `dict` builtin (not Jinja2's own `**kwargs`-only
      # `dict` global), which also accepts a single positional
      # argument: an iterable of [key, value] pairs (e.g. a checksum
      # lookup built with `dict(raw.splitlines() | map(...) | ...)`).
      # Only the single-positional-arg form is implemented here;
      # `dict(a=1, b=2)` keyword form is the engine's `dict` global,
      # reached via the full engine renderer.
      private def evaluate_bare_dict_call(expr : String) : String?
        return nil unless bare_call?(expr, "dict(")

        # Engine-first: the engine's `dict()` builds the single
        # positional-iterable form (mapping, or list/tuple of 2-element
        # pairs) and raises cleanly otherwise - same
        # `render_via_jinja_value`/rescue pattern as `range()` above,
        # `evaluate_dict_call` unchanged as the fallback.
        begin
          render_via_jinja_formatted(expr)
        rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
          raise ex
        rescue KrikriJinja::TemplateError
          @lookup.format_value(evaluate_dict_call(expr[5..-2]))
        end
      end

      # @comparison.evaluate returns Crystal's own lowercase "true"/
      # "false" (Bool#to_s); a comparison that IS a whole `{{ }}`
      # expression's entire content renders that text directly to the
      # user (a debug: msg:, etc.), where real Python/Jinja2 always
      # capitalizes - matches the ternary swap's own identical fix
      # elsewhere in this file.
      private def capitalize_bool_text(text : String) : String
        case text
        when "true"  then "True"
        when "false" then "False"
        else              text
        end
      end

      private def evaluate_expr_operator(expr : String) : String?
        # Check for comparison operators FIRST (before filters)
        if has_comparison?(expr)
          # Engine-first, falling back to @comparison. `@comparison.evaluate`
          # returns lowercase "true"/"false" (`Bool#to_s`); the engine
          # renders Python/Jinja2's capitalized "True"/"False", and the
          # fallback is capitalized via #capitalize_bool_text. The
          # in-class consumer #truthy_string? checks only "False".
          return begin
            render_via_jinja_text(expr)
          rescue err : KrikriJinja::TemplateError
            if Krikri::PlusMinusOperandError.zero_division_message?(err.raw_message)
              raise Krikri::PlusMinusOperandError.new(err.raw_message)
            end
            # The fallback below would evaluate the comparison again, running
            # a side-effecting lookup a second time; the engine's failure is
            # the expression's own failure.
            if Krikri.probe_has_side_effecting_call?(expr, @vars)
              if original = Krikri::EngineErrorStash.take
                raise original
              end
              if py = Krikri::PlusMinusOperandError.from_engine_message(err.raw_message)
                raise py
              end
              if err.kind == KrikriJinja::ErrorKind::Type &&
                 err.raw_message.matches?(/\A'[<>]=?' not supported between instances of/)
                raise Krikri::VariableSubstitutor::ComparisonTypeError.new(err.raw_message)
              end
              if detail = Krikri::LookupPluginError.executed_detail(err.message)
                raise Krikri::LookupPluginError.from_engine_error(detail)
              end
              raise err
            end
            # The lenient render consumed an undefined value (an attribute
            # missing on a registered result, a name nothing defines): real
            # Jinja2 raises at that READ - "object of type 'dict' has no
            # attribute 'stdout'", "'missing_var' is undefined" - and
            # ansible fails the task with that wording (#1732). The
            # hand-rolled fallback below never
            # reaches the read: it resolves the operand to JSON null, so the
            # task died with Python's NoneType ordering TypeError instead.
            # Only the strict probe can recover the wording real produces; it
            # declines (nil) for evaluator gaps and for genuinely
            # incomparable operands, which keep the ComparisonEvaluator
            # TypeError below.
            #
            # `first`/`last` over an EMPTY sequence is Jinja's StopIteration,
            # not an undefined READ: real renders it as a filter runtime
            # failure, which the conditional/arg-finalization layers word
            # from FilterFailureError (issue #548). Escalating it here
            # turned a `when:`'s expected conditional-evaluation failure
            # into an uncaught UndefinedVariableError that killed the run.
            #
            # The probe renders the expression again, so an expression that
            # already ran a side-effecting lookup/query must not be probed:
            # real templates it once (issue #3679).
            if !Krikri.probe_has_side_effecting_call?(expr, @vars) &&
               (failure = Krikri.strict_undefined_probe_failure(expr, @vars, decode: @decode)) &&
               !failure.message.ends_with?("sequence was empty.")
              raise UndefinedVariableError.new(failure.message, failure.blamed_name)
            end
            capitalize_bool_text(@comparison.evaluate(expr))
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          end
        end

        # A leading unary `+`/`-` whose operand is the WHOLE rest of the
        # expression (no top-level binary operator or filter in it) must
        # not reach the `+`/`-` splitters - a bare `+s`/`+true`/`-'abc'`
        # previously split `+` as a binary operator with an empty left
        # operand (or fell through to the plain lookup for `-`). The
        # engine-first render already knows Python's unary-sign semantics
        # and wording (e.g. `+true` -> 1, `bad operand type for unary +`);
        # on an engine gap fall back to the hand-rolled unary operand
        # resolver so it can raise its own operand error.
        if leading_unary_sign_operand?(expr)
          return begin
            render_via_jinja_formatted(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            if unary = unary_sign_operand(expr.strip, strict: true)
              return @lookup.format_value(unary)
            end
            raise ex
          end
        end

        # Check for top-level `-` subtraction - specifically datetime
        # subtraction (`to_datetime(...) - to_datetime(...)`, whose
        # timedelta `.days` can then be read)
        # and plain numeric subtraction. Which literal `-`s actually
        # count as the operator is #binary_minus_at?'s question: real
        # ansible (issue #338) showed Jinja's lexer never required
        # spacing for it - `{{ python3-pkgs }}` arrives as the
        # subtraction `python3 - pkgs` and its strict templar fails the
        # task with "'python3' is undefined". Like `+`, must come
        # before the filter check: `|` binds tighter than
        # `-`, so each side may still carry its own filter chain
        # evaluated independently.
        #
        # engine-first delegation, arithmetic `-` construct: same
        # try-engine-first, fall-back-to-the-exact-previous-code pattern
        # as the other converged constructs (mult/div, `~`, filter
        # chains). Probed across numeric int/float/bool mixes, every
        # non-numeric operand class (strings, lists, null, undefined),
        # and bare datetime subtraction - every non-numeric class raises
        # in the engine and falls back identically, and undefined operands
        # match. The one divergence (bare `(a | to_datetime) - (b |
        # to_datetime)` with no `.days` suffix) produces a real
        # structured timedelta where the hand-rolled path silently
        # produced "" - see issue #3318's sub-issues. Uses the raw-value
        # path, not #render_via_jinja_text: a datetime result converts back
        # as a structured Hash, and #render_via_jinja_text's the engine-side
        # stringification would Python-repr it instead of going through
        # this codebase's own `format_value`.
        if minus = split_top_level_minus(expr)
          left_expr, right_expr = minus
          return begin
            render_via_jinja_formatted(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue KrikriJinja::TemplateError
            evaluate_minus(left_expr, right_expr)
          end
        end

        # Check for top-level `+` concatenation (list/string/number), e.g.
        # `mountpoints_list + ['/dev', '/dev/shm', '/run', '/tmp']`, or
        # `acc | default([]) + [item]` - a common Jinja2 idiom for a
        # self-referential set_fact appending literal entries onto a
        # list. Must come before both the filter check below (Jinja
        # binds `|` tightly to its immediate left operand only - `acc |
        # default([]) + [item]` is `(acc | default([])) + [item]`, not
        # `acc | (default([]) + [item])`, so `+` is the outer, lower-
        # precedence split here) and the generic "[" check further down,
        # which would otherwise misparse the whole expression as
        # `var[key]` off a literal array operand's own brackets.
        if segments = split_top_level_plus(expr)
          # Strict operand-class gate, BEFORE the engine-first attempt:
          # the krikri-jinja engine is lenient on every strict class (probe:
          # undefined operand stringifies "", null renders its "None"
          # repr, an omit operand its sentinel text, list + int APPENDS)
          # and succeeds where Ansible hard-fails the task - so a
          # raise from the fallback below would never even be reached.
          # Runs the hand-rolled operand resolution + combination once
          # for validation only; only its OWN strict verdict propagates,
          # any other internal raise (a filter-chain operand this
          # evaluator can't resolve, say) means "cannot validate
          # conservatively" and leaves the engine-first attempt
          # untouched. lookup(...)/query(...) operands are skipped
          # entirely - same second-execution guard
          # Krikri.bracket_index_failure_message applies.
          return evaluate_plus(segments) if validate_plus_operands_strictly(expr, segments)
          # engine-first delegation, arithmetic `+` construct: same
          # try-engine-first, fall-back-to-the-exact-previous-code
          # pattern as the `-` swap above. Probed across string
          # concatenation (the dominant real-role shape), numeric
          # int/float/bool mixes, list concatenation, dict/array-literal
          # operands, recursive re-templating of operand values, and
          # every non-numeric operand class - all matched except the
          # divergences documented in CRINJA_PHASE2_REPORT.md (notably
          # int + float, which Jinja adds numerically and the
          # hand-rolled path below string-concatenates). Uses the
          # raw-value path (like the filter-chain construct, NOT the
          # scalar-only #render_via_jinja_text): a `+` chain can produce a
          # container (`list1 + list2`), whose result must format
          # through `format_value`'s JSON-compact form, not the engine's
          # Python-repr Finalizer.
          return begin
            render_via_jinja_formatted(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            if ex.kind == KrikriJinja::ErrorKind::Type
              gem = ex.raw_message
              # An engine-only Python object the hand-rolled evaluator
              # cannot type (range(), namespace(), a bound method): the
              # engine's own TypeError already carries real's wording.
              if gem.includes?("'range'") || gem.includes?("'Namespace'") ||
                 gem.includes?("'Cycler'") || gem.includes?("'Joiner'") ||
                 gem.includes?("'method'") || gem.includes?("'function'")
                raise PlusMinusOperandError.new(gem)
              end
            end
            evaluate_plus(segments)
          end
        end

        # Top-level `*`/`/`/`//` arithmetic - entirely unimplemented
        # before (neither this dispatch nor #resolve_plus_operand's own
        # `+`/`-`-operand resolution recognized them at all), so even a
        # bare `{{ 10 / 2 }}` rendered the literal string "undefined".
        # (e.g. `(file_size / 1024 / 1024) | int` converting bytes to MB.)
        # Checked after both `-` and
        # `+` (so `2 + 3 * 4` still splits on `+` first, each side
        # separately reaching this check via #resolve_plus_operand,
        # matching Jinja2's normal precedence - `*`/`/` bind
        # tighter than `+`/`-`) but before the filter/literal/variable
        # checks further down.
        if mult_div = split_top_level_mult_div(expr)
          parts, ops = mult_div
          return evaluate_mult_div(expr, parts, ops)
        end

        # Jinja2's `~` string-concatenation operator (distinct from `+`,
        # which errors on mismatched operand types - `~` always
        # stringifies both sides first). Without `~` handling a tilde
        # expression fell through to a plain variable lookup on the
        # whole literal text, always "undefined".
        if segments = split_top_level_tilde(expr)
          # Engine-first: the engine natively supports `~` with
          # Python-parity stringification (Bool as "True"/"False",
          # containers as Python-repr list/dict text).
          return begin
            render_via_jinja_text(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue KrikriJinja::TemplateError
            evaluate_tilde(segments)
          end
        end

        nil
      end

      private def evaluate_expr_access(expr : String) : String
        # A leading parenthesized sub-expression, optionally followed by
        # dotted/indexed access on its result (`( a | to_datetime(...) -
        # b | to_datetime(...) ).days` - e.g.
        # password-ageing day-count assert in one observed role).
        # Recurses into the inner expression (which may itself contain
        # `-`/`+`/filters/anything
        # else `evaluate` understands) and, once resolved, walks any
        # trailing `.attr`/`[index]` suffix against the *result* rather
        # than against @vars - VariableLookup#walk exists for exactly
        # this (a base value that didn't come from a plain variable
        # lookup). Checked AFTER `+`/`-` above (moved here - was
        # previously first, before either): those are correctly depth-
        # aware and skip content inside the leading paren on their own,
        # so a genuine `(x) + y`/`(x) - y` is now handled by the +/-
        # splitters, whose own per-operand resolution already knows how
        # to unwrap a leading-paren operand. Left first, this check's own
        # evaluate_leading_paren_hand_rolled blindly treated *any* non-empty text
        # after the closing paren as a `.attr`/`[idx]`/`|filter` walk
        # suffix - `(ternary_returning_int) + '-'` had its trailing
        # ` + '-'` handed to VariableLookup#walk, which recognizes
        # neither `.` nor `[` and returns nil, collapsing the whole
        # expression to "undefined" instead of concatenating. A bare
        # `(x)` or `(x).attr` with no top-level
        # operator at all still reaches this unchanged, since split_top_
        # level_plus/minus return nil for those and fall through here.
        if paren = split_leading_paren(expr)
          # engine-first delegation, final construct: leading-paren
          # wrapper (`(expr).attr[idx] | filter`) - try the engine first on
          # the FULL original expr text via the raw-value path, same
          # pattern as the rest of `#evaluate_expr`. Probed matching
          # exactly across arithmetic/filter/dotted/indexed suffix
          # combinations. Falls back to the existing
          # `#evaluate_leading_paren_hand_rolled` (which itself already recurses
          # through `#evaluate`, so still benefits from every other
          # converged construct even on the fallback path).
          return evaluate_leading_paren_via_jinja(expr, paren)
        end

        # Check for filters (|) - depth-aware: a `|` nested inside a
        # `[...]` index (`rsyslog_weight_map[inner_item.type | d('rules')]`
        # a filter chain used as a dict index rather than a ternary
        # branch) belongs to the index expression, not a top-level filter
        # chain on the whole thing. A naive substring check routed the
        # *entire* `name[key | filter]` expression into evaluate_with_
        # filter, whose own var_expr/segments[0] split treats an unclosed
        # `[` as "still part of the base lookup" and calls back into
        # evaluate() with that same (now `[`-containing, so still
        # `|`-routed) text - not infinite (unlike the has_comparison? bug
        # above, evaluate_with_filter's `[`-branch only recurses one level
        # before falling back to a plain lookup that fails), but it always
        # silently returned the *unindexed* base value instead of properly
        # indexing it. See resolve_index_key for the other half of the fix
        # - actually evaluating a filter-chain index key once dispatch
        # correctly reaches the bracket-access path below.
        if top_level_pipe?(expr)
          return evaluate_with_filter(expr)
        end

        # A literal Jinja array (`[]`, `['x']`, `[item]`) standing alone -
        # `resolve_plus_operand` already special-cases this for a `+`
        # operand via parse_literal_array, but the general dispatch here
        # had no equivalent, so the same literal used anywhere else (a
        # ternary branch (`__rsyslog_tls_packages if (...) else []`) fell through to the
        # generic `[` dict/list-access check below, which treats the
        # bracketed text as *indexing syntax* on the (empty, since there's
        # no variable name before the bracket) prefix - always failing and
        # resolving to "undefined" instead of an empty/literal list. Only
        # an expr that *starts* with `[` can be this case; `list[0]`/
        # `list[0:2]` always start with the variable name instead, so this
        # can't misfire on real indexing/slicing.
        # A literal Jinja dict (`{item.name: new_value}` - linux-system-
        # roles/kernel_settings' own dynamic-key dict literal, merged in
        # via `| combine(__new_item)`) shares a dispatch branch with the
        # `[` bracket case for the same reasoning as the literal-array
        # comment inside evaluate_bracket_expr (FilterEngine's own
        # parse_dict_literal only ever sees this as a filter *argument*,
        # and even there treats the key as literal text rather than an
        # expression - wrong for a dynamic key like `item.name`), just for
        # `{...}` instead of `[...]`. Combined into one method purely to
        # keep this method's own branch count under ameba's cyclomatic-
        # complexity threshold.
        if result = evaluate_bracket_or_dict_expr(expr)
          return result
        end

        # Check for nested access (.)
        if expr.includes?(".")
          return evaluate_expr_dotted(expr)
        end

        # Simple variable lookup
        evaluate_simple_jinja(expr)
      end

      # The single-variable-lookup fallback, with the side-effect replay kept
      # alive across the membership-wording probe so a lookup runs once.
      private def evaluate_simple_jinja(expr : String) : String
        LookupReplay.scope do |replay|
          mark = replay.mark
          begin
            value = render_via_jinja_value(expr)
            value ? @lookup.format_value(value) : undefined_render(expr)
          rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
            raise e
          rescue e : KrikriJinja::TemplateError
            if Krikri::PlusMinusOperandError.zero_division_message?(e.raw_message)
              raise Krikri::PlusMinusOperandError.new(e.raw_message)
            end
            # A mutual-template cycle's recursion error is not an unknown
            # construct - re-raised (unwrapped from the engine's TemplateError
            # when needed) so the fallback lookup below re-attempting the
            # same cycle cannot resurrect the hang.
            Rerender.re_raise_recursion(e)
            # A leading unary minus whose the engine evaluation failed: negate a
            # numeric operand, raise on a missing bare reference or a
            # non-numeric one - Jinja2/Ansible fails the task on both
            # (`- missing_var`, `- 'abc'`), while the plain-lookup fallback
            # below silently rendered the "undefined" sentinel (found by
            # bin/differential_fuzz: "cannot negate" divergences). Same
            # conservative shape-gating the strict `+` operand resolution
            # uses: a genuinely-missing operand only raises when it matches
            # REGEX_BARE_VAR_REF (an operand shape this evaluator simply
            # can't resolve must stay a lenient fallback, not become a
            # spurious task failure).
            if operand = unary_minus_operand(expr)
              negated = evaluate_unary_minus(operand)
              return negated if negated
            end
            if e.kind == KrikriJinja::ErrorKind::Type || e.kind == KrikriJinja::ErrorKind::Runtime
              if wording = VariableSubstitutor::JinjaRenderer.membership_expression_error_wording(expr, @vars, decode: @decode, lookup_mark: mark)
                raise RenderExpressionError.new(wording)
              end
            end
            @lookup.simple(expr)
          end
        end
      end

      # Whether *expr* is a leading unary `+`/`-` applied to the WHOLE rest
      # of the expression - no top-level binary operator or filter in the
      # operand text (so `-a - b` / `+a | int` still split on their outer
      # binary operator first). Keeps a bare unary sign from being handed
      # to the binary `+`/`-` splitters as an empty-left-operand split.
      private def leading_unary_sign_operand?(expr : String) : Bool
        stripped = expr.strip
        return false unless stripped.size > 1 && (stripped[0] == '+' || stripped[0] == '-')
        rest = stripped[1..].strip
        return false if rest.empty?
        return false if top_level_pipe?(rest)
        return false if split_top_level_plus(rest) || split_top_level_minus(rest) ||
                        split_top_level_mult_div(rest) || split_top_level_tilde(rest)
        true
      end

      # The operand text of a leading unary minus (`- 5`, `- var.attr`),
      # or nil when *expr* doesn't start with one. A bare `-5` numeric
      # literal never reaches here (parsed earlier as a literal).
      private def unary_minus_operand(expr : String) : String?
        stripped = expr.strip
        return nil unless stripped.starts_with?('-') && stripped.size > 1
        rest = stripped[1..].strip
        rest.empty? ? nil : rest
      end

      # Negate *operand* for a leading unary minus, or nil when the shape
      # can't be resolved conservatively (the caller keeps the lenient
      # plain-lookup fallback). A genuinely-missing bare reference raises
      # Ansible's strict-undefined message (via resolve_plus_operand's
      # own strict gate); a resolvable non-numeric operand raises real
      # Python's unary-minus TypeError.
      private def evaluate_unary_minus(operand : String) : String?
        resolved =
          begin
            resolve_plus_operand(operand, strict: true)
          rescue e : PlusMinusOperandError
            # A missing bare reference is a real strict failure; any other
            # shape-gated failure means "can't resolve conservatively" and
            # keeps the lenient plain-lookup fallback.
            raise e if REGEX_BARE_VAR_REF.matches?(operand)
            return nil
          end

        if number = python_number(resolved)
          return @lookup.format_value(JSON::Any.new(-number))
        end

        if digits = bigint_digits_of(resolved)
          return @lookup.format_value(bigint_json(-BigInt.new(digits)))
        end

        if resolved.raw.nil? && !REGEX_BARE_VAR_REF.matches?(operand) && !@lookup.resolve(operand)
          return nil
        end

        raise PlusMinusOperandError.new("bad operand type for unary -: '#{range_operand_type_name(operand, resolved)}'")
      end

      # Dotted variable/attribute access - split out of
      # #evaluate_expr_access purely to keep that method's own branch
      # count under ameba's cyclomatic-complexity threshold.
      private def evaluate_expr_dotted(expr : String) : String
        # Engine-first via the raw-value path, same pattern as the
        # literal array/dict and range() cases above.
        value = render_via_jinja_value(expr)
        # A `nil` result here isn't necessarily a genuinely undefined
        # value - the engine's own vars are prepared once and never
        # re-templated, so a dotted base whose STORED value is
        # itself unrendered `{{ }}` text (a role default like
        # `svc: "{{ _svc[...] | default(...) }}"`) fails attribute
        # access on the raw string outright
        # (the engine's Undefined, not an exception) instead of first
        # re-resolving it - `@lookup.nested` already has the
        # `rerender_if_templated` handling for exactly this, but
        # previously only ran on an actual the engine *exception*, never
        # on a quiet `nil`. Ansible resolves the var fully (via
        # its own vars_context) before evaluating `.name`.
        value ? @lookup.format_value(value) : @lookup.nested(expr)
      rescue e : Krikri::FilterPluginError | Krikri::TestPluginError
        raise e
      rescue e : KrikriJinja::TemplateError
        if Krikri::PlusMinusOperandError.zero_division_message?(e.raw_message)
          raise Krikri::PlusMinusOperandError.new(e.raw_message)
        end
        # Same recursion-error carve-out as the bare-reference fallback in
        # #evaluate_expr_access: a mutual-template cycle must fail the
        # task, not fall through to a second resolution attempt that
        # re-enters the very cycle the guard just detected.
        Rerender.re_raise_recursion(e)
        @lookup.nested(expr)
      end

      # Dispatches every `[`-bearing expr that isn't already a top-level
      # +/-/filter/paren case (those are checked before this in
      # evaluate_expr). A literal Jinja array (`[]`, `['x']`, `[item]`)
      # standing alone must be checked first: `resolve_plus_operand`
      # already special-cases this for a `+` operand via
      # parse_literal_array, but a ternary branch (`__rsyslog_tls_packages if (...) else
      # []`) reaches this general dispatch instead - without this check it
      # fell through to the indexed-access branch, which treats the
      # bracketed text as *indexing syntax* on the (empty, since there's
      # no variable name before the bracket) prefix, always failing and
      # resolving to "undefined" instead of an empty/literal list. Only an
      # expr that *starts* with `[` can be this case; `list[0]`/
      # `list[0:2]` always start with the variable name instead, so this
      # can't misfire on real indexing/slicing.
      private def evaluate_bracket_expr(expr : String) : String
        if literal_array_expr?(expr)
          # Engine-first via the raw-value path (#render_via_jinja_
          # value), which preserves this codebase's own JSON-compact
          # `format_value` output instead of the engine's Python-repr
          # `Finalizer` style - see that method's own comment for why
          # the plain String-returning #render_via_jinja_text can't be used
          # here (it would break the render-then-reparse round trip
          # other call sites depend on). Falls back to the original
          # hand-rolled `parse_literal_array` on any failure.
          return begin
            render_via_jinja_formatted(expr)
          rescue e : KrikriJinja::TemplateError
            # Same out-of-range propagation as the general bracket path,
            # surfaced as this evaluator's own strict bracket-index error.
            if failure = strict_undefined_from_template_error(e, expr)
              raise failure
            end
            # A slice on a literal array (`[1,2,3][ns:]`) is still
            # indexing syntax, not a literal array to reparse: real
            # ansible fails the task with Python's slice TypeError (or
            # ValueError for a zero step) rather than rendering a list.
            if slice_bound_error?(e)
              raise Krikri.slice_render_error(e)
            end
            @lookup.format_value(parse_literal_array(expr))
          end
        end
        # A slice with BOTH bounds (`items[1:3]`) has neither `[:` nor
        # `:]` as a substring, so a substring check would miss it and
        # `@lookup.indexed` (which has no slice handling) would resolve
        # it to "undefined". A top-level bracket containing a colon is
        # the slice check (see `ArraySlicer#slice`'s regex).
        if expr.matches?(/\[[^\[\]]*:[^\[\]]*\]/)
          # Engine-first (Python slice syntax) via the raw-value path;
          # falls back to `ArraySlicer#slice`.
          return begin
            render_via_jinja_formatted(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue ex : KrikriJinja::TemplateError
            raise Krikri.slice_render_error(ex) if Krikri.slice_template_error?(ex)
            @slicer.slice(expr)
          end
        end

        # Engine-first for general indexed access (`var[key]`, `var[0]`),
        # same pattern as dotted access above. The engine hard-fails an
        # out-of-range
        # list/tuple subscript with Jinja2's "list object has no
        # element N" strict undefined - that raise must propagate (Ansible fails the task), not fall into the lenient plain-lookup
        # fallback below, which would render the "undefined" sentinel.
        # Anything else the engine raises on stays a fallback shape (an
        # engine-capability gap degrades leniently, never into a spurious
        # task failure).
        begin
          value = render_via_jinja_value(expr)
        rescue e : KrikriJinja::TemplateError
          if failure = strict_undefined_from_template_error(e, expr)
            raise failure
          end
          # A strict dict-subscript miss on an integer key (`{'1': 'x'}[1]`,
          # TF-030): the engine keeps a literal numeric string key distinct
          # from the int key and words the miss as a strict attribute miss.
          # Falling back to the hand-rolled VariableLookup here matched the
          # plain string key "1" instead, silently returning the wrong value.
          # A chain's `.method(...)` step reaching an index-0 miss on an
          # empty list fails as "is not callable", not as the lazy list's
          # own element error: the lenient engine hands the miss to a
          # chainable Undefined, and the method call is the first step that
          # cannot consume it. Real's lazy list raises on the SUBSCRIPT
          # itself, before any later step runs (issue #2397: a
          # `--check`-skipped command's empty `stdout_lines[0].split(" ")[1]`
          # read by a when: clause), so the miss keeps the wording
          # bracket_index_failure_message already owns instead of degrading
          # to the lenient "undefined" sentinel.
          if failure = bracket_index_failure(expr)
            raise UndefinedVariableError.new(failure)
          end
          return @lookup.indexed(expr)
        end

        # Strict bracket-index
        # check as the leading-paren path above - a plain `none_var[0]`
        # (JSON-null base) or `short_list[5]` (past the end) must fail the
        # task the way Ansible does, not render "undefined". A
        # `| default(...)` guard after the index never reaches this (the
        # whole chain goes through the top-level-pipe path instead, and
        # the trailing-index walk in bracket_index_failure_message stops
        # at any non-`]` tail), so leniency for guarded lookups is
        # preserved.
        if (value.nil? || value.not_nil!.raw.nil?) &&
           (failure = bracket_index_failure(expr))
          raise UndefinedVariableError.new(failure)
        end
        value ? @lookup.format_value(value) : "undefined"
      end

      # Returns nil (not a String) when *expr* is neither a dict literal
      # nor `[`-bearing at all, so evaluate_expr's caller knows to fall
      # through to the plain `.`/simple-lookup checks instead.
      private def evaluate_bracket_or_dict_expr(expr : String) : String?
        if literal_dict_expr?(expr)
          # Same rationale and pattern as the literal-array case above.
          return begin
            render_via_jinja_formatted(expr)
          rescue ex : KrikriJinja::TemplateError
            if failure = strict_undefined_from_template_error(ex, expr, attribute_only: true)
              raise failure
            end
            evaluate_dict_literal(expr)
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          end
        end

        # A `[` anywhere in the string (even deep inside a method call's
        # own ARGUMENT, e.g. `{...}.get(ansible_facts['architecture'],
        # ...)` - a dict-literal `.get()` call whose argument happens to
        # contain `[...]` indexing) previously always routed to indexed-
        # access handling regardless of nesting - same class of bug as
        # VariableLookup#resolve's own identical fix, see there for the
        # full rationale (e.g. a node_exporter role's own
        # `_node_exporter_go_ansible_arch`). Only a top-level `[` that
        # comes BEFORE any top-level `(` means "this whole expression is
        # itself indexed" - a `(` appearing first means a method/filter
        # call starts before any real indexing.
        if bracket_idx = top_level_keyword_index(expr, "[")
          paren_idx = top_level_keyword_index(expr, "(")
          return evaluate_bracket_expr(expr) if !paren_idx || bracket_idx < paren_idx
        end

        nil
      end

      private def literal_array_expr?(expr : String) : Bool
        expr.starts_with?('[') && expr.ends_with?(']')
      end

      # Slice bound/step validation failures raised by the engine for an
      # indexed literal array; they must propagate, not fall through to
      # parse_literal_array, which would greedily parse the whole text.
      private def slice_bound_error?(error : KrikriJinja::TemplateError) : Bool
        raw = error.raw_message
        raw == ArraySlicer::SLICE_INDEX_ERROR || raw == ArraySlicer::SLICE_ZERO_STEP_ERROR
      end

      private def literal_dict_expr?(expr : String) : Bool
        expr.starts_with?('{') && expr.ends_with?('}')
      end

      # Resolves the branch selected by a ternary's condition. A branch
      # that's a plain quoted string literal (the common case - both
      # branches of `X if C else Y` are usually literals) is unquoted
      # directly rather than handed to `evaluate`, which has no top-level
      # "bare quoted literal" case of its own and would otherwise try
      # (and fail) to look it up as a variable name, quotes included.
      private def evaluate_ternary(ternary : {String, String, String}) : String
        truthy_expr, cond_expr, falsy_expr = ternary
        chosen = ConditionalEvaluator.evaluate(cond_expr, @vars) ? truthy_expr : falsy_expr
        quoted_string_literal(chosen).try(&.as_s) || evaluate(chosen)
      end

      # Splits *expr* on a top-level ` if ` ... ` else ` (outside
      # quotes/brackets), returning {truthy, condition, falsy} or nil if
      # the expression isn't a ternary at all. Only the first top-level
      # ` if ` and the first top-level ` else ` after it are used as
      # delimiters, so a condition that itself contains " if "/" else "
      # inside quotes or nested parens/brackets is left intact, and a
      # chained ternary like `a if b else c if d else e` parses as
      # `a if b else (c if d else e)` (right-associative, like Jinja2).
      private def split_ternary(expr : String) : {String, String, String}?
        return @@split_ternary_cache[expr] if @@split_ternary_cache.has_key?(expr)

        if_idx = top_level_keyword_index(expr, " if ")
        result = if if_idx
                   else_idx = top_level_keyword_index(expr, " else ", if_idx + 4)
                   if else_idx
                     truthy = expr[0...if_idx].strip
                     cond = expr[(if_idx + 4)...else_idx].strip
                     falsy = expr[(else_idx + 6)..].strip
                     (truthy.empty? || cond.empty? || falsy.empty?) ? nil : {truthy, cond, falsy}
                   end
                 end

        @@split_ternary_cache.clear if memo_cache_full?(@@split_ternary_cache, @@split_ternary_no_else_cache)
        @@split_ternary_cache[expr] = result
        result
      end

      # Splits *expr* on a top-level ` if ` with NO ` else ` clause at all
      # - Jinja2's else-less inline-if (`TRUTHY if COND`), which
      # renders as an empty string when COND is false (Jinja evaluates the
      # missing else branch to Undefined, whose default __str__ is "").
      # Without this, `'+ent' if vault_enterprise` fell through to
      # #evaluate_expr on the literal text, always resolving to
      # "undefined" instead of "".
      private def split_ternary_no_else(expr : String) : {String, String}?
        return @@split_ternary_no_else_cache[expr] if @@split_ternary_no_else_cache.has_key?(expr)

        if_idx = top_level_keyword_index(expr, " if ")
        result = if if_idx
                   truthy = expr[0...if_idx].strip
                   cond = expr[(if_idx + 4)..].strip
                   (truthy.empty? || cond.empty?) ? nil : {truthy, cond}
                 end

        @@split_ternary_no_else_cache.clear if memo_cache_full?(@@split_ternary_cache, @@split_ternary_no_else_cache)
        @@split_ternary_no_else_cache[expr] = result
        result
      end

      private def evaluate_ternary_no_else(ternary : {String, String}) : String
        truthy_expr, cond_expr = ternary
        return "" unless ConditionalEvaluator.evaluate(cond_expr, @vars)
        quoted_string_literal(truthy_expr).try(&.as_s) || evaluate(truthy_expr)
      end

      # The single depth/quote scanner every top-level-* construct in this
      # file walks through (issue #3461). One #advance per character tracks
      # bracket depth and the open quote; callers check #top_level?
      # BEFORE advancing an ordinary char and #delimiter? after. Rules are
      # uniform by construction - quote/bracket chars are delimiters
      # (#advance ignores them when already quoted and never treats them
      # as content). Quote state is QuoteScanState (issue #3530): a
      # backslash inside a literal escapes the next char, so an escaped
      # quote never closes it - the post-#3307 rule real ansible-core
      # 2.21.6 uses (`s["a\"]b"] | default("D")` is a missing key the
      # default consumes, not a str-attribute miss).
      private class TopLevelScanner
        property depth = 0
        property quote_state = QuoteScanState.new

        def top_level? : Bool
          !quote_state.quoted? && depth == 0
        end

        # True when *char* carries quote/bracket meaning (the set every
        # former delimiter helper switched on).
        def delimiter?(char : Char) : Bool
          "'\"[](){}".includes?(char)
        end

        # Advances past *char*, updating quote/depth. Returns true when
        # *char* was consumed as a delimiter (quote/bracket handling) or
        # was inside a quote; false for an unquoted ordinary char, which
        # the caller may still act on (split, record an operator, ...).
        def advance(char : Char) : Bool
          if quote_state.quoted?
            quote_state.feed(char)
            return true
          end
          case char
          when '\'', '"'     then quote_state.enter(char)
          when '(', '[', '{' then self.depth += 1
          when ')', ']', '}' then self.depth -= 1
          else                    return false
          end
          true
        end

        # Index of the first top-level occurrence of *keyword* at or after
        # *from*, or nil. The keyword test runs BEFORE advancing, so a
        # keyword that is itself a bracket char reports at depth 0 instead
        # of being swallowed by the depth adjustment (the behavior
        # #top_level_keyword_index always had for "["/"(").
        def self.index_of(expr : String, keyword : String, from : Int32 = 0) : Int32?
          scanner = new
          i = from
          while i < expr.size
            return i if scanner.top_level? && expr[i, keyword.size]? == keyword
            scanner.advance(expr[i])
            i += 1
          end
          nil
        end

        # True when *predicate* holds for some char seen at top level.
        # The predicate runs before advancing, so a bracket char at
        # depth 0 is tested too (the order has_comparison? used).
        def self.any_top_level?(expr : String, from : Int32 = 0, &predicate : (Char, Int32) -> Bool) : Bool
          scanner = new
          i = from
          while i < expr.size
            char = expr[i]
            return true if scanner.top_level? && predicate.call(char, i)
            scanner.advance(char)
            i += 1
          end
          false
        end

        # Splits *expr* on every top-level delimiter the block matches
        # (see callers), returning {parts, operators} trimmed. The block
        # returns {operator, width} - width pays for multi-char
        # delimiters (`//`) - or nil for an ordinary char.
        # *drop_trailing_empty* drops an empty final part.
        def self.split(expr : String, drop_trailing_empty : Bool = false, &delim : (Char, Int32, Array(Char)) -> {String, Int32}?)
          parts = [] of String
          ops = [] of String
          current = String::Builder.new
          scanner = new
          chars = expr.chars
          i = 0
          while i < chars.size
            char = chars[i]
            if scanner.top_level? && !scanner.delimiter?(char)
              if hit = delim.call(char, i, chars)
                parts << current.to_s.strip
                current = String::Builder.new
                ops << hit[0]
                i += hit[1]
                next
              end
            end
            scanner.advance(char)
            current << char
            i += 1
          end
          final = current.to_s.strip
          parts << final unless drop_trailing_empty && final.empty? && !parts.empty?
          {parts, ops}
        end
      end

      # Finds the index of *keyword* at bracket/quote depth 0, starting the
      # scan at *from*.
      private def top_level_keyword_index(expr : String, keyword : String, from : Int32 = 0) : Int32?
        TopLevelScanner.index_of(expr, keyword, from)
      end

      # Whether expr has a `|` outside any bracket/paren/quote nesting -
      # reuses the same depth-tracking top_level_keyword_index already
      # does for " if "/" else ".
      private def top_level_pipe?(expr : String) : Bool
        !top_level_keyword_index(expr, "|").nil?
      end

      # Check if expression contains a comparison operator *at the top
      # level* - depth/quote-aware, like top_level_keyword_index and the
      # +/- splitters below, rather than a plain substring search. A naive
      # substring check fires on an operator nested inside a paren'd sub-
      # expression too:
      # `a + (b if (cond_len > 0) else []) + (c | flatten)`, where the `>`
      # belongs to the ternary's own condition, not a top-level comparison
      # of the whole plus-expression) - routing the *entire* expression
      # into ComparisonEvaluator in that case makes it split on the nested
      # operator using its own naive text split, producing a garbage
      # operand with an unbalanced trailing `)`. That operand, fed back
      # into the evaluator, permanently unbalances every depth-tracking
      # scanner downstream (split_top_level_plus, FilterEngine.split_chain)
      # - each returns the *unchanged* input as "the whole thing to
      # evaluate again" once it can never find its target token at depth
      # 0, and evaluate_expr/evaluate_with_filter call each other with
      # that identical string forever: a stack overflow, not just a wrong
      # answer.
      private def has_comparison?(expr : String) : Bool
        TopLevelScanner.any_top_level?(expr) { |char, i| top_level_comparison_char?(expr, i, char) }
      end

      private def top_level_comparison_char?(expr : String, i : Int32, char : Char) : Bool
        two = expr[i, 2]?
        two == "==" || two == "!=" || two == "<=" || two == ">=" || char == '>' || char == '<'
      end

      # Splits *expr* on every top-level `+` (outside quotes/brackets),
      # returning nil (not a two-part array) when there's no top-level `+`
      # at all so the caller's normal routing is untouched. A `+` with no
      # left operand (the leading unary sign in `+s`/`+a + b`) is not a
      # binary split point - leaving it in place lets the operand's own
      # unary-sign resolution handle it instead of producing an empty
      # left operand.
      private def split_top_level_plus(expr : String) : Array(String)?
        parts, ops = TopLevelScanner.split(expr) do |char, i, _|
          next nil unless char == '+'
          next nil if expr[0...i].strip.empty?
          {"+", 1}
        end
        ops.empty? ? nil : parts
      end

      # Splits *expr* on every top-level `*`, `/`, `//` or `%` (outside
      # quotes/brackets - they need no spacing requirement, unlike `-`,
      # since a bare `*`, `/` or `%` never appears inside an ordinary
      # identifier). Returns {operands, operators} (one fewer operator
      # than operand), or nil when there's no top-level one at all.
      # `%` shares this precedence level because it is Python/Jinja2's
      # modulo operator (`10 % 3`) as well as the `str % args` printf
      # form (issue #967: `apt_periodic_update_package_lists % 1 == 0`).
      private def split_top_level_mult_div(expr : String) : {Array(String), Array(String)}?
        parts, ops = TopLevelScanner.split(expr) do |char, i, chars|
          case char
          when '/'
            # `//` is one operator spanning two chars: advancing only one
            # would split `10 // 0` with a phantom empty operand (the
            # width pays for the second slash).
            (i + 1 < chars.size && chars[i + 1] == '/') ? {"//", 2} : {"/", 1}
          when '*'
            # `**` is one top-level operator (power), not two `*` splits.
            (i + 1 < chars.size && chars[i + 1] == '*') ? {"**", 2} : {"*", 1}
          when '%'
            {"%", 1}
          end
        end
        ops.empty? ? nil : {parts, ops}
      end

      # Resolves each operand (the same resolver `+`/`-` operands use -
      # a literal, a variable, or a whole sub-expression with its own
      # filter chain) and combines them left to right, matching real
      # Jinja2/Python's own arithmetic: `/` always produces a float
      # (true division, even for an evenly-divisible pair), `*`
      # preserves int when both operands are int, `//` floors to int,
      # `%` keeps int for an int pair (float if either side is float) and
      # floors like Python's own modulo rather than Crystal's remainder.
      private def evaluate_mult_div(expr : String, parts : Array(String), ops : Array(String)) : String
        # Engine-first, same pattern as elsewhere. Mismatched-type
        # operands and `//` by zero raise in the engine and fall back
        # to the hand-rolled path below (which handles `10 // 0`
        # without overflowing `Float64::INFINITY` to Int64).

        render_via_jinja_text(expr)
      rescue e : Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::PlusMinusOperandError
        raise e
      rescue e : KrikriJinja::TemplateError
        if Krikri::PlusMinusOperandError.zero_division_message?(e.raw_message)
          raise Krikri::PlusMinusOperandError.new(e.raw_message)
        end
        # A read of an UNDEFINED variable anywhere inside the expression
        # (the engine's own ErrorKind::Undefined) is real ansible's hard
        # task failure, never an engine-capability gap. The hand-rolled
        # fallback below resolves such a reference LENIENTLY (nil), so
        # `'%02d' % (opencast_version_major | int)` turned the undefined
        # into `int(None)` -> 0 and failed as Python's operand TypeError
        # ("unsupported operand type(s) for %: 'str' and 'int'") where
        # ansible reports the undefined name itself (issue #2512):
        # `{{ missing_var / 2 }}` reports "'missing_var' is undefined".
        #
        # The strict probe (the comparison path's own gate) decides and
        # supplies the wording: it declines for evaluator gaps and for the
        # engine's own rewording of attribute/key misses, which then keep
        # the lenient fallback exactly as before. It re-renders the
        # expression, so a side-effecting lookup/query must decline it:
        # real templates the expression once (issue #3679).
        if e.kind == KrikriJinja::ErrorKind::Undefined && !Krikri.probe_has_side_effecting_call?(expr, @vars)
          if failure = Krikri.strict_undefined_probe_failure(expr, @vars, decode: @decode)
            raise UndefinedVariableError.new(failure.message, failure.blamed_name)
          end
        end
        # Python's `str % args` printf failures are real task failures the
        # engine already words exactly like ansible (`%d format: a real
        # number is required, not str`, `not enough arguments for format
        # string`, `not all arguments converted during string formatting`).
        # The hand-rolled fallback below only knows numeric modulo and
        # would rewrite them as an unsupported-operand TypeError instead.
        if ops.includes?("%") && (e.raw_message.includes?("format") ||
           e.raw_message.includes?("arguments") ||
           e.raw_message.includes?("printf") ||
           e.raw_message.includes?("%"))
          message = e.raw_message
          if message == "%d format: a number is required"
            operand_type = "str"
            if pct = ops.index("%")
              if rhs = parts[pct + 1]?
                begin
                  value = resolve_plus_operand(rhs)
                  operand_type = range_operand_type_name(rhs, value)
                rescue
                end
              end
            end
            message = "%d format: a real number is required, not #{operand_type}"
          end
          raise Krikri::PlusMinusOperandError.new(message)
        end
        values = parts.map { |pth| resolve_plus_operand(pth) }
        result = values[0]
        result_source = parts[0]?
        ops.each_with_index do |op, idx|
          result = combine_mult_div(result, values[idx + 1], op, result_source, parts[idx + 1]?)
          result_source = nil
        end
        @lookup.format_value(result)
      end

      private def combine_mult_div(a : JSON::Any, b : JSON::Any, op : String,
                                   a_source : String? = nil, b_source : String? = nil) : JSON::Any
        # Real Python gives a wide tagged int exact results for numeric operators (issue #3529, live-verified
        # vs 2.21.6), so a marked bigint never flows through the float funnel below - it would lose the digits.
        if bigint_arith_operand?(a) || bigint_arith_operand?(b)
          return combine_bigint_arith(a, b, op)
        end
        af = numeric_operand(a)
        bf = numeric_operand(b)

        case op
        when "*"
          if af && bf
            both_int = (a.raw.is_a?(Int64) || a.raw.is_a?(Bool)) &&
                       (b.raw.is_a?(Int64) || b.raw.is_a?(Bool))
            return both_int ? JSON::Any.new((af * bf).to_i64) : JSON::Any.new(af * bf)
          end

          # Real Python/Jinja2 `*` also repeats: str*int, int*str,
          # list*int, int*list (bool counts as its int-subclass value).
          # Previously any non-numeric pair silently produced JSON null
          # (rendered as ""), so even the VALID repeat shapes
          # (`'-' * 40`, a Ansible idiom) rendered empty while
          # Ansible repeated the operand, and the invalid ones
          # (`str * list`) were silently answered where Jinja2
          # raises TypeError (found by bin/differential_fuzz).
          if (repeat = python_repeat(a, b)) || (repeat = python_repeat(b, a))
            return repeat
          end
          # A wide repeat count overflows CPython's index conversion before any repeat happens, in either
          # operand order (issue #3529, live-verified vs 2.21.6); `python_repeat` itself stays Int64-only.
          if bigint_arith_operand?(b) && sequence_operand?(a) && !bigint_arith_operand?(a)
            raise PlusMinusOperandError.new("cannot fit '_AnsibleTaggedInt' into an index-sized integer")
          end
          if bigint_arith_operand?(a) && sequence_operand?(b) && !bigint_arith_operand?(b)
            raise PlusMinusOperandError.new("cannot fit '_AnsibleTaggedInt' into an index-sized integer")
          end
          # A sequence operand repeated by a non-int (no repeat possible):
          # Python words this as the sequence-multiply TypeError, not the
          # generic unsupported-operand pair (`"a" * "b"`, `s * none`).
          if sequence_operand?(a)
            raise PlusMinusOperandError.new("can't multiply sequence by non-int of type '#{python_type_name(b)}'")
          end
          if sequence_operand?(b)
            raise PlusMinusOperandError.new("can't multiply sequence by non-int of type '#{python_type_name(a)}'")
          end
        when "**"
          if af && bf
            both_int = (a.raw.is_a?(Int64) || a.raw.is_a?(Bool)) &&
                       (b.raw.is_a?(Int64) || b.raw.is_a?(Bool))
            if both_int && bf >= 0 && bf <= Int32::MAX
              return JSON::Any.new((af ** bf).to_i64)
            end
            return JSON::Any.new(af ** bf)
          end
        when "/"
          if af && bf
            if bf.zero?
              float_operand = a.raw.is_a?(Float64) || b.raw.is_a?(Float64)
              raise PlusMinusOperandError.new(float_operand ? "float division by zero" : "division by zero")
            end
            return JSON::Any.new(af / bf)
          end
        when "//"
          if af && bf
            if bf.zero?
              float_operand = a.raw.is_a?(Float64) || b.raw.is_a?(Float64)
              raise PlusMinusOperandError.new(float_operand ? "float floor division by zero" : "integer division or modulo by zero")
            end
            return JSON::Any.new((af / bf).floor.to_i64)
          end
        when "%"
          if af && bf
            if bf.zero?
              float_operand = a.raw.is_a?(Float64) || b.raw.is_a?(Float64)
              raise PlusMinusOperandError.new(float_operand ? "float modulo by zero" : "integer modulo by zero")
            end
            # `Float#modulo` is Python's floored modulo (`-7 % 3` is 2,
            # not Crystal's remainder -1), so an int pair inherits that
            # sign rule while keeping the int result Python's int
            # operands produce; a float on either side stays float.
            both_int = (a.raw.is_a?(Int64) || a.raw.is_a?(Bool)) &&
                       (b.raw.is_a?(Int64) || b.raw.is_a?(Bool))
            return both_int ? JSON::Any.new(af.modulo(bf).to_i64) : JSON::Any.new(af.modulo(bf))
          end
        end

        # Every non-numeric, non-repeatable operand pair is a strict
        # operand-class failure - real Python/Jinja2 raises TypeError
        # (`unsupported operand type(s) for /: 'str' and 'float'`) and
        # Ansible fails the task; the old `JSON::Any.new(nil)` here
        # silently rendered "" instead.
        runtime = sentinel_operand?(a) || sentinel_operand?(b)
        if op == "**"
          raise PlusMinusOperandError.new(
            "unsupported operand type(s) for ** or pow(): '#{error_operand_type_name(a_source, a, runtime)}' and '#{error_operand_type_name(b_source, b, runtime)}'")
        end
        raise PlusMinusOperandError.new(
          "unsupported operand type(s) for #{op}: '#{error_operand_type_name(a_source, a, runtime)}' and '#{error_operand_type_name(b_source, b, runtime)}'")
      end

      # Python `*` repeat semantics: a String or Array operand repeated by
      # an int-coercible one (Bool counts as its int-subclass value; a
      # Float64 multiplier is a real TypeError, not a repeat). Returns nil
      # when the pair isn't a repeat shape at all. Checked in BOTH
      # orientations by the caller (`str * int` and `int * str`). A
      # negative count repeats zero times (Python semantics); a count that
      # would materialize more than MAX_REPEAT_ELEMENTS elements raises
      # rather than exhausting memory the way real Python's MemoryError
      # fails the task.
      MAX_REPEAT_ELEMENTS = 10_000_000

      private def python_repeat(value : JSON::Any, count : JSON::Any) : JSON::Any?
        return nil unless sequence_operand?(value)
        times = python_repeat_count(count) || return nil
        if value.raw.is_a?(String)
          return JSON::Any.new(times <= 0 ? "" : value.as_s * times)
        end
        base = value.as_a
        return JSON::Any.new([] of JSON::Any) if times <= 0 || base.empty?
        if times > MAX_REPEAT_ELEMENTS // base.size
          raise Exception.new("repetition of #{python_type_name(value)} by #{times} exceeds the maximum supported size")
        end
        result = [] of JSON::Any
        times.times { result.concat(base) }
        JSON::Any.new(result)
      end

      private def python_repeat_count(count : JSON::Any) : Int64?
        case raw = count.raw
        when Bool  then raw ? 1_i64 : 0_i64
        when Int64 then raw
        end
      end

      # A marked bigint is a Python int too wide for Int64; checking it before the plain Int64 arms keeps
      # `true + 1`-style bool coercion and Int64 arithmetic on their existing paths (issue #3529).
      private def bigint_arith_operand?(value : JSON::Any) : Bool
        !bigint_digits_of(value).nil?
      end

      private def bigint_digits_of(value : JSON::Any) : String?
        value.raw.is_a?(String) ? Krikri.bigint_digits(value.raw.as(String)) : nil
      end

      # Exact bigint value of an int-shaped operand (marked bigint, Int64, Bool), or nil for a float/non-numeric
      # operand - the nil says the float path owns the result, mirroring Python's promotion.
      private def exact_bigint_operand(value : JSON::Any) : BigInt?
        if digits = bigint_digits_of(value)
          return BigInt.new(digits)
        end
        case raw = value.raw
        when Int64 then BigInt.new(raw)
        when Bool  then BigInt.new(raw ? 1 : 0)
        end
      end

      private def bigint_float_operand(value : JSON::Any) : Float64?
        if digits = bigint_digits_of(value)
          return digits.to_f64
        end
        case raw = value.raw
        when Int64   then raw.to_f64
        when Float64 then raw
        when Bool    then raw ? 1.0 : 0.0
        end
      end

      # Encode an exact result: Int64 when it fits (real prints the same digits either way), marked sentinel
      # beyond it - the sentinel is the only JSON shape a wide Python int can take here.
      private def bigint_json(value : BigInt) : JSON::Any
        if value <= Int64::MAX.to_big_i && value >= Int64::MIN.to_big_i
          JSON::Any.new(value.to_i64)
        else
          JSON::Any.new(Krikri.bigint_sentinel(value.to_s))
        end
      end

      # Python arithmetic with a marked-bigint operand (issue #3529, live-verified vs ansible-core 2.21.6):
      # int/int exact, any float participant promotes through binary float, `/` is always float, and a repeat
      # count that is a wide int is CPython's overflow wording rather than `unsupported operand type(s)`.
      private def combine_bigint_arith(a : JSON::Any, b : JSON::Any, op : String) : JSON::Any
        if op == "*" && bigint_repeat_overflow?(a, b)
          raise PlusMinusOperandError.new("cannot fit '_AnsibleTaggedInt' into an index-sized integer")
        end
        a_exact = exact_bigint_operand(a)
        b_exact = exact_bigint_operand(b)
        if a_exact && b_exact
          case op
          when "+" then return bigint_json(a_exact + b_exact)
          when "-" then return bigint_json(a_exact - b_exact)
          when "*" then return bigint_json(a_exact * b_exact)
          when "**"
            raise PlusMinusOperandError.new("0 cannot be raised to a negative power") if a_exact == 0 && b_exact < 0
            if b_exact >= 0 && b_exact <= Int32::MAX
              return bigint_json(a_exact ** b_exact.to_i32)
            end
            return JSON::Any.new(a_exact.to_f64 ** b_exact.to_f64)
          when "/"
            raise PlusMinusOperandError.new("division by zero") if b_exact == 0
            return JSON::Any.new(a_exact.to_f64 / b_exact.to_f64)
          when "//"
            raise PlusMinusOperandError.new("integer division or modulo by zero") if b_exact == 0
            return bigint_json(bigint_floordiv(a_exact, b_exact))
          when "%"
            raise PlusMinusOperandError.new("integer modulo by zero") if b_exact == 0
            return bigint_json(bigint_modulo(a_exact, b_exact))
          end
        end
        af = bigint_float_operand(a)
        bf = bigint_float_operand(b)
        if af && bf
          if bf.zero?
            case op
            when "/"  then raise PlusMinusOperandError.new("float division by zero")
            when "//" then raise PlusMinusOperandError.new("float floor division by zero")
            when "%"  then raise PlusMinusOperandError.new("float modulo by zero")
            end
          end
          case op
          when "+"  then return JSON::Any.new(af + bf)
          when "-"  then return JSON::Any.new(af - bf)
          when "*"  then return JSON::Any.new(af * bf)
          when "**" then return JSON::Any.new(af ** bf)
          when "/"  then return JSON::Any.new(af / bf)
          when "//" then return JSON::Any.new((af / bf).floor)
          when "%"  then return JSON::Any.new(af.modulo(bf))
          end
        end
        raise PlusMinusOperandError.new(bigint_concat_message(a, b, op))
      end

      # Python words `+` against a sequence by its LEFT class (issue #3529, live-verified vs 2.21.6):
      # `can only concatenate str/list (not "...") to str/list`, never the unsupported-operand shape.
      private def bigint_concat_message(a : JSON::Any, b : JSON::Any, op : String) : String
        if op == "+" && a.raw.is_a?(String) && !bigint_arith_operand?(a)
          %(can only concatenate str (not "#{python_type_name(b)}") to str)
        elsif op == "+" && a.raw.is_a?(Array)
          %(can only concatenate list (not "#{python_type_name(b)}") to list)
        elsif op == "**"
          "unsupported operand type(s) for ** or pow(): '#{python_type_name(a)}' and '#{python_type_name(b)}'"
        else
          "unsupported operand type(s) for #{op}: '#{python_type_name(a)}' and '#{python_type_name(b)}'"
        end
      end

      # True when one side is a repeatable sequence and the other is the wide count (issue #3529).
      private def bigint_repeat_overflow?(a : JSON::Any, b : JSON::Any) : Bool
        (sequence_operand?(a) && bigint_arith_operand?(b)) ||
          (sequence_operand?(b) && bigint_arith_operand?(a))
      end

      private def sequence_operand?(value : JSON::Any) : Bool
        raw = value.raw
        return false if raw == OMIT_SENTINEL || raw == UNDEFINED_MARKER_SENTINEL
        (raw.is_a?(String) && !bigint_arith_operand?(value)) || raw.is_a?(Array)
      end

      # Crystal's BigInt#tdiv truncates toward zero; Python floors (issue #3529).
      private def bigint_floordiv(a : BigInt, b : BigInt) : BigInt
        quotient = a.tdiv(b)
        quotient -= 1 if (a % b != 0) && ((a < 0) != (b < 0))
        quotient
      end

      private def bigint_modulo(a : BigInt, b : BigInt) : BigInt
        a - bigint_floordiv(a, b) * b
      end

      private def numeric_operand(value : JSON::Any) : Float64?
        case raw = value.raw
        when Int64
          raw.to_f64
        when Float64
          raw
        when Bool
          # Python's bool is an int subclass (True == 1, False == 0), so
          # `true * 2` is 2 in Jinja2, not a type error.
          raw ? 1.0 : 0.0
        end
      end

      # Python-equivalent numeric value of *value* for the +/- arithmetic
      # combines: a Bool coerces to its int subclass value (True == 1,
      # False == 0), an Int64/Float64 passes through, anything else is
      # nil (not arithmetic at all). This matches galaxyproject.galaxy's
      # first task, `(galaxy_manage_clone + galaxy_manage_download +
      # galaxy_manage_existing) <= 1` with three boolean defaults -
      # Python sums those to 1 and the assert passes; before the coercion
      # the Bools fell through to the string-concat fallback
      # ("TrueFalseFalse") and the assert failed where Ansible's succeeds.
      private def python_number(value : JSON::Any) : Int64 | Float64 | Nil
        case raw = value.raw
        when Bool    then raw ? 1_i64 : 0_i64
        when Int64   then raw
        when Float64 then raw
        end
      end

      # Bool-in-arithmetic fast path shared by #combine_plus and
      # #combine_minus: when either side is a Bool and both sides are
      # numeric, operate on the Python-coerced values (int result unless
      # a float participates, matching Python's own promotion).
      private def combine_with_bool_coercion(a : JSON::Any, b : JSON::Any, op : Char) : JSON::Any?
        return nil unless a.raw.is_a?(Bool) || b.raw.is_a?(Bool)
        an = python_number(a) || return nil
        bn = python_number(b) || return nil
        if an.is_a?(Float64) || bn.is_a?(Float64)
          af = an.to_f64
          bf = bn.to_f64
          JSON::Any.new(op == '+' ? af + bf : af - bf)
        else
          ai = an.to_i64
          bi = bn.to_i64
          JSON::Any.new(op == '+' ? ai + bi : ai - bi)
        end
      end

      # Resolves and concatenates/adds every operand of a top-level `+`
      # expression, left to right - array+array concatenates, string+string
      # concatenates, number+number adds; anything else is a strict
      # operand-class failure (Ansible fails the task, see
      # #python_type_name).
      private def evaluate_plus(segments : Array(String)) : String
        values = resolve_plus_segments_deferring_bare(segments)
        @lookup.format_value(combine_plus_chain(segments, values))
      end

      # Combines a resolved `+` chain left to right, keeping track of which
      # operands the SOURCE spells as a tuple literal.
      private def combine_plus_chain(segments : Array(String), values : Array(JSON::Any)) : JSON::Any
        tuple_flags = segments.map { |seg| tuple_literal_operand?(seg) }
        acc = values.first
        acc_tuple = tuple_flags.first
        acc_source = segments.first?
        values.each_with_index do |value, i|
          next if i == 0
          acc, acc_tuple = combine_plus_operand(acc, acc_tuple, acc_source, value, tuple_flags[i], segments[i]?)
          acc_source = nil
        end
        acc
      end

      # Python's `+` where an operand is a tuple: a tuple only concatenates
      # with another tuple (`(1, 2) + (3, 4)` is the single tuple
      # `(1, 2, 3, 4)`), and a tuple meeting anything else raises the
      # concatenation TypeError Python words after the LEFT operand.
      # Ansible behaves the same way) +
      # ['z']` fails the task), which is why a stray pair of parentheses
      # changes what `+` means. The tuple-ness has to come from the
      # operand's SOURCE shape: this evaluator's JSON store can only carry
      # a tuple's items as a plain array.
      private def combine_plus_operand(a : JSON::Any, a_tuple : Bool, a_source : String?,
                                       b : JSON::Any, b_tuple : Bool, b_source : String?) : {JSON::Any, Bool}
        # An operand whose resolution did not yield the array of its items
        # (an unresolved name inside the literal, an evaluator gap) is no
        # tuple here - the ordinary operand-class handling owns it.
        a_items = a_tuple ? a.as_a? : nil
        b_items = b_tuple ? b.as_a? : nil
        if a_items
          return {JSON::Any.new(a_items + b_items), true} if b_items
          raise PlusMinusOperandError.new(
            %(can only concatenate tuple (not "#{python_type_name(b)}") to tuple))
        end
        if b_items
          raise PlusMinusOperandError.new(tuple_right_operand_message(a))
        end
        {combine_plus(a, b, a_source, b_source), false}
      end

      # Python's wording for a non-tuple LEFT operand meeting a tuple: the
      # sequence classes name themselves and the tuple that cannot join
      private def tuple_right_operand_message(a : JSON::Any) : String
        # A marked bigint on the left of a tuple is a numeric operand, not a str to concatenate onto (issue #3529).
        if bigint_arith_operand?(a)
          return "unsupported operand type(s) for +: '#{python_type_name(a)}' and 'tuple'"
        end
        case a.raw
        when String
          if a.raw == OMIT_SENTINEL || a.raw == UNDEFINED_MARKER_SENTINEL
            return "unsupported operand type(s) for +: '#{python_type_name(a)}' and 'tuple'"
          end
          %(can only concatenate str (not "tuple") to str)
        when Array
          %(can only concatenate list (not "tuple") to list)
        else
          "unsupported operand type(s) for +: '#{python_type_name(a)}' and 'tuple'"
        end
      end

      # Whether one `+`/`-` operand expression is spelled as a Python TUPLE
      # literal - `(1, 2)`, `(3,)`, `()`, or any of those wrapped in extra
      # grouping parens (`((1, 2))`). A parenthesized expression with no
      # top-level comma is just a grouped scalar (`(3)` is the int 3), so
      # redundant parens are unwrapped instead of stopping at the first
      # pair.
      private def tuple_literal_operand?(expr : String) : Bool
        inner, suffix = split_leading_paren(expr.strip) || return false
        return false unless suffix.strip.empty?
        return true if inner.strip.empty?
        return true if top_level_comma?(inner)
        tuple_literal_operand?(inner)
      end

      private def top_level_comma?(expr : String) : Bool
        _, ops = TopLevelScanner.split(expr) { |char, _, _| char == ',' ? {",", 1} : nil }
        !ops.empty?
      end

      # Jinja/Python evaluates `+`/`-` operands left to right, but a
      # bare-undefined operand only errors when the operator itself is
      # applied - so a LATER operand whose own evaluation already fails
      # raises first. geerlingguy.moodle's
      # `moodle_instance: "{{ moodle_web_domain + ('' if moodle_web_path
      # == '' else '-' + moodle_web_path) }}"` with both vars undefined:
      # Ansible fails with "'moodle_web_path' is undefined" while the
      # old first-raise-wins map named `moodle_web_domain` (issue #512).
      # Remember (first one only) a bare-reference operand's
      # PlusMinusOperandError while the remaining operands still
      # resolve; an eager failure from a non-bare operand propagates
      # immediately, and once every operand has resolved the leftmost
      # bare-undefined operand's error wins (two bare undefineds
      # `a + b` report a, matching Python).
      private def resolve_plus_segments_deferring_bare(segments : Array(String)) : Array(JSON::Any)
        values = Array(JSON::Any).new(segments.size)
        deferred : PlusMinusOperandError? = nil
        segments.each do |seg|
          begin
            values << resolve_plus_operand(seg, strict: true)
          rescue e : PlusMinusOperandError
            raise e unless REGEX_BARE_VAR_REF.matches?(seg.strip)
            deferred ||= e
          end
        end
        raise deferred if deferred
        values
      end

      # Strict `+` operand-class gate for the dispatch's engine-first
      # branch - see the call site above for why it must run BEFORE
      # the engine. Re-runs the exact fallback resolution + combination
      # (evaluate_plus's own code path, strict raise included); only
      # PlusMinusOperandError propagates, everything else is "this
      # shape can't be validated conservatively".
      private def validate_plus_operands_strictly(expr : String, segments : Array(String)) : Bool
        return false if expr.includes?("lookup(") || expr.includes?("query(")
        # range() is an engine-only value this evaluator cannot type; the
        # engine's own TypeError already carries real's `'range' and ...`.
        return false if segments.any? { |seg| seg.strip.starts_with?("range(") }

        begin
          values = resolve_plus_segments_deferring_bare(segments)
          combine_plus_chain(segments, values)
          # The engine's BigInt + Bool path promotes through float; the
          # hand-rolled path keeps Python's exact int result.
          values.any? { |value| bigint_arith_operand?(value) }
        rescue e : PlusMinusOperandError | Krikri::FilterPluginError | Krikri::TestPluginError
          raise e
        rescue
          # Any other failure means "cannot validate conservatively"; leave engine-first untouched.
          false
        end
      end

      private def resolve_plus_operand(expr : String, strict : Bool = false) : JSON::Any
        expr = expr.strip
        # Strict +/- mode, undefined filter-chain operand: Ansible
        # hard-fails `'a' + undef_var|string` ("'undef_var' is undefined")
        # - the lenient render path below collapses the chain to "" and
        # silently concatenates. Same conservative probe the bare-reference
        # branch further down already uses (bare head genuinely absent from
        # vars, first filter not undefined-tolerant), so an evaluator gap
        # still can't become a spurious failure. Only the `+`/`-` constructs
        # pass strict: true; `~` and mult/div keep the lenient default
        # (b6a5a157's deliberate scope boundary).
        if strict && (undefined_name = Krikri.undefined_filter_chain_source(expr, @vars))
          strict_failure = Krikri.strict_undefined_failure(undefined_name, @vars, decode: @decode)
          raise PlusMinusOperandError.new(strict_failure.message, strict_failure.blamed_name)
        end
        value = resolve_plus_operand_literal(expr)
        return value if value
        if unary = unary_sign_operand(expr, strict)
          return unary
        end
        value = resolve_plus_operand_tilde(expr)
        return value if value
        value = resolve_plus_operand_mult_div(expr)
        return value if value
        value = resolve_plus_operand_recursive(expr)
        return value if value

        # `omit` isn't a variable: resolve it to the sentinel in every
        # operand position, not just strict +/- mode, so mult/div's
        # fallback keeps `_OmitType` instead of losing it to `NoneType`.
        return JSON::Any.new(OMIT_SENTINEL) if expr == "omit"
        if strict
          return JSON::Any.new(nil) if expr == "none" || expr == "None"
        end

        resolved = @lookup.resolve(expr)

        # Ansible's recursive re-templating: a bare `+`/`~` operand whose
        # stored value is itself unrendered `{{ }}` text must be
        # re-rendered here, as the other plain-lookup fallbacks
        # (ConditionalEvaluator, filter-chain head, FilterEngine's
        # `default()` argument, ComparisonEvaluator) already do - e.g.
        # `go_arch` defined via `{{ map[arch] | default(arch) }}` used
        # inside `('linux-' + go_arch + '.tar.gz')`.
        if value = retemplated_lookup_value(resolved, expr)
          return value
        end

        # Strict +/- mode, genuinely-missing operand: Ansible hard-
        # fails the task on `missing_var + 'x'` ("'missing_var' is
        # undefined") - the old lenient
        # null-collapse here made krikri silently produce the right-hand
        # side instead. Deliberately gated on the same conservative
        # bare-reference shape the strict: substitution path uses
        # (REGEX_BARE_VAR_REF): an operand resolve can also come back nil
        # for a shape this evaluator simply can't resolve (a lookup(...)
        # call, a engine-only filter chain) - failing THOSE would turn an
        # evaluator gap into a spurious task failure.
        # An out-of-range (or None-base) integer bracket index is a real
        # task failure in Ansible for every shape, lenient or
        # strict - the engine raises the same way,
        # and bracket_index_failure_message diagnoses the shape with
        # Ansible's own message. nil for every shape it can't pin down
        # (missing bare references stay on the strict/lenient gates
        # below; dict-key misses stay lenient by long-standing
        # convention).
        if resolved.nil? && (failure = bracket_index_failure(expr))
          raise PlusMinusOperandError.new(failure)
        end

        if resolved.nil? && strict && REGEX_BARE_VAR_REF.matches?(expr)
          strict_failure = Krikri.strict_undefined_failure(expr, @vars, decode: @decode)
          raise PlusMinusOperandError.new(strict_failure.message, strict_failure.blamed_name)
        end

        if resolved.nil? && strict && (head = expr[/\A[A-Za-z_][A-Za-z0-9_]*/]?) &&
           expr.matches?(/\.[A-Za-z_][A-Za-z0-9_]*\(/)
          # Ansible 2.19 never runs a method on a None-valued receiver -
          # the call short-circuits to an UndefinedMarker, so the
          # enclosing operator fails with `can only concatenate list (not
          # "UndefinedMarker") to list` rather than naming NoneType (JSON
          # null here, inofix.yapkg issue #531). Only a DEFINED head gets
          # this: a genuinely undefined head keeps the "'x' is undefined"
          # failure, and the head-keyed gate keeps lenient paths (`~`,
          # mult/div, list elements) rendering null as before.
          if @vars.has_key?(head)
            return JSON::Any.new(UNDEFINED_MARKER_SENTINEL)
          end
          strict_failure = Krikri.strict_undefined_failure(head, @vars, decode: @decode)
          raise PlusMinusOperandError.new(strict_failure.message, strict_failure.blamed_name)
        end

        resolved || JSON::Any.new(nil)
      end

      # A leading unary `-`/`+` on a non-literal operand (`-n`, `-n + 1`,
      # `2 + -n`): Python applies it to the resolved operand as a number, so
      # strings/lists raise the unary TypeError instead of the old
      # unresolved-lookup NoneType. Only reached after a negative numeric
      # literal was handled by #resolve_plus_operand_literal.
      private def unary_sign_operand(expr : String, strict : Bool) : JSON::Any?
        return nil unless expr.size > 1 && (expr[0] == '-' || expr[0] == '+')
        operand_expr = expr[1..].strip
        return nil if operand_expr.empty?
        sign = expr[0]
        operand = resolve_plus_operand(operand_expr, strict: strict)
        raw = operand.raw
        if digits = raw.as?(String).try { |text| Krikri.bigint_digits(text) }
          if sign == '-'
            flipped = digits.starts_with?('-') ? digits[1..] : "-#{digits}"
            return JSON::Any.new(Krikri.bigint_sentinel(flipped))
          end
          return JSON::Any.new(Krikri.bigint_sentinel(digits))
        end
        case raw
        when Int64
          return JSON::Any.new(sign == '-' ? -raw : raw)
        when Float64
          return JSON::Any.new(sign == '-' ? -raw : raw)
        when Bool
          int = raw ? 1i64 : 0i64
          return JSON::Any.new(sign == '-' ? -int : int)
        else
          op_name = sign == '-' ? "unary -" : "unary +"
          raise PlusMinusOperandError.new("bad operand type for #{op_name}: '#{range_operand_type_name(operand_expr, operand)}'")
        end
      end

      private def resolve_plus_operand_literal(expr : String) : JSON::Any?
        if literal = quoted_string_literal(expr) || numeric_literal(expr) ||
                     bool_literal(expr)
          return literal
        end

        return parse_literal_array(expr) if expr.starts_with?('[') && expr.ends_with?(']')

        # A dict-literal operand (`{'name': item['name'], 'home': item[
        # 'home']}` inside `acc | default([]) + [{...}]`) needs the same
        # treatment the array-literal case above already gets: without
        # it the raw `{...}` text fell through to a plain variable-name
        # lookup, which cannot resolve it, so every accumulated element
        # came back null. Reuses evaluate_dict_literal (already the
        # top-level dict-literal path) and parses its output back into
        # structured data - format_value of a Hash is JSON-compact
        # on purpose for exactly this round trip.
        if literal_dict_expr?(expr)
          rendered = evaluate_dict_literal(expr)
          return parse_rendered(rendered)
        end

        nil
      end

      private def resolve_plus_operand_tilde(expr : String) : JSON::Any?
        # A `~` sub-expression nested inside a `+`/`-`/`*` operand - Jinja2
        # binds `~` tighter than `+`/`-` (and looser than `*`/`/`), so
        # `name ~ '-' + suffix` is `(name ~ '-') + suffix` and its first
        # operand must resolve as the string concatenation, not fall through
        # to a plain-name lookup that reports it undefined.
        return nil unless segments = split_top_level_tilde(expr)
        JSON::Any.new(evaluate_tilde(segments))
      end

      private def resolve_plus_operand_mult_div(expr : String) : JSON::Any?
        # A `*`/`/`/`//` sub-expression nested inside a `+`/`-` operand
        # (`2 + 3 * 4`'s own right-hand `+`-segment) - checked here so
        # `*`/`/` bind tighter than the `+`/`-` that already split this
        # segment out, matching Jinja2 precedence.
        if mult_div = split_top_level_mult_div(expr)
          parts, ops = mult_div
          rendered = evaluate_mult_div(expr, parts, ops)
          return parse_rendered(rendered)
        end
        nil
      end

      private def resolve_plus_operand_recursive(expr : String) : JSON::Any?
        if expr.matches?(/\A(?:lookup|query|q)\s*\(.*\)\z/m)
          return JSON::Any.new(evaluate(expr))
        end
        # A filter chain or parenthesized sub-expression operand (`acc |
        # default([])` in `acc | default([]) + [item]`) needs the full
        # recursive evaluator, not the plain variable lookup below, which
        # only ever resolves a bare/dotted/indexed name.
        # A Python slice operand (`'LuaJIT ' + version[:3]`) needs the
        # engine too: the plain lookup below has no slice handling, so the
        # operand came back null and Ansible's concatenating `when:` failed
        # here with "can only concatenate str (not NoneType)".
        if expr.includes?('|') || (expr.starts_with?('(') && expr.ends_with?(')')) ||
           expr.matches?(/\[[^\[\]]*:[^\[\]]*\]/)
          # the engine FIRST, as a typed structured value: `|`
          # binds tighter than `+`, so a filter-chain operand's own result
          # type is what `combine_plus` must see - `v|string` on a float
          # var is the STRING "4.0", not the float a
          # stringify-then-`JSON.parse` round trip would produce. A
          # stringly-typed re-parse cannot distinguish a str that merely
          # LOOKS numeric from a real number; only the structured engine
          # result can. nil (engine-undefined) deliberately falls through
          # to the old path so strict-undefined operand handling is
          # untouched. Side-effecting lookups skip the engine attempt:
          # a failure here would fall back to #evaluate below and run
          # the lookup a second time.
          unless side_effecting_call?(expr)
            begin
              if value = render_via_jinja_value(expr)
                return value
              end
            rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
              raise ex
            rescue KrikriJinja::TemplateError
              # fall through to the hand-rolled path below
            end
          end
          rendered = evaluate(expr)
          # parse_rendered keeps unparseable text as a String operand;
          # falling through to @lookup.resolve would collapse this `+`
          # operand (e.g. `(inner_item.name | d('rules'))`) to undefined.
          return parse_rendered(rendered)
        end

        nil
      end

      # Whether *source_expr* reads a hostvars entry key that is
      # execution-resolved for the OWNING host - see
      # HostvarsContext.origin_host_and_key.
      private def hostvars_origin_unsafe?(source_expr : String?) : Bool
        return false unless source_expr
        if hk = HostvarsContext.origin_host_and_key(@vars, source_expr)
          VarSubstitutor.resolved_var_name?(hk[0], hk[1])
        else
          false
        end
      end

      # Re-renders a plain-lookup result whose own raw value is still
      # unrendered Jinja template text (`{%`/`{#` block tags need the
      # full engine renderer; a `{{ }}`-span re-enters this evaluator) -
      # nil when the value isn't template text at all. *source_expr* is
      # the expression the value was resolved FROM: a root published as
      # execution-resolved (registered result / set_fact / fact / loop
      # item) makes the value unsafe - returned verbatim, never
      # re-rendered (ansible-core's AnsibleUnsafe semantics).
      private def retemplated_lookup_value(resolved : JSON::Any?, source_expr : String? = nil) : JSON::Any?
        return nil unless resolved
        return nil if VarSubstitutor.unsafe_root?(@vars, source_expr)
        # The OTHER host's registry: a value read through
        # `hostvars[<other>].<name>` whose name is execution-resolved for
        # THAT host (registered result / set_fact / fact) is verbatim
        # content - never re-rendered, no matter that the reading host's
        # own registry knows nothing of the name.
        return nil if hostvars_origin_unsafe?(source_expr)

        # A hostvars-rooted expression re-renders with the OTHER host's
        # scope (Ansible's HostVarsVars templar) - see
        # HostvarsContext. The unsafe gates above/below still apply: the
        # other host's own execution-resolved values are gated by its
        # registry (the merged scope carries its inventory_hostname), and
        # hostile stored text by the value-level registry.
        render_vars = if (host = HostvarsContext.origin_host(@vars, source_expr)) &&
                         (merged = HostvarsContext.merged_vars(host, @vars))
                        merged
                      else
                        @vars
                      end

        # An Array/Hash resolved value can hold nested String elements
        # that are STILL unrendered `{{ }}` text one level down - the
        # Same class of gap `JinjaRenderer.rerender_nested_templates`
        # exists for: a container whose leaf values are still
        # unrendered `{{ }}` text (e.g. a list of dicts whose values
        # reference `ansible_facts.fqdn`) must be re-rendered here, via
        # the same recursive helper the engine path uses.
        raw = resolved.raw
        if raw.is_a?(Array) || raw.is_a?(Hash)
          # defer_unresolved: Jinja2/Ansible templates a container's
          # values lazily, on access - a filter chain over a list of dicts
          # (`mylist | selectattr('state', ...)`) that only ever reads ONE
          # field must not fail on a SIBLING field whose own template
          # references an intentionally-undefined caller variable.
          # The eager whole-structure render below is
          # kept (it feeds every full-structure consumer: sort/join/combine/
          # to_json...), but a leaf that bottoms out at an undefined name is
          # left raw so the chain behaves like Jinja's lazy containers;
          # access points that DO read the leaf render it strictly
          # (FilterEngine's map/selectattr attribute extraction and the
          # to_json-family serializers), so nothing that today hard-fails
          # silently succeeds with different values.
          #
          # The container is registered as the value this fiber is templating
          # for the walk's duration: real templates the variable itself, so a
          # top-level fact read inside one of its leaves warns at THAT leaf's
          # declaration (e.g. a cfssl role's
          # `with_items: "{{ certificate_directive | dict2items }}"`, issue
          # #2430). Without the registration the read reached no preparing
          # value, so the block vanished.
          #
          # A dict2items loop source is the one exception: it copies these
          # members into the items it builds, which real renders (and tags)
          # when each ITEM is templated, so the leaves stay here (see
          # VarSubstitutor#member_copying_loop_source?).
          return resolved if VarSubstitutor.deferring_container_leaves?
          return VarSubstitutor.with_preparing_container(
            VarSubstitutor.host_from_vars(@vars), source_expr, render_vars) do
            JinjaRenderer.rerender_nested_templates(resolved, VarSubstitutor.new(vars: render_vars), defer_unresolved: true)
          end
        end

        return nil unless raw.is_a?(String)
        return nil if VarSubstitutor.verbatim_value?(@vars, source_expr, raw)
        if raw.includes?("{%") || raw.includes?("{#")
          # Block tags need the full engine renderer, not this plain
          # `{{ }}`-only evaluator - see variable_lookup.cr's identical
          # fix for the full rationale .
          rendered = JinjaRenderer.new(render_vars, @decode).render(raw)
          return Rerender.rendered_value(raw, rendered) if Rerender.zero_output_blank?(raw, rendered)
          return parse_rendered(rendered)
        end

        return nil unless raw.includes?("{{")
        # Strict-span parity: a
        # whole-single-span templated value read through this plain-lookup
        # fallback under an active strict span re-renders STRICTLY - a
        # `vars:` value of `{{ undefined_deep }}` consumed by
        # `"{{ 'a' ~ badvar ~ 'b' }}"` fails at the use site
        # ("'undefined_deep' is undefined"), exactly like the
        # VariableLookup whole-span path already does; the old lenient
        # `evaluate(inner)` here silently collapsed the value to "" and
        # both a task NAME's warning block and a module arg's strict
        # finalization never saw the failure. Multi-part and block-tag
        # values keep the lenient render: real renders those with inline
        # error markers instead of raising (p6 probe).
        ws = raw.strip
        whole_span = ws.starts_with?("{{") && ws.ends_with?("}}") &&
                     (ws.split("{{").size - 1) == 1 && (ws.split("}}").size - 1) == 1
        if VarSubstitutor.strict_span_active? && whole_span
          rendered = VarSubstitutor.new(vars: render_vars).substitute(raw, strict: true)
          if none = none_whole_span_value(render_vars, raw, rendered)
            return none
          end
          return parse_rendered(rendered)
        end
        if whole_span
          inner = VarSubstitutor.whole_span_expression(ws)
          rendered = render_vars.same?(@vars) ? evaluate(inner) : ExpressionEvaluator.new(render_vars, @decode).evaluate(inner)
          if none = none_whole_span_value(render_vars, raw, rendered)
            return none
          end
          return parse_rendered(rendered)
        end
        # A value that is NOT one whole `{{ }}` span (literal text around
        # spans, or several spans) is TEMPLATE SOURCE, not an expression -
        # it needs the template renderer, the same hand-rolled substitute
        # the direct `{{ }}`-arg path uses (its mixed-span rendering keeps
        # Ansible's native list repr, `['a', 'b']`). The old fall-through
        # fed such raw text to evaluate() as if it were an expression, and
        # a value like `{{ playbook_dir }}/groups/{{ item }}/graylog` got
        # its literal `/` characters parsed as division operators
        # (`unsupported operand type(s) for /: 'dict' and 'NoneType'`).
        rendered = VarSubstitutor.new(vars: render_vars).substitute(raw)
        parse_rendered(rendered)
      end

      # The None a whole-span variable value's own template evaluates to,
      # for the read paths above. `v: "{{ none }}"` IS None in real
      # ansible (native typing keeps the expression's type), but a TEXT
      # render prints Python's None as "", so a filter chain reading the
      # value treated it as an EMPTY sequence: `v | join(',')` rendered ""
      # and `v | first` reported "No first item, sequence was empty."
      # where real 2.21.6 fails both with "'NoneType' object is not
      # iterable" (issue #2892). Only a render that came
      # out EMPTY is re-checked - every other shape keeps the
      # render-then-retype behavior of the paths above byte-identical -
      # and the structured probe is skipped for a value whose own template
      # runs a lookup, so it can never re-run a side-effecting call.
      private def none_whole_span_value(render_vars : Hash(String, JSON::Any), raw : String, rendered : String) : JSON::Any?
        return nil unless rendered.empty?
        return nil if Krikri.probe_has_side_effecting_call?(raw, render_vars)
        structured = begin
          Rerender.whole_span_structured(render_vars, raw)
        rescue e : KrikriJinja::TemplateError
          Rerender.re_raise_recursion(e)
          nil
        end
        structured if structured && structured.raw.nil?
      end

      # Splits *expr* on every top-level `~` (outside quotes/brackets),
      # same depth-tracking approach as #split_top_level_plus - a
      # separate copy (rather than a parameterized shared helper) since
      # `~` needs none of #split_top_level_plus's `+`-vs-`-`-adjacent
      # bookkeeping.
      private def split_top_level_tilde(expr : String) : Array(String)?
        parts, ops = TopLevelScanner.split(expr) { |char, _, _| char == '~' ? {"~", 1} : nil }
        ops.empty? ? nil : parts
      end

      # `~` always stringifies both operands (unlike `+`, which errors on
      # a type mismatch) - reuses #resolve_plus_operand for parsing each
      # segment (literal/paren/filter-chain/plain-variable resolution is
      # identical either way), then joins their string forms directly
      # rather than #combine_plus's type-preserving add/concat.
      private def evaluate_tilde(segments : Array(String)) : String
        segments.map { |seg| @lookup.format_value(resolve_plus_operand(seg)) }.join
      end

      private def quoted_string_literal(expr : String) : JSON::Any?
        return nil if expr.size < 2
        return nil unless expr[0] == expr[-1] && (expr[0] == '\'' || expr[0] == '"')
        JSON::Any.new(expr[1..-2])
      end

      # Stricter counterpart to #quoted_string_literal: nil unless *expr*
      # is a single quoted literal spanning its ENTIRE length, not just
      # matching first/last characters. `'a' + var + 'b'` starts and
      # ends with `'` too but is a `+` chain, not one literal -
      # confirmed by walking from the opening quote and requiring its
      # first unescaped matching close to be the expression's last
      # character.
      private def sole_quoted_literal?(expr : String) : String?
        return nil if expr.size < 2
        quote = expr[0]
        return nil unless quote == '\'' || quote == '"'

        i = 1
        while i < expr.size
          char = expr[i]
          if char == '\\' && i + 1 < expr.size
            i += 2
            next
          end
          if char == quote
            return i == expr.size - 1 ? expr[1...i] : nil
          end
          i += 1
        end
        nil
      end

      private def numeric_literal(expr : String) : JSON::Any?
        if int_val = expr.to_i64?
          JSON::Any.new(int_val)
        elsif digits = bigint_literal_digits(expr)
          # Jinja/Python integer literals are arbitrary precision; Crystal's
          # to_i64? overflow fell through to to_f64?, demoting a wide literal
          # to a float (issue #3042). Keep the exact digits the way YAML wide
          # integers already do.
          JSON::Any.new(Krikri.bigint_sentinel(digits))
        elsif float_val = expr.to_f64?
          JSON::Any.new(float_val)
        end
      end

      private def bigint_literal_digits(expr : String) : String?
        return nil unless expr.matches?(/\A[-+]?\d[\d_]*\z/)
        return nil if expr.matches?(/\A[-+]?0\d/)
        digits = expr.delete('_')
        digits = digits[1..] if digits.starts_with?('+')
        digits.matches?(/\A-?(0|[1-9]\d*)\z/) ? digits : nil
      end

      # A bare `true`/`false`/`True`/`False` literal operand - real
      # Jinja2/Python accepts both capitalizations, and a Bool operand
      # reaches the +/- combines as its int-subclass value.
      private def bool_literal(expr : String) : JSON::Any?
        case expr
        when "true", "True"   then JSON::Any.new(true)
        when "false", "False" then JSON::Any.new(false)
        end
      end

      # Python/Jinja2 `range(stop)` / `range(start, stop)` /
      # `range(start, stop, step)` - each argument may itself be an
      # expression (a variable, a filter chain, ...), so every part is
      # evaluated (not just parsed as a literal int) before being coerced
      # to Int32. Matches Python's own half-open, stop-exclusive range.
      # Whether *expr* is ENTIRELY one bare `prefix(...)` function call -
      # not just "starts with prefix( and ends with some )", which a
      # trailing filter chain's own closing paren can satisfy too
      # (`lookup('env', 'X') | default('2.0.3', true)` starts with
      # "lookup(" and does end with ")" - just default(...)'s, not
      # lookup(...)'s own matching one). Finds the paren that actually
      # matches `prefix`'s own opening one (depth/quote-aware) and
      # confirms it's the expression's last character; if there's
      # trailing content after it (like " | default(...)"), this isn't
      # a bare call at all. A naive starts/ends check would swallow a
      # trailing filter chain (`lookup(...) | default(...)`) into
      # evaluate_lookup as one garbled argument.
      # Returns the index of the closing paren that matches the opening
      # paren at *open_index*, depth/quote-aware - unlike #bare_call?,
      # doesn't require that close to be the expression's last
      # character, so a caller can locate a call's real end even when
      # something else (a chained `.method()`) follows it. nil if
      # *open_index* isn't actually an open paren or none matches.
      private def matching_close_paren_index(expr : String, open_index : Int32) : Int32?
        return nil unless expr[open_index]? == '('

        depth = 1
        quote_state = QuoteScanState.new
        ((open_index + 1)...expr.size).each do |i|
          char = expr[i]
          if quote_state.quoted?
            quote_state.feed(char)
            next
          end
          case char
          when '\'', '"'
            quote_state.enter(char)
          when '('
            depth += 1
          when ')'
            depth -= 1
            return i if depth == 0
          end
        end
        nil
      end

      private def bare_call?(expr : String, prefix : String) : Bool
        return false unless expr.starts_with?(prefix) && expr.ends_with?(')')

        depth = 0
        quote_state = QuoteScanState.new
        (prefix.size...expr.size).each do |i|
          char = expr[i]
          if quote_state.quoted?
            quote_state.feed(char)
            next
          end
          case char
          when '\'', '"'
            quote_state.enter(char)
          when '('
            depth += 1
          when ')'
            if depth == 0
              return i == expr.size - 1
            end
            depth -= 1
          end
        end
        false
      end

      # The type real names for a bad range() argument: a scalar read from
      # a variable is tagged, one written in the template is plain, and a
      # container is the lazy wrapper in both cases.
      private def range_operand_type_name(source : String, value : JSON::Any) : String
        literal = source.strip.matches?(/\A['"\d.+-]/)
        case value.raw
        when Hash    then "_AnsibleLazyTemplateDict"
        when Array   then "_AnsibleLazyTemplateList"
        when String  then literal ? "str" : "_AnsibleTaggedStr"
        when Int64   then literal ? "int" : "_AnsibleTaggedInt"
        when Float64 then literal ? "float" : "_AnsibleTaggedFloat"
        else              Krikri.python_value_type_name(value)
        end
      end

      private def evaluate_range(args : String) : JSON::Any
        raw_parts = args.strip.empty? ? [] of String : split_top_level_commas(args)
        if raw_parts.empty?
          raise Krikri::UndefinedVariableError.new("Error rendering template: range expected at least 1 argument, got 0")
        end
        if raw_parts.size > 3
          raise Krikri::UndefinedVariableError.new(
            "Error rendering template: range expected at most 3 arguments, got #{raw_parts.size}")
        end
        parts = raw_parts.map do |part|
          value = resolve_plus_operand(part)
          value.as_i? || raise Krikri::UndefinedVariableError.new(
            "Error rendering template: '#{range_operand_type_name(part, value)}' object cannot be interpreted as an integer")
        end
        start, stop, step = case parts.size
                            when 1 then {0, parts[0], 1}
                            when 2 then {parts[0], parts[1], 1}
                            else        {parts[0], parts[1], parts[2]}
                            end
        if step == 0
          raise Krikri::UndefinedVariableError.new("Error rendering template: range() arg 3 must not be zero")
        end

        values = [] of JSON::Any
        n = start
        if step > 0
          while n < stop
            values << JSON::Any.new(n.to_i64)
            n += step
          end
        else
          while n > stop
            values << JSON::Any.new(n.to_i64)
            n += step
          end
        end
        JSON::Any.new(values)
      end

      # `dict(iterable)` - see the `bare_call?(expr, "dict(")` call site
      # above for the full rationale. *args* is the single positional
      # argument's raw text (a filter chain, bare variable, mapping, or
      # iterable of 2-element pairs). Python's own error wording for every
      # malformed shape must surface (not be swallowed into `{}`).
      private def evaluate_dict_call(args : String) : JSON::Any
        return JSON::Any.new(Hash(String, JSON::Any).new) if args.strip.empty?
        positional = split_top_level_commas(args)
        if positional.size > 1
          raise Krikri::UndefinedVariableError.new(
            "Error rendering template: dict expected at most 1 argument, got #{positional.size}")
        end
        arg = positional[0]?.to_s.strip
        return JSON::Any.new(Hash(String, JSON::Any).new) if arg.empty?

        value = resolve_plus_operand(arg)
        case raw = value.raw
        when Hash
          return JSON::Any.new(raw.dup)
        when Array
          result = Hash(String, JSON::Any).new
          raw.each_with_index do |element, index|
            if items = element.as_a?
              unless items.size == 2
                raise Krikri::UndefinedVariableError.new(
                  "Error rendering template: dictionary update sequence element ##{index} has length #{items.size}; 2 is required")
              end
              result[items[0].as_s? || items[0].to_json] = items[1]
            elsif element.raw.is_a?(String)
              chars = element.as_s.chars
              unless chars.size == 2
                raise Krikri::UndefinedVariableError.new(
                  "Error rendering template: dictionary update sequence element ##{index} has length #{chars.size}; 2 is required")
              end
              result[chars[0].to_s] = JSON::Any.new(chars[1].to_s)
            else
              raise Krikri::UndefinedVariableError.new(
                "Error rendering template: cannot convert dictionary update sequence element ##{index} to a sequence")
            end
          end
          return JSON::Any.new(result)
        when String
          return JSON::Any.new(Hash(String, JSON::Any).new) if value.as_s.empty?
          raise Krikri::UndefinedVariableError.new(
            "Error rendering template: dictionary update sequence element #0 has length 1; 2 is required")
        else
          raise Krikri::UndefinedVariableError.new(
            "Error rendering template: '#{range_operand_type_name(arg, value)}' object is not iterable")
        end
      end

      # A literal Jinja dict (`{item.name: new_value}`, `{"a": 1}`) - each
      # key AND value resolved as a full expression via resolve_plus_
      # operand (a bare identifier, dotted path, quoted literal, or filter
      # chain), unlike FilterEngine's own parse_dict_literal (used only
      # for a filter argument like `combine({...})`), which treats the key
      # as literal already-final text. A key that resolves to a non-
      # string (e.g. a bare number) is stringified, matching how a real
      # dict's string keys work once templated.
      private def evaluate_dict_literal(expr : String) : String
        inner = expr[1..-2].strip
        return @lookup.format_value(JSON::Any.new(Hash(String, JSON::Any).new)) if inner.empty?

        h = Hash(String, JSON::Any).new
        split_top_level_commas(inner).each do |pair|
          # Quote/bracket-aware split so a quoted key containing ':' (or a
          # value holding a slice/colon) stays intact instead of cutting
          # the entry at the first colon inside the key.
          split = split_first_top_level_colon(pair.strip)
          unless split
            raise RenderExpressionError.new("Syntax error in template: expected token ':', got '}'")
          end
          key_part, val_part = split

          key_value = resolve_plus_operand(key_part.strip)
          key = key_value.as_s? || key_value.as_i64?.try(&.to_s) || @lookup.format_value(key_value)
          value = resolve_plus_operand(val_part.strip)
          # An `omit` VALUE drops its whole key, the same way it drops a
          # module parameter - verified against ansible-core 2.19.4:
          # `{{ {'a': 1, 'b': v_omit} }}` renders as `{"a": 1}`, not as a
          # "b" key holding a placeholder. Without this the raw sentinel
          # text became the key's real value.
          next if omit?(value)
          h[key] = value
        end

        @lookup.format_value(JSON::Any.new(h))
      end

      # A literal Jinja list (`['/dev', '/dev/shm']`, or `[item]` - a
      # single-element array wrapping a *variable* reference, dev-sec
      # an accumulator's `acc | default([]) + [item]`
      # pattern) - each element is resolved the same way any other `+`
      # operand is (literal, or a variable/dotted/indexed lookup),
      # rather than requiring the whole thing to already be valid JSON
      # (which a bare identifier element like `item` never is).
      private def parse_literal_array(expr : String) : JSON::Any
        inner = expr[1..-2].strip
        return JSON::Any.new([] of JSON::Any) if inner.empty?

        # An `omit` ELEMENT is removed from the list rather than kept as
        # a placeholder - verified against ansible-core 2.19.4:
        # `{{ [1, v_omit, 3] }}` renders as `[1, 3]`.
        elements = split_top_level_commas(inner)
          .map { |elem| resolve_plus_operand(elem) }
          .reject { |elem| omit?(elem) }
        JSON::Any.new(elements)
      end

      # Whether *value* is the omit sentinel (see Krikri::
      # OMIT_SENTINEL) - the marker Ansible's `omit` leaves behind
      # for a container/parameter to drop rather than render.
      private def omit?(value : JSON::Any) : Bool
        value.as_s? == OMIT_SENTINEL
      end

      # Jinja2's `*sequence` call-argument unpacking, which legalises only
      # as the LAST argument of a call (`lookup('items', *t)`); the
      # sequence's elements become the call's trailing positional
      # arguments. Every call form's argument list here is split as raw
      # text and each part evaluated on its own, so a leading `*` reached
      # the top-level `*`/`/` splitter with an empty left operand instead
      # and raised "unsupported operand type(s) for *: 'NoneType' and
      # 'list'" (issue #842). Live-verified against ansible-core 2.19.11:
      # `query('items', *t)` passes t's elements as separate terms, `*[]`
      # contributes no term at all, a star over a string unpacks its
      # characters and over a dict its keys (Python's own `f(*iterable)`
      # semantics), and a star anywhere but last is a template SYNTAX
      # error - not a call shape this rewrites.
      private def expand_trailing_star_arg(parts : Array(String)) : Array(String)
        last = parts.last?
        return parts unless last && last.strip.starts_with?('*')
        # `**mapping` (Jinja2's keyword-argument unpacking) is a different
        # call shape, left exactly as it was.
        return parts if last.strip.starts_with?("**")
        starred = resolve_plus_operand(last.strip[1..].strip)
        elements = case raw = starred.raw
                   when Array  then raw
                   when String then raw.chars.map { |char| JSON::Any.new(char.to_s) }
                   when Hash   then raw.keys.map { |key| JSON::Any.new(key) }
                   else             return parts
                   end
        # Each element goes back through the same per-term evaluation the
        # literal arguments do, so it must be re-encoded as expression
        # text: Python's repr keeps a string's type where a bare rendering
        # would re-type digits/bools, and nil has no repr an expression
        # parser reads back, hence the `none` literal.
        expanded = elements.map do |element|
          element.raw.nil? ? "none" : @lookup.python_repr(element)
        end
        parts[0...-1] + expanded
      end

      private def split_top_level_commas(expr : String) : Array(String)
        # A trailing comma is legal Python/Jinja syntax for list/dict
        # literals (and call argument lists), yielding no extra element -
        # keeping the empty final part made each element parser see a
        # bogus empty operand (`['a', 'b', ]` evaluated a variable named
        # ''; round 5250000, cans.package-install).
        parts, _ = TopLevelScanner.split(expr, drop_trailing_empty: true) { |char, _, _| char == ',' ? {",", 1} : nil }
        parts
      end

      # Ansible's Python type name for a +/- operand value, for the
      # strict failure messages (`unsupported operand type(s) for +:
      # 'NoneType' and 'str'`). The OMIT_SENTINEL string is this
      # codebase's own encoding of Ansible's omit - live-verified
      # against local ansible-core: real Python reports an omit operand
      # by its class name `_OmitType` (`can only concatenate str (not
      # "_OmitType") to str`, `unsupported operand type(s) for +:
      # '_OmitType' and 'str'`), so the older plain-"omit" wording here
      # was renamed to match. The UNDEFINED_MARKER_SENTINEL string is the
      # same encoding for Ansible 2.19's UndefinedMarker (a method call
      # on a None-valued variable short-circuits to undefined, issue
      # #531) - real Python names the class the same way.
      private def python_type_name(value : JSON::Any) : String
        return "_OmitType" if value.raw == OMIT_SENTINEL
        return "UndefinedMarker" if value.raw == UNDEFINED_MARKER_SENTINEL
        # A marked bigint is real's tagged int subclass, not the plain int Krikri.python_type_name reports:
        # operand errors name the class Python actually held (issue #3529, live-verified vs 2.21.6).
        return "_AnsibleTaggedInt" if bigint_arith_operand?(value)
        case value.raw
        when Nil     then "NoneType"
        when Bool    then "bool"
        when Int64   then "int"
        when Float64 then "float"
        when String  then "str"
        when Array   then "list"
        when Hash    then "dict"
        else              "object"
        end
      end

      private def sentinel_operand?(value : JSON::Any) : Bool
        value.raw == OMIT_SENTINEL || value.raw == UNDEFINED_MARKER_SENTINEL
      end

      private def error_operand_type_name(source : String?, value : JSON::Any, runtime : Bool) : String
        runtime ? runtime_operand_type_name(source, value) : python_type_name(value)
      end

      # Python's runtime class name for an operand when wording a TypeError:
      # unlike #python_type_name, this keeps the engine's boxed value (a
      # markupsafe Markup from `| safe`, ansible's datatagged/lazy classes
      # for playbook-sourced variables) so the wording matches real's.
      private def runtime_operand_type_name(source : String?, value : JSON::Any) : String
        return "_OmitType" if value.raw == OMIT_SENTINEL
        return "UndefinedMarker" if value.raw == UNDEFINED_MARKER_SENTINEL
        if source && !side_effecting_call?(source)
          begin
            if typed = render_via_jinja_value_typed(source).try(&.[0])
              return JinjaRenderer.runtime_type_name(typed)
            end
          rescue
          end
        end
        source ? range_operand_type_name(source, value) : python_type_name(value)
      end

      private def combine_plus(a : JSON::Any, b : JSON::Any, a_source : String? = nil,
                               b_source : String? = nil) : JSON::Any
        # The omit sentinel is itself a String, so it would otherwise hit
        # the {String, String} branch below and silently concatenate -
        # Ansible fails the task on an omit operand (`_OmitType`).
        # Omit on the LEFT: every real Python class pair fails the same
        # way (`unsupported operand type(s) for +: '_OmitType' and 'str'`).
        # The UNDEFINED_MARKER_SENTINEL is guarded identically: it is
        # itself a String, so without the guard it would silently hit the
        # {String, String} branch below, while Ansible 2.19 reports the
        # operand as UndefinedMarker (issue #531).
        if a.raw == OMIT_SENTINEL || a.raw == UNDEFINED_MARKER_SENTINEL
          raise PlusMinusOperandError.new(
            "unsupported operand type(s) for +: '#{runtime_operand_type_name(a_source, a)}' and '#{runtime_operand_type_name(b_source, b)}'")
        end
        if b.raw == OMIT_SENTINEL || b.raw == UNDEFINED_MARKER_SENTINEL
          a_name = runtime_operand_type_name(a_source, a)
          b_name = runtime_operand_type_name(b_source, b)
          case a.raw
          when String
            # markupsafe's Markup.__add__ returns NotImplemented for
            # non-str operands, so CPython names both classes instead.
            if a_name == "Markup"
              raise PlusMinusOperandError.new(
                "unsupported operand type(s) for +: '#{a_name}' and '#{b_name}'")
            end
            raise PlusMinusOperandError.new(
              %(can only concatenate str (not "#{b_name}") to str))
          when Array
            raise PlusMinusOperandError.new(
              %(can only concatenate list (not "#{b_name}") to list))
          else
            raise PlusMinusOperandError.new(
              "unsupported operand type(s) for +: '#{a_name}' and '#{b_name}'")
          end
        end

        if bigint_arith_operand?(a) || bigint_arith_operand?(b)
          return combine_bigint_arith(a, b, "+")
        end

        if coerced = combine_with_bool_coercion(a, b, '+')
          return coerced
        end

        case {a.raw, b.raw}
        when {Array, Array}
          JSON::Any.new(a.as_a + b.as_a)
        when {String, String}
          JSON::Any.new(a.as_s + b.as_s)
        when {Int64, Int64}
          JSON::Any.new(a.as_i64 + b.as_i64)
        when {Float64, Float64}
          JSON::Any.new(a.as_f + b.as_f)
        when {Int64, Float64}
          JSON::Any.new(a.as_i64.to_f64 + b.as_f)
        when {Float64, Int64}
          JSON::Any.new(a.as_f + b.as_i64.to_f64)
        when {String, _}
          # Real Python/Ansible: a str left operand can only concatenate
          # another str (`can only concatenate str (not "NoneType") to
          # str`) - previously this branch string-concatenated the
          # rendered forms, silently absorbing null/omit/number/list
          # operands Ansible hard-fails on.
          raise PlusMinusOperandError.new(
            "can only concatenate str (not \"#{python_type_name(b)}\") to str")
        when {Array, _}
          raise PlusMinusOperandError.new(
            "can only concatenate list (not \"#{python_type_name(b)}\") to list")
        else
          raise PlusMinusOperandError.new(
            "unsupported operand type(s) for +: '#{python_type_name(a)}' and '#{python_type_name(b)}'")
        end
      end

      # Finds the last top-level binary `-` (see #binary_minus_at? for
      # when a raw `-` is one), outside quotes/brackets/parens, and
      # splits *expr* around it - left-associative, so `a - b - c` splits
      # as `(a - b) - c` (matching Jinja2/Python), never `a - (b - c)`.
      # nil if there's no such split point at all (not a subtraction).
      private def split_top_level_minus(expr : String) : {String, String}?
        scanner = TopLevelScanner.new
        split_at = nil.as(Int32?)
        expr.each_char.with_index do |char, i|
          scanner.advance(char)
          split_at = i if scanner.top_level? && binary_minus_at?(expr, i)
        end
        return nil unless i = split_at
        {expr[0...i].strip, expr[(i + 1)..].strip}
      end

      # Real ansible (issue #338) settles this the way Jinja's own lexer
      # does: spacing never decides operand-hood, because "-" simply
      # is not part of any identifier - `python3-pkgs` tokenises as the
      # subtraction `python3 - pkgs` and ansible's strict templar fails
      # the task with "'python3' is undefined", while this evaluator's
      #       # unspaced extension is deliberately token-shape evidence only -
      # what sits immediately beside the dash - so the split stays a
      # pure string question: the strictness verdict itself stays inside
      # #evaluate_minus, which re-raises ansible's strict-undefined
      # message for an operand it cannot resolve. The one shape
      # Jinja's lexer consumes as a single token but this split would
      # otherwise still see as subtraction is the float exponent `1e-5`:
      # python lexes the whole digit run plus sign as one number before
      # any operator exists, and there is no partition of it into a
      # working subtraction, so a digit run ending in e is carved out
      # (an identifier run genuinely subtracting a number can't collide:
      # python identifiers never start with a digit, so `a5e-2` reads
      # apart from `1e-5` just the way the lexer meant them to).
      private def binary_minus_at?(expr : String, i : Int32) : Bool
        return false unless expr[i] == '-'
        return false unless i > 0 && i + 1 < expr.size
        return true if expr[i - 1] == ' ' && expr[i + 1] == ' '

        return false unless ident_char?(expr[i - 1]) || expr[i - 1].in?(')', ']')
        return false unless ident_char?(expr[i + 1]) || expr[i + 1] == '('
        !float_exponent_sign?(expr, i)
      end

      private def ident_char?(char : Char) : Bool
        char.ascii_alphanumeric? || char == '_'
      end

      # The maximal identifier run ending immediately before the dash,
      # read backwards - matching python's lexer, which would never cut
      # this run open, not even at the digit/letter boundary inside one
      # token like `1e-5`.
      private def float_exponent_sign?(expr : String, minus_index : Int32) : Bool
        start = minus_index
        while start > 0 && ident_char?(expr[start - 1])
          start -= 1
        end
        token = expr[start...minus_index]
        token.size > 1 && token[-1].in?('e', 'E') &&
          token[...-1].each_char.all?(&.ascii_number?)
      end

      # The engine-first attempt for a leading-paren expression, split out
      # of #evaluate_expr_access so the strict bracket-index check below
      # sits OUTSIDE the blanket rescue (a raise from it must propagate as
      # a real task failure, not be swallowed into the hand-rolled
      # fallback and silently collapse to "undefined" again).
      private def evaluate_leading_paren_via_jinja(expr : String, paren : {String, String}) : String
        begin
          value = render_via_jinja_value(expr)
        rescue e : KrikriJinja::TemplateError
          # The engine's out-of-range list/tuple subscript failure is a
          # real task failure, not an engine-capability gap - surface it
          # as this evaluator's own strict bracket-index error (same
          # UndefinedVariableError type and krikri message convention the
          # plain-bracket path raises) instead of degrading to the lenient
          # hand-rolled fallback.
          if failure = strict_undefined_from_template_error(e, expr)
            raise failure
          end
          # A converting filter that consumed a false else-less inline
          # conditional is real's filter-plugin failure, not a gap the
          # hand-rolled chain may answer (it would convert the undefined
          # head to 0/"" instead of failing) - issue #2916, live-verified
          # vs ansible-core 2.21.6.
          if e.kind == KrikriJinja::ErrorKind::Undefined &&
             (failure = no_else_undefined_filter_failure(expr, e))
            raise failure
          end
          return evaluate_leading_paren_hand_rolled(paren)
        end

        # the engine resolves a bracket index into Python None (or an
        # out-of-range index into a real list) to its own Undefined -
        # a Crystal nil here, indistinguishable from a genuinely-undefined
        # base - so the strict check runs on BOTH a nil result and a
        # defined-but-null (real None) one before anything renders.
        if (value.nil? || value.not_nil!.raw.nil?) &&
           (failure = bracket_index_failure(expr))
          raise UndefinedVariableError.new(failure)
        end
        return undefined_render(expr) unless value
        @lookup.format_value(value)
      end

      # The engine's out-of-range subscript ("has no element") and strict
      # dict-attribute miss ("has no attribute") are real task failures, not
      # engine-capability gaps - return this evaluator's own strict error, or
      # nil when the raise is a fallback shape. `attribute_only: true` keeps
      # the dict-literal branch's narrower historical check.
      private def strict_undefined_from_template_error(error : KrikriJinja::TemplateError, expr : String, attribute_only : Bool = false) : UndefinedVariableError?
        if error.kind == KrikriJinja::ErrorKind::Undefined
          if wording = Krikri.structured_or_dict_error_wording(error, expr, @vars)
            return UndefinedVariableError.new(wording)
          end
        end
        if !attribute_only && error.message.try(&.includes?("has no element"))
          return UndefinedVariableError.new(bracket_index_failure(expr) || error.message.not_nil!)
        end
        if error.kind == KrikriJinja::ErrorKind::Undefined &&
           (raw = error.raw_message) && raw.includes?("has no attribute")
          return UndefinedVariableError.new(Krikri.jinja_attribute_miss_wording(raw))
        end
        nil
      end

      # Krikri.bracket_index_failure_message for this expression, with any
      # internal evaluation failure (unknown the engine feature, depth guard)
      # demoted to "no detectable failure" so the strict check can never
      # turn an evaluator gap into a spurious task failure.
      private def bracket_index_failure(expr : String) : String?
        begin
          Krikri.bracket_index_failure_message(expr, @vars, decode: @decode)
        rescue e
          Rerender.re_raise_recursion(e)
          nil
        end
      end

      # Hand-rolled fallback for a leading-paren expression: resolves
      # the inner expression (same operand resolution `+` uses - a literal,
      # a variable, or a whole sub-expression with its own filter chain),
      # walks any trailing `.attr`/`[idx]` suffix against that result, and
      # applies a trailing filter chain. Reached only when the engine-first
      # #evaluate_leading_paren_via_jinja declined the expression.
      private def evaluate_leading_paren_hand_rolled(paren : {String, String}) : String
        inner, suffix = paren
        return evaluate(inner.strip) if suffix.empty?

        parsed = evaluate_paren_operand(inner)
        walk_part, filter_part = split_suffix_walk_and_filters(suffix)
        # The split cuts at the `|` itself, so the walk-able prefix keeps
        # the blank before it (".versions | ..." -> ".versions ") -
        # `@lookup.walk` does no trimming of its own, so that trailing
        # blank made it look up the dict key "versions " and return nil,
        # collapsing the whole expression to "undefined". Same
        # diodonfrost.vagrant shape as the engine-side unknown-filter
        # gate in `JinjaRenderer#evaluate_value!` - this is that
        # branch's hand-rolled fallback path, which a non-the engine filter
        # name (one only FilterEngine implements) still reaches.
        walk_part = walk_part.strip

        value = if walk_part.empty?
                  parsed
                else
                  walked = @lookup.walk(parsed, walk_part)
                  return "undefined" unless walked
                  walked
                end

        return @lookup.format_value(value) if filter_part.strip.empty?

        segments = FilterEngine.split_chain(filter_part.strip)
        result = segments.reduce(value) { |acc, filter_expr| @filter.apply(acc, filter_expr) }
        @lookup.format_value(result)
      end

      # A leading-paren suffix (`(expr).foo[0] | bar(...)`) can carry a
      # dotted/indexed access portion, a `|`-chained filter pipeline, or
      # both - `@lookup.walk` only understands the former, so a suffix
      # that's a pure filter chain (e.g.
      # `((sysctl_config | combine(...)) | combine(...)) | combine(...)`,
      # where the leading-paren's own suffix is another `| combine(...)`)
      # previously went straight into `walk`, which had no `.attr`/`[idx]`
      # to find and returned nil, collapsing the whole expression to
      # "undefined". Splits at the first top-level `|` (respecting quotes/
      # bracket depth, same approach as FilterEngine.split_chain) so the
      # walk-able prefix and the filter-chain remainder are handled
      # separately.
      private def split_suffix_walk_and_filters(suffix : String) : {String, String}
        scanner = TopLevelScanner.new
        suffix.each_char.with_index do |char, i|
          scanner.advance(char)
          return {suffix[0...i], suffix[(i + 1)..]} if char == '|' && scanner.top_level?
        end
        {suffix, ""}
      end

      private def evaluate_minus(left_expr : String, right_expr : String) : String
        left = resolve_minus_operand(left_expr)
        right = resolve_plus_operand(right_expr, strict: true)
        @lookup.format_value(combine_minus(left, right, left_expr, right_expr))
      end

      private def resolve_minus_operand(expr : String) : JSON::Any
        if minus = split_top_level_minus(expr)
          sub_left, sub_right = minus
          combine_minus(resolve_minus_operand(sub_left), resolve_plus_operand(sub_right, strict: true), sub_left, sub_right)
        else
          resolve_plus_operand(expr, strict: true)
        end
      end

      private def combine_minus(a : JSON::Any, b : JSON::Any, a_source : String? = nil,
                                b_source : String? = nil) : JSON::Any
        if (a_epoch = datetime_epoch(a)) && (b_epoch = datetime_epoch(b))
          return timedelta(a_epoch - b_epoch)
        end

        # Same omit-sentinel guard as #combine_plus - a sentinel String
        # would otherwise fall to the strict else branch anyway, but with
        # the operand named "omit" instead of its type. The
        # UNDEFINED_MARKER_SENTINEL joins it for the same reason (issue
        # #531): a method-call-on-None operand is UndefinedMarker, not
        # NoneType, and must fail rather than silently subtract.
        if sentinel_operand?(a) || sentinel_operand?(b)
          raise PlusMinusOperandError.new(
            "unsupported operand type(s) for -: '#{runtime_operand_type_name(a_source, a)}' and '#{runtime_operand_type_name(b_source, b)}'")
        end

        if bigint_arith_operand?(a) || bigint_arith_operand?(b)
          return combine_bigint_arith(a, b, "-")
        end

        if coerced = combine_with_bool_coercion(a, b, '-')
          return coerced
        end

        case {a.raw, b.raw}
        when {Int64, Int64}
          JSON::Any.new(a.as_i64 - b.as_i64)
        when {Float64, Float64}
          JSON::Any.new(a.as_f - b.as_f)
        when {Int64, Float64}
          JSON::Any.new(a.as_i64.to_f64 - b.as_f)
        when {Float64, Int64}
          JSON::Any.new(a.as_f - b.as_i64.to_f64)
        else
          # Real Python/Ansible: `-` only supports numeric (and the
          # datetime/bool cases above) - every other operand class
          # (strings, lists, null, omit) hard-fails the task
          # (`unsupported operand type(s) for -: 'NoneType' and 'str'`).
          # Previously this branch returned JSON null, which the caller
          # rendered as the empty string.
          raise PlusMinusOperandError.new(
            "unsupported operand type(s) for -: '#{python_type_name(a)}' and '#{python_type_name(b)}'")
        end
      end

      private def datetime_epoch(value : JSON::Any) : Int64?
        return nil unless value.raw.is_a?(Hash)
        value[FilterEngine::DATETIME_TAG]?.try(&.as_i64?)
      end

      # Python's real timedelta normalizes days/seconds/microseconds from
      # a raw second count; only `days` and `seconds` are modeled here (no
      # caller needs microseconds), and only for a non-negative delta -
      # every real use of this codebase's own `-` support subtracts an
      # earlier date from a later one.
      SECONDS_PER_DAY = 86_400

      private def timedelta(diff_seconds : Int64) : JSON::Any
        JSON::Any.new({
          FilterEngine::TIMEDELTA_TAG => JSON::Any.new(true),
          "days"                      => JSON::Any.new(diff_seconds // SECONDS_PER_DAY),
          "seconds"                   => JSON::Any.new(diff_seconds % SECONDS_PER_DAY),
        })
      end

      # Finds the matching close paren for a leading "(" and splits
      # *expr* into {inner_without_parens, trailing_suffix} - nil if
      # *expr* doesn't start with "(" at all, or the leading "(" never
      # closes (malformed).
      private def split_leading_paren(expr : String) : {String, String}?
        return nil unless expr.starts_with?('(')

        depth = 0
        quote_state = QuoteScanState.new

        expr.each_char.with_index do |char, i|
          if quote_state.quoted?
            quote_state.feed(char)
          elsif quote_state.enter(char)
          elsif char == '('
            depth += 1
          elsif char == ')'
            depth -= 1
            return {expr[1...i], expr[(i + 1)..]} if depth == 0
          end
        end

        nil
      end

      # The Python class ansible's TypeError names for a number that
      # `| length`/`| count` rejected. Ansible's yaml loader tags every
      # scalar it reads from a yaml document, so a number arriving from a
      # play/role var reports that tagged subclass; a literal written in
      # the expression (or a gathered fact, or a value an earlier filter
      # computed) is a plain Python int/float. Only a chain whose FIRST
      # filter is the length test qualifies: any filter before it replaces
      # the value, so the rejected input is no longer the head's own.
      private def self.len_type_name(py_class : String, expr : String) : String
        segments = FilterEngine.split_chain(expr)
        head = segments[0]?.try(&.strip) || ""
        first_filter = segments[1]?.try(&.strip).try(&.lchop("ansible.builtin."))
        filter_name = first_filter.try(&.split('(').first).try(&.strip.downcase)
        return py_class unless filter_name.in?("length", "count")
        return py_class unless head.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*|\[[^\]]*\])*\z/)
        root = head[/\A[A-Za-z_][A-Za-z0-9_]*/] || ""
        return py_class if root.starts_with?("ansible_")
        py_class == "float" ? "_AnsibleTaggedFloat" : "_AnsibleTaggedInt"
      end

      # Python's own TypeError text for len() on a non-sized value.
      def self.length_filter_failure_cause(raw : String, expr : String) : String
        raw
          .sub(/\Aline \d+: /, "")
          .sub("object of type Nil", "object of type 'NoneType'")
          .sub("object of type 'float'", "object of type '#{self.len_type_name("float", expr)}'")
          .sub("object of type 'int'", "object of type '#{self.len_type_name("int", expr)}'")
          .sub("object of type Float64", "object of type '#{self.len_type_name("float", expr)}'")
          .sub("object of type Int64", "object of type '#{self.len_type_name("int", expr)}'")
          .sub(" has no length", " has no len()")
      end

      # Evaluate expression with a (possibly chained) filter pipeline.
      # Example: myvar | default('value'), or items | sort | join(',')
      #
      # Splits on *every* top-level `|` (not just the first), and resolves
      # the head expression to a real JSON::Any (an array/hash, not a
      # pre-stringified String) so FilterEngine can carry actual structure
      # from one filter to the next - `sort`'s real array output feeding
      # into `join`, not a JSON-encoded string `sort` had no choice but to
      # return before.
      private def evaluate_with_filter(expr : String) : String
        # Engine-first via the raw-value path. `lookup(...)`-headed
        # chains fall back (the engine has no `lookup()` equivalent, so
        # it raises cleanly); a `to_datetime` head falls back the same
        # way. The hand-rolled `FilterEngine` has no `round` filter
        # (passes the value through unchanged); the engine-success path
        # rounds correctly, the fallback keeps the old behavior.
        value = render_via_jinja_value(expr)
        value ? @lookup.format_value(value) : undefined_render(expr)
      rescue ex : KrikriJinja::TemplateError
        if ex.is_a?(Krikri::FilterPluginTemplateError)
          if detail = PluginFailure.executed_filter_detail(ex.raw_message)
            raise PluginFailure.filter_plugin_error(ex, detail)
          end
        end
        raise Krikri.slice_render_error(ex) if Krikri.slice_template_error?(ex)
        if Krikri::PlusMinusOperandError.zero_division_message?(ex.raw_message)
          raise Krikri::PlusMinusOperandError.new(ex.raw_message)
        end
        # A bound method from attr (issue #2806) or a bare `undef` function
        # (issue #2815) is real's own failure, not an engine-capability gap:
        # putting the object into variable storage raises "Type '<type>' is
        # unsupported for variable storage." with its repr as the innermost
        # record. The hand-rolled chain knows neither object, so the fallback
        # below reported "No filter named 'attr'." (or "'undef' is
        # undefined") instead.
        if ex.is_a?(Krikri::VariableStorageError) && VarSubstitutor.strict_span_active?
          raise UndefinedVariableError.storage_refusal(ex)
        end
        # A lookup plugin that RAN and failed reaches here re-wrapped by the
        # engine as a runtime TemplateError ("line 0: The lookup plugin
        # 'file' failed: ..."). It is real ansible's hard task failure, so
        # it must NOT fall back to the hand-rolled chain: that path resolves
        # a filter ARGUMENT by name (see #evaluate_with_filter_fallback),
        # so the failing lookup silently became nil and the chain answered
        # a different branch - verified with
        # `{{ true | ternary(lookup('file', <missing>), 'B') }}`: real
        # fails on the lookup, the fallback printed "B" (issue #2240).
        if detail = Krikri::LookupPluginError.executed_detail(ex.message)
          raise Krikri::LookupPluginError.from_engine_error(detail)
        end
        # A consumed MISS the engine raised while a filter ran (groupby's
        # missing group key, issue #2730) is real ansible's own failure, not
        # a capability gap: the hand-rolled chain below does not implement
        # groupby at all, so it came back as "No filter named 'groupby'."
        # instead of the missing-attribute message. The strict probe decides
        # and supplies the wording; only an undefined-consumption worded
        # failure re-raises, so a filter's own empty-sequence/aggregate hint
        # ("No first item, ...") keeps the fallback's filter-plugin failure.
        if ex.kind == KrikriJinja::ErrorKind::Undefined && !Krikri.probe_has_side_effecting_call?(expr, @vars)
          if failure = Krikri.strict_undefined_probe_failure(expr, @vars, decode: @decode)
            if failure.message.includes?("has no attribute") || failure.message.includes?("has no element") ||
               failure.message.matches?(/\A'[^']+' is undefined\z/)
              raise UndefinedVariableError.new(failure.message, failure.blamed_name)
            end
          end
        end
        # A read of an UNDEFINED value (the engine's own
        # ErrorKind::Undefined) is real ansible's hard task failure, not an
        # engine-capability gap. The hand-rolled fallback knows none of the
        # filters only this engine implements, so letting it retry a
        # consumed miss surfaced "No filter named 'attr'." instead of
        # getattr's message - the same masking #evaluate_mult_div already
        # guards against (issue #2768: `{{ 5 | attr('zz') }}` reported the
        # unknown filter where real fails "object of type 'int' has no
        # attribute 'zz'"). The engine already carries the wording (the
        # undefined's own hint), so it only needs the shared rewordings a
        # nested templated value and jinja's attribute-miss spelling use;
        # a chain whose consumer TOLERATES the miss never reaches
        # this rescue, because the filter consumes it and the render
        # succeeds.
        if ex.kind == KrikriJinja::ErrorKind::Undefined
          cause = ex.raw_message
          # A filter that tried to CONVERT a false else-less inline
          # conditional fails while reading it: real ansible's filter
          # dispatcher wraps that as the filter plugin's own failure (the
          # raw base Undefined is not an ansible marker, so it is not
          # routed like an unresolved name) - name the filter that
          # consumed it (issue #2916).
          if failure = no_else_undefined_filter_failure(expr, ex)
            raise failure
          end
          # `first`/`last` on an empty sequence is an empty-sequence failure,
          # not an undefined READ: real words it "No first item, sequence was
          # empty." through the filter (and the conditional/loop wrappers
          # keep that class), so it must keep the fallback's own handling.
          unless cause.includes?("sequence was empty")
            if failure = Krikri.chain_failure_failure(cause, @vars)
              raise UndefinedVariableError.new(failure.message, failure.blamed_name, failure.attribute_miss?)
            end
            msg = Krikri.jinja_attribute_miss_wording(ex)
            raise UndefinedVariableError.new(msg, Krikri.undefined_message_blamed_name(cause))
          end
        end
        # A filter's OWN runtime TypeError (Python's len(None) ->
        # "object of type ... has no length") is the CORRECT semantic
        # failure, not a the engine capability gap - falling back to the
        # hand-rolled chain there re-resolves the head leniently (a
        # first_found errors='ignore' no-match renders as "") and
        # silently answers 0, skipping a task real ansible fails
        # (lotusnoir.apps_consul_exporter). Only that
        # TypeError class re-raises here (wrapped in Ansible's filter-
        # plugin wording, NoneType spelled Python's way); every other
        # engine failure keeps the existing hand-rolled fallback.
        if (raw = ex.raw_message) && raw.includes?("has no len()")
          # Python's own TypeError text for len() on a non-sized value.
          # Ansible's yaml loader tags every scalar it reads from a yaml
          # document, so a number that reached the filter from a play/role
          # var reports its tagged subclass where a literal (or a value an
          # earlier filter computed) is a plain Python int/float -
          # live-verified against 2.21.6: `when: my_float | length` on a
          # play var says '_AnsibleTaggedFloat' while `when: 2.5 | length`
          # says 'float'.
          cause = ExpressionEvaluator.length_filter_failure_cause(raw, expr)
          raise Krikri::FilterPluginError.new(
            PluginFailure.message("filter", "ansible.builtin.length", cause), cause)
        end
        # indent's own TypeError (real Python's `s += prefix` on a
        # non-string: "unsupported operand type(s) for +=: 'NoneType' and
        # 'str'") is likewise the CORRECT semantic failure, not an engine
        # capability gap - the hand-rolled chain has no `indent` at all, so
        # falling back there misreported the whole failure as "No filter
        # named 'indent'." instead of real 2.19.11's filter-plugin wrapper
        # naming the INPUT's type (NoneType/int/float/bool/list/dict, issue
        # #115). The engine prefixes its message with "line N:" and the
        # "for +=:" wording is unique to indent (the engine's arithmetic
        # operand errors say "+"/"-" etc. without "type(s)"), so the match
        # is unambiguous.
        if msg = ex.message
          cause = msg.sub(/\Aline \d+: /, "")
          if wording = Krikri.bare_attribute_error_wording(cause)
            raise UndefinedVariableError.new(wording)
          end
          if wrapped = Krikri.filter_plugin_type_error_message(cause)
            raise Krikri::FilterPluginError.new(wrapped, cause)
          end
          # A filter that RAN and raised already carries real's plugin
          # wrapper. When the hand-rolled chain does not implement that
          # filter (batch, among others), retrying would report a
          # different failure ("No filter named 'batch'." even though the
          # filter ran) - so the wrapper must escape unchanged. A name the
          # chain DOES implement keeps the fallback, whose own dispatch
          # carries the failure's extra cause record (the default filter's
          # rejected boolean argument).
          if m = cause.match(/\AThe filter plugin '([^']+)' failed: /m)
            name = m[1].sub(/\Aansible\.builtin\./, "")
            detail = cause.sub(/\AThe filter plugin '[^']+' failed: /m, "")
            # to_json IS implemented by the hand-rolled chain, but its
            # serializer can never accept a bound method (issue #2806), so
            # retrying only reports "No filter named 'attr'." - the plugin
            # wrapper is real's whole failure and must escape unchanged.
            if name == "to_json" &&
               (detail.starts_with?("Object of type 'method' is not JSON serializable") ||
               detail.starts_with?("Object of type 'Undefined' is not JSON serializable"))
              raise Krikri::FilterPluginError.new(cause, detail)
            end
            if detail.starts_with?("('cannot represent an object',")
              raise Krikri::FilterPluginError.new(cause, detail)
            end
            # A filter that ITERATES its operand raises Python's TypeError
            # for a non-iterable one, and real reports that as the filter
            # plugin's own failure (2.21.6: `{{ none | unique }}` fails
            # "The filter plugin 'ansible.builtin.unique' failed:
            # 'NoneType' object is not iterable"). The hand-rolled chain
            # implements list/unique LENIENTLY - it reduces the operand to
            # an empty sequence - so retrying there rendered `[]` where real
            # fails the task (issue #2892).
            if detail.matches?(/\A'[A-Za-z0-9_]+' object is not iterable\z/)
              raise Krikri::FilterPluginError.new(cause, detail)
            end
            unless FilterEngine::KNOWN_FILTER_NAMES.includes?(name)
              raise Krikri::FilterPluginError.new(cause, detail)
            end
          end
        end
        begin
          evaluate_with_filter_fallback(expr)
        rescue error : KrikriJinja::TemplateError
          # A chain link the hand-rolled engine delegates straight back to
          # the engine (dict2items/items2dict) re-raises the plugin wrapper
          # from there. Real reports a filter that RAN and failed through
          # its plugin-failure chain, not the generic template-error wording
          # ("Action failed: line 0: ..."), so convert it here the same way
          # the escape above does (issue #2731).
          if detail = PluginFailure.executed_filter_detail(error.message)
            raise PluginFailure.filter_plugin_error(error, detail)
          end
          raise error
        end
      rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
        raise ex
      rescue ex : Krikri::LookupPluginError | Krikri::PythonLookupRunner::LookupError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError
        # A lookup plugin that RAN and failed is real ansible's own hard
        # task failure, never a reason to re-evaluate the chain on the
        # hand-rolled fallback: that path resolves a filter ARGUMENT by
        # name (resolve_base_expression treats `lookup('file', ...)` as a
        # bare variable reference), so the failing lookup silently became
        # `nil` and the chain answered a DIFFERENT branch - live-verified
        # with `{{ true | ternary(lookup('file', <missing>), 'B') }}`:
        # real fails on the lookup, this path printed "B" (issue #2240).
        raise ex
      end

      # How an expression whose chain result is UNDEFINED renders as text.
      # Jinja's base Undefined (a false else-less inline conditional)
      # stringifies to "", while the marker ansible creates for an
      # unresolved name keeps this evaluator's historical "undefined"
      # sentinel (issue #2916). The second evaluation runs only for the
      # nil result, and never for an expression that would repeat a
      # side-effecting lookup.
      private def undefined_render(expr : String) : String
        return "undefined" if Krikri.probe_has_side_effecting_call?(expr, @vars)
        return "" if NoElseUndefined.marker?(jinja_renderer.evaluate_undefined!(expr))
        "undefined"
      rescue KrikriJinja::TemplateError | Krikri::FilterPluginError | Krikri::TestPluginError
        "undefined"
      end

      # The filter that consumed a false else-less inline conditional, as
      # real's "<filter plugin> failed: <no-else reason>" wrapper. The chain
      # is replayed one link at a time to find the first filter that fails
      # READING that value - only ever in this error path, and only when
      # the head really is the value.
      private def no_else_undefined_filter_failure(expr : String, error : KrikriJinja::TemplateError) : Krikri::FilterPluginError?
        return nil if Krikri.probe_has_side_effecting_call?(expr, @vars)
        segments = FilterEngine.split_chain(expr)
        return nil if segments.size < 2
        head = segments[0]
        head_value = begin
          VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_undefined!(head)
        rescue KrikriJinja::TemplateError | Krikri::FilterPluginError | Krikri::TestPluginError
          nil
        end
        return nil unless NoElseUndefined.marker?(head_value)
        hint = NoElseUndefined.hint?(error.raw_message) ? error.raw_message : NoElseUndefined.hint(error.line > 0 ? error.line : 1)
        segments[1..].each_with_index do |segment, index|
          chain = ([head] + segments[1..(index + 1)]).join(" | ")
          begin
            VariableSubstitutor::JinjaRenderer.new(@vars).evaluate_value_typed!(chain)
          rescue e : KrikriJinja::TemplateError
            next unless e.kind == KrikriJinja::ErrorKind::Undefined && NoElseUndefined.read_message?(e.raw_message)
            name = segment.split('(').first.strip
            fqcn = name.includes?('.') ? name : "ansible.builtin.#{name}"
            return Krikri::FilterPluginError.new(PluginFailure.message("filter", fqcn, hint), hint)
          end
        end
        nil
      end

      private def evaluate_with_filter_fallback(expr : String) : String
        VarSubstitutor.with_deferred_leaf_scope(expr) do
          evaluate_with_filter_fallback_body(expr)
        end
      end

      private def evaluate_with_filter_fallback_body(expr : String) : String
        segments = FilterEngine.split_chain(expr)
        var_expr = segments[0]

        value = filter_chain_head_value(var_expr)

        # The `| default(...)`-guarded counterpart of the bare-call raise
        # (see evaluate_bare_lookup_call): the head lookup's `default=
        # undef()` provenance only fails a strict consumer when the chain
        # that follows it does not tolerate an undefined input - a
        # leading default()/d() (or an is-defined test) consumes the
        # sentinel exactly like ansible's undefined marker and renders
        # the fallback instead, so the sentinel keeps flowing there.
        # A query()/q() head is NOT the sentinel: it is a defined list
        # holding the undefined element (issue #3463), so this raise must
        # not fire for it - `| length` answers 1 on that list in ansible
        # while `| default(...)` still fails there, because the element
        # is rendered. #filter_chain_query_head marks that case by
        # returning a list whose sole element is the sentinel string;
        # clear the provenance here and let the filter application
        # below surface the element's own failure for the rendering
        # filters, while sizing filters answer on the list.
        if @lookup_undef_default
          query_head = value.raw.is_a?(Array) && value.as_a.size == 1 &&
                       value.as_a[0].raw == "undefined" &&
                       var_expr.strip.matches?(/\A(?:query|q)\s*\(/)
          if query_head
            @lookup_undef_default = nil
          else
            first_filter = segments[1]?.try(&.strip)
            filter_name = first_filter.try(&.split('(').first).try(&.strip.downcase)
            tolerant = !first_filter.nil? &&
                       (filter_name.in?("default", "d", "type_debug") ||
                        first_filter.matches?(/\Ais\s+(not\s+)?defined\b/))
            enforce_strict_lookup_undefined(tolerant)
          end
        end
        if @lookup_undefined_term
          first_filter = segments[1]?.try(&.strip)
          filter_name = first_filter.try(&.split('(').first).try(&.strip.downcase)
          tolerant = !first_filter.nil? &&
                     (filter_name.in?("default", "d", "type_debug") ||
                      first_filter.matches?(/\Ais\s+(not\s+)?defined\b/))
          enforce_strict_lookup_undefined(tolerant)
        end

        root = VarSubstitutor.expression_root(var_expr)
        result = segments[1..].reduce(value) { |acc, filter_expr| @filter.apply(acc, filter_expr, root) }
        @lookup.format_value(result)
      end

      # Resolves a filter chain's head expression to a real JSON::Any
      # (an array/hash, not a pre-stringified String) so FilterEngine can
      # carry actual structure from one filter to the next - `sort`'s
      # real array output feeding into `join`, not a JSON-encoded string
      # `sort` had no choice but to return before. Split out of
      # #evaluate_with_filter_fallback purely to keep that method's own
      # branch count under ameba's cyclomatic-complexity threshold.
      private def filter_chain_head_value(var_expr : String) : JSON::Any
        filter_chain_special_head(var_expr) || filter_chain_literal_head(var_expr) ||
          filter_chain_var_head(var_expr)
      end

      # The non-plain-variable head shapes: a parenthesized
      # sub-expression, a `range(...)`/`lookup(...)` call, a quoted
      # string or numeric literal, or any `[`-bearing expression
      # (slicing/indexing). nil when none match - the caller falls back
      # to a plain variable lookup.
      private def filter_chain_special_head(var_expr : String) : JSON::Any?
        filter_chain_paren_head(var_expr) || filter_chain_range_head(var_expr) ||
          filter_chain_dict_head(var_expr) ||
          filter_chain_lookup_head(var_expr) || filter_chain_query_head(var_expr)
      end

      # `query('env', 'X', default=undef()) | ...` - the filter-chain
      # counterpart of the bare query()/q() call. In ansible the head
      # is a defined LIST holding the undefined element: `| length`
      # answers 1 and `| default(...)` does NOT catch it - it fails
      # with the env plugin's hint (live-verified vs 2.21.6, issue
      # #3463). #evaluate_query collapses a pure "undefined" result
      # to "[]" (its bare-call contract), so reconstruct the real
      # one-element list here and leave the provenance in
      # @lookup_undef_default for #evaluate_with_filter_fallback_body,
      # which keys its strict raise on the head being an undefined
      # sentinel - a query head is not one, so that body clears the
      # provenance without raising and the element fails only when a
      # filter actually renders it (see its comment there).
      private def filter_chain_query_head(var_expr : String) : JSON::Any?
        stripped = var_expr.strip
        query_args = if bare_call?(stripped, "query(")
                       stripped[6..-2]
                     elsif bare_call?(stripped, "q(")
                       stripped[2..-2]
                     end
        return nil unless query_args

        rendered = evaluate_query(query_args)
        return parse_rendered(rendered) unless rendered == "[]" && @lookup_undef_default

        JSON::Any.new([JSON::Any.new("undefined")])
      end

      # A parenthesized sub-expression as the chain's head -
      # a sysctl merge nests filter chains
      # this way: `((sysctl_config | combine(...)) |
      # combine(...)) | combine(...)`. Recursing (stripping the
      # outer pair) resolves each layer instead of treating the
      # whole parenthesized text as a literal variable name -
      # which always failed the lookup and silently collapsed
      # the entire with_dict: source to nothing.
      private def filter_chain_paren_head(var_expr : String) : JSON::Any?
        return nil unless var_expr.starts_with?('(') && var_expr.ends_with?(')')

        evaluate_paren_operand(var_expr[1..-2])
      end

      # Keeps Python's bool/None types across a parenthesized operand instead of
      # stringifying the inner expression and re-parsing its text: evaluate()
      # renders a bool as "True"/"False" and None as "None", which JSON cannot
      # represent, so `((true) | length)` became length of the 4-char string
      # "True" instead of ansible's "object of type 'bool' has no len()".
      # Engine-first returns the native JSON type; only a declined inner
      # expression falls back to the old text round-trip.
      private def evaluate_paren_operand(inner : String) : JSON::Any
        stripped = inner.strip
        unless side_effecting_call?(stripped)
          begin
            if value = render_via_jinja_value(stripped)
              return value
            end
          rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError
            raise ex
          rescue KrikriJinja::TemplateError
          end
        end
        parse_rendered(evaluate(stripped))
      end

      # `range(1, 11) | list` / `range(1, 11) | ...` - same
      # function-call syntax as the no-filter case in
      # evaluate_expr, just reached via a different path since
      # top_level_pipe? routes anything with a `|` here first.
      private def filter_chain_range_head(var_expr : String) : JSON::Any?
        return nil unless var_expr.starts_with?("range(") && var_expr.ends_with?(')')

        evaluate_range(var_expr[6..-2])
      end

      # `dict(...) | filter` - the filter-chain counterpart of the bare
      # dict() call. Resolves through evaluate_dict_call so malformed
      # arguments surface Python's own dict() errors instead of falling
      # through to the plain variable lookup on the call text.
      private def filter_chain_dict_head(var_expr : String) : JSON::Any?
        return nil unless var_expr.starts_with?("dict(") && var_expr.ends_with?(')')

        evaluate_dict_call(var_expr[5..-2])
      end

      # `lookup('env', 'VAULT_VERSION') | default('2.0.3',
      # true)` - same function-call syntax as evaluate_expr's
      # own bare (no-filter) `lookup(` case, just reached via
      # a different path since top_level_pipe? routes
      # anything with a `|` here first. split_chain already
      # isolated var_expr to exactly this call (depth-aware,
      # so the filter chain's own trailing `)` from
      # default(...) was never part of it) - the actual bug
      # this sits alongside was evaluate_expr's own top-level
      # `starts_with("lookup(") && ends_with(')')` check
      # wrongly matching the *whole* "lookup(...) |
      # default(...)" text (any trailing filter call ending
      # in its own `)` satisfies ends_with(')') too),
      # swallowing the entire expression into evaluate_lookup
      # with a garbled, unbalanced argument string before
      # top_level_pipe? ever got a chance to run - fixed via
      # #bare_call?, which confirms the matching close paren
      # for `lookup(`'s own open paren is the expression's
      # actual last character, not just checking whether the
      # tail of the string happens to be some `)`.
      #
      # A bare trailing method call chained directly onto the
      # lookup with no `|` in between (`lookup("file", "{{ a }}/
      # {{ b }}").splitlines() | select(...) | list`) also satisfies ends_with(')') - its own
      # closing paren, not lookup(...)'s - so var_expr[7..-2]
      # sliced a garbled, unbalanced argument string ("...".
      # splitlines(" minus its last char). Locate lookup(...)'s
      # OWN matching close paren depth-aware instead of assuming
      # it is the expression's last character, then dispatch
      # anything after it (".splitlines()") as a method-call
      # suffix on the lookup's result via VariableLookup, the
      # same dispatcher a plain variable's own dotted method
      # chain already goes through (variable_lookup.cr's
      # `string_method_call`/`apply_method_suffix`).
      private def filter_chain_lookup_head(var_expr : String) : JSON::Any?
        return nil unless var_expr.starts_with?("lookup(") && var_expr.ends_with?(')')
        return nil unless close_idx = matching_close_paren_index(var_expr, 6)

        lookup_rendered = evaluate_lookup(var_expr[7...close_idx])
        result = lookup_result_value(lookup_rendered)
        suffix = var_expr[(close_idx + 1)..]
        result = @lookup.apply_method_suffix(result, suffix) || result unless suffix.empty?
        result
      end

      # Literal / bracket-bearing heads (`'foo' | upper`, `5.7 | int`,
      # `list[0:2] | ...`) - split out of #filter_chain_special_head
      # purely to keep that method's own branch count under ameba's
      # cyclomatic-complexity threshold.
      private def filter_chain_literal_head(var_expr : String) : JSON::Any?
        if literal = quoted_string_literal(var_expr)
          # A quoted string literal as the chain's head
          # (`{{ 'foo' | upper }}`, `{{ mysql_log_error | dirname
          # }}`'s own sibling pattern with a literal instead of a
          # variable) - previously fell to the plain-lookup else
          # branch below, treating the literal text (quotes
          # included) as a variable NAME to resolve, always
          # undefined.
          return literal
        end
        if literal = numeric_literal(var_expr)
          # A bare numeric literal as the chain's head (`{{ 5.7 |
          # int }}`, `{{ 256.0 | int }}`) - same gap as the
          # quoted-string-literal case just above, one level
          # deeper: a *literal* head with no parens reaches no
          # numeric check here and would fall to the plain-lookup
          # else branch, always undefined.
          return literal
        end
        if literal = bool_literal(var_expr)
          # A bare boolean literal as the chain's head (`{{ true |
          # human_to_bytes }}`, issue #2765): without this the head falls
          # to the plain-lookup else branch, treating "true" as a variable
          # NAME (always undefined -> JSON null), so every filter saw None
          # where real's Jinja2 literal is a Python bool - human_to_bytes
          # reported "can't interpret following string: None" instead of
          # "...: True", and split blamed a 'NoneType' instead of a 'bool'.
          return literal
        end
        if var_expr.starts_with?('{') && var_expr.ends_with?('}')
          # A literal dict head (`{{ {'a': 1} | combine(...) }}`). Without
          # this the head fell to the plain variable lookup below, always
          # resolving to null - so a chain whose engine evaluation failed
          # ran on a null base and `combine` returned its only remaining
          # argument instead of merging (and reporting the merge's own
          # validation failure, issue #2732).
          rendered = evaluate_dict_literal(var_expr)
          return parse_rendered(rendered)
        end
        if var_expr.includes?("[")
          # Array slicing (`list[0:2]`) and plain indexing
          # (`list[0]`) aren't resolved to JSON::Any directly here
          # (ArraySlicer/VariableLookup#indexed both still only
          # return pre-formatted Strings) - fall back to the
          # existing String-returning path and re-parse it, rather
          # than duplicating that logic. "undefined" isn't valid
          # JSON, so it maps to a real JSON null.
          rendered = evaluate(var_expr)
          return parse_rendered(rendered)
        end

        nil
      end

      private def filter_chain_var_head(var_expr : String) : JSON::Any
        resolved = @lookup.resolve(var_expr)

        # Ansible's recursive re-templating: a variable
        # whose own raw value is itself unrendered Jinja (a
        # role default defined in terms of another default,
        # e.g. a vault role's own
        # `vault_tls_gossip: "{{ lookup('env',
        # 'VAULT_TLS_GOSSIP') | default(false, true) }}"`) must
        # be rendered before a filter chain sees it - otherwise
        # `vault_tls_gossip | bool` saw the raw, non-empty
        # template text itself (truthy) rather than the real
        # (false) rendered value. Same class of bug as
        # ConditionalEvaluator's identical fix for a bare `when:
        # vault_tls_gossip` condition - this is the filter-chain
        # counterpart, since `{{ vault_tls_gossip }}` alone (no
        # filter) already got a re-render pass elsewhere but a
        # filter chain's own head resolution here didn't.
        if value = retemplated_lookup_value(resolved, var_expr)
          return value
        end

        resolved || JSON::Any.new(nil)
      end
    end
  end
end
