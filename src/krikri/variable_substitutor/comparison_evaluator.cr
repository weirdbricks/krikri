require "json"
require "../unsafe_values"
require "../bigint_json"
require "../plugin_failure"
require "../engine_plugin_argument_error"
require "./jinja_renderer"
require "./quote_scan_state"

module Krikri
  module VariableSubstitutor
    # Raised when an ordering comparison (`<`, `<=`, `>`, `>=`) gets
    # operands Jinja2/Python cannot compare - a container against
    # anything, nil/None against anything, any string against a number,
    # a boolean against a string. Python only ever orders int/float/bool
    # mutually and str mutually, so ansible-playbook fails the task on
    # `'10' >= 1` with "'>=' not supported between instances of
    # '_AnsibleTaggedStr' and 'int'" (live-verified, issue #219; a yaml
    # string carries a datatag, hence the name). A string coming from a
    # gathered fact (`ansible_*`, `ansible_facts`) is untagged and named
    # plain 'str' there instead (issue #344). This evaluator
    # historically stringified both operands and compared the texts,
    # silently answering where Ansible fails (found by
    # bin/differential_fuzz against the krikri-jinja engine, which already
    # raises exactly what Jinja2 3.1.6 raises).
    #
    # Carries the failing `{{ }}` span like every other template-origin
    # failure (TemplatedOriginSpan), so the args-finalization chain can
    # point its innermost Origin at the value token ansible points at.
    class ComparisonTypeError < Exception
      include TemplatedOriginSpan
    end

    # ComparisonEvaluator - Handles boolean comparison expressions
    # Supports: ==, !=, <, >, <=, >=
    class ComparisonEvaluator
      @vars : Hash(String, JSON::Any)

      def initialize(@vars : Hash(String, JSON::Any))
      end

      # Audit pass (2026-08-11, following the ansible-vault/prometheus/
      # grafana rounds finding 5 independent copies of this exact bug):
      # re-renders *value* if it's still a String containing `{{` -
      # Ansible's recursive re-templating applied to whatever a plain-
      # lookup fallback already resolved. Now a thin delegate to the ONE
      # shared implementation (VariableSubstitutor::Rerender) - the
      # multi-span and block-tag fixes this copy used to re-discover
      # independently land there once for every caller.
      private def rerender_if_templated(value : JSON::Any, source_expr : String? = nil) : JSON::Any
        Rerender.if_templated(@vars, value, source_expr) || value
      end

      private def render_raw_template_string(raw : String, source_expr : String? = nil) : String
        Rerender.render_raw(@vars, raw, source_expr)
      end

      # Evaluate a comparison expression
      # Example: ssl_check.rc == 0, count > 5
      #
      # Operands are resolved STRUCTURED (JSON::Any, not pre-stringified)
      # so the ordering comparisons below can see real operand classes:
      # the old String-typed operands collapsed a container operand to its
      # JSON text and then silently string-compared it (`dict <= 6.6`
      # answered "False" where Jinja2 raises TypeError), and a
      # missing/None operand collapsed to a string too (`missing_var <
      # '17'` answered "True" where Jinja2 raises on the comparison
      # against Undefined/None).
      def evaluate(expr : String) : String
        # Try operators in order (longest first to avoid false matches)
        operators = ["==", "!=", "<=", ">=", ">", "<"]

        operators.each do |op|
          # Quote-aware split: an operator inside a quoted operand
          # (`msg != "x == y"`) must not be treated as the comparison -
          # the old `expr.includes?(op)` + `split(op, 2)` split inside
          # the quotes and compared garbage.
          if parts = split_outside_quotes(expr, op)
            left_text = parts[0].strip
            right_text = parts[1].strip

            # Jinja2's grammar allows `not` only as a unary prefix
            # over a whole comparison (`not a == b`), never as the RIGHT
            # operand of one (`a == not b` is a syntax error). The
            # heuristic operand resolver below treated such an operand as
            # an (always-undefined) variable name and silently compared
            # garbage; raise instead. Only the right side is guarded: a
            # LEFT operand starting with `not` is the legitimate prefix-
            # negation spelling this split-on-operator-first evaluator
            # sees for `not x == y` (real parse: `not (x == y)`).
            guard_boolean_keyword_operand(right_text)

            left = evaluate_simple_value_typed(left_text)
            right = evaluate_simple_value_typed(right_text)

            result = case op
                     when "=="
                       values_equal?(left, right)
                     when "!="
                       !values_equal?(left, right)
                     else
                       cmp = compare_values(left, right, op, left_text, right_text)
                       ordered_result(cmp, op)
                     end

            return result.to_s
          end
        end

        "false"
      end

      # A comparison operand whose (unquoted) text starts with a boolean
      # keyword is a real-Jinja syntax error, not a value - raise instead
      # of silently resolving it as an always-undefined variable name.
      private def guard_boolean_keyword_operand(text : String) : Nil
        stripped = text.strip
        return if stripped.empty? || stripped.starts_with?('\'') || stripped.starts_with?('"')
        keyword = stripped.match(/\A(not|and|or|is)\b/).try(&.[1])
        return unless keyword
        raise ComparisonTypeError.new("unexpected token '#{keyword}' after expression")
      end

      # Splits *expr* on the first occurrence of *op* outside single/
      # double quotes, or nil if there is none. Quote state comes from the
      # shared QuoteScanState: a backslash inside a literal escapes the
      # next character, so `'a\'b' < 3` is a real comparison whose operator
      # is outside the literal (real ansible-core 2.21.6 fails it with
      # "'<' not supported between instances of 'str' and 'int'"; the old
      # toggle skipped the operator and answered false).
      private def split_outside_quotes(expr : String, op : String) : {String, String}?
        bytes = expr.bytes
        op_bytes = op.bytes
        quote_state = QuoteScanState.new
        byte_pos = 0
        expr.each_char do |char|
          if quote_state.quoted?
            quote_state.feed(char)
          elsif char == '\'' || char == '"'
            quote_state.enter(char)
          elsif byte_pos + op_bytes.size <= bytes.size &&
                op_bytes.each_with_index.all? { |op_byte, j| bytes[byte_pos + j] == op_byte }
            return {expr.byte_slice(0, byte_pos), expr.byte_slice(byte_pos + op_bytes.size)}
          end
          byte_pos += char.bytesize
        end
        nil
      end

      # Structured (JSON::Any) resolution of a single comparison operand -
      # the same resolution order the legacy String-typed version used
      # (quoted literal, boolean literal, numeric literal, filter-chain/
      # paren/`~`/bracket delegation to a fresh ExpressionEvaluator,
      # dotted-path walk, bare-name lookup with re-templating), but
      # PRESERVING the operand's real type instead of collapsing
      # containers to their JSON text and numbers to strings, so
      # #compare_values can raise exactly where Jinja2/Python raises
      # on incomparable operand classes.
      #
      # A missing dotted path or bare name resolves to JSON null - which
      # for an ORDERING comparison then raises like Jinja2 raises on
      # both a None operand and an Undefined one (a defined-null `None <
      # 3` and a missing var are indistinguishable at this layer, and
      # real Python raises TypeError on both).
      private def evaluate_simple_value_typed(expr : String) : JSON::Any
        expr = expr.strip

        # Handle quoted strings
        if (expr.starts_with?('"') && expr.ends_with?('"')) ||
           (expr.starts_with?('\'') && expr.ends_with?('\''))
          return JSON::Any.new(expr[1..-2])
        end

        # Handle booleans
        if expr == "true" || expr == "True"
          return JSON::Any.new(true)
        elsif expr == "false" || expr == "False"
          return JSON::Any.new(false)
        end

        # Handle numbers - including FLOAT literals, which the legacy
        # String-typed resolver never recognized: "6.6" contains a ".", so
        # it fell into the dotted-lookup branch below, looked up a variable
        # literally named "6" and compared against the "undefined" sentinel
        # text (`dict <= 6.6` answered "False" for the wrong reason; a real
        # `count > 1.5` comparison answered against undefined too).
        if int_val = expr.to_i64?
          return JSON::Any.new(int_val)
        end
        if float_val = expr.to_f64?
          return JSON::Any.new(float_val)
        end

        # A filter chain or parenthesized sub-expression used as a
        # comparison operand (`mylist | length > 0`, `result.stdout |
        # trim == "ok"`, `(expiry.stdout | trim) == '7'` - dev-sec
        # os_hardening's own password-ageing verification, inside a {{ }}
        # rather than a bare when:/assert:) - `evaluate` above checks for
        # a comparison operator before ever checking `|`/`(`, so an
        # expression combining both always routed here with the operand
        # text still attached, which then failed as an ordinary (and
        # undefined) variable lookup. Delegates to a fresh
        # ExpressionEvaluator - the operand text here never contains a
        # comparison operator itself (evaluate already split those off),
        # so this can't recurse back into ComparisonEvaluator. The same
        # delegation ConditionalEvaluator uses for bare when:/assert:
        # conditions, needed here too since {{ }}-wrapped comparisons
        # reach this separate evaluator instead.
        # `~` (Jinja2 string concat) alongside the filter/paren cases
        # already delegated here - a comparison operand built with it
        # (`installed.stdout != vault_version~('+ent' if vault_enterprise)`
        # - ansible-community.ansible-vault's own version-check) has no
        # `|` and doesn't start with `(`, so it fell through everywhere
        # below to a plain variable lookup on the whole literal operand
        # text, always undefined/never equal.
        # `[` - a bracket-indexed comparison operand (`checksums[some_
        # var]`, prometheus.prometheus._common's own checksum-
        # verification assert) - this class has its own completely
        # separate operand-resolution logic (lookup_simple_variable/
        # lookup_nested_variable below), which had no concept of `[...]`
        # indexing at all: an expr like `checksums[basename]` has no
        # `.`, so it fell all the way through to lookup_simple_variable,
        # which looked for a variable LITERALLY NAMED
        # "checksums[basename]" (via `@vars.has_key?`) - never present,
        # so the comparison silently treated a real value as nil/
        # undefined. Delegates to the SAME ExpressionEvaluator already
        # used for `|`/`(`/`~` above rather than duplicating VariableLookup#
        # resolve_indexed's bracket-parsing (and its own re-templating
        # guard for a still-templated index-key variable) a fourth time.
        # Real bug found live-verifying prometheus.prometheus.
        # node_exporter: every download's checksum verification failed
        # this way even after VariableLookup's own copy of the bug (a
        # bare `{{ }}` `dict[var]` lookup) was fixed - this is a
        # THIRD independent evaluator with its own copy of the same
        # root cause, exactly the "found and fixed independently,
        # repeatedly" pattern this codebase's own AGENTS.md warns about.
        if expr.includes?("|") || expr.starts_with?('(') || expr.includes?("~") || expr.includes?("[")
          # Real ansible templates an expression once; evaluating the operand
          # both hand-rolled and structurally would run a side-effecting
          # lookup twice, so the structured engine result is the only pass.
          if Krikri.probe_has_side_effecting_call?(expr, @vars)
            return evaluate_structured_operand(expr) || JSON::Any.new(nil)
          end
          rendered = ExpressionEvaluator.new(@vars).evaluate(expr)
          parsed = Krikri.parse_json_or_python_literal(rendered)
          # A delegated sub-expression that bottomed out at an undefined
          # reference renders the "undefined" SENTINEL text here - as a
          # comparison operand that must be a real miss (JSON null), not a
          # string that then silently string-compares
          # (`(int_neg[0] <= 'hello world')` answered "False" where real
          # Jinja2 raises on the comparison against Undefined).
          return JSON::Any.new(nil) if parsed.raw == "undefined"
          # Render-then-parse cannot tell a numeric-looking STRING result
          # from a real number ("7" off `expiry_warndays.stdout | trim`
          # re-parses as Int64 7, where real Jinja keeps a string-
          # producing filter's result a str) - recover the real type from
          # the structured (the Jinja engine) path when it can resolve the same
          # chain and says String, keeping the re-typed value otherwise.
          # An engine failure here is real ansible's failure (a filter/test
          # plugin that ran and raised, a lookup failure, a template cycle)
          # and must propagate: the hand-rolled value that got us here is
          # only a fallback and may itself have coerced a bad type into a
          # number (`((true) | length)` answered 4 where real fails on
          # len(bool), and swallowing this probe's error turned the enclosing
          # comparison into a silent False).
          if parsed.raw.is_a?(Int64) || parsed.raw.is_a?(Float64)
            structured = evaluate_structured_operand(expr)
            parsed = structured if structured && structured.raw.is_a?(String)
          end
          return parsed
        end

        # Handle nested variable access (e.g., result.rc)
        if expr.includes?(".")
          return resolve_json(expr) || JSON::Any.new(nil)
        end

        # Simple variable lookup
        lookup_simple_variable_typed(expr)
      end

      private def evaluate_structured_operand(expr : String) : JSON::Any?
        ExpressionEvaluator.new(@vars).evaluate_structured(expr)
      rescue ex : Krikri::FilterPluginError | Krikri::TestPluginError | Krikri::LookupPluginError | Krikri::PythonLookupRunner::LookupError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError
        raise ex
      rescue ex : KrikriJinja::TemplateError
        Rerender.re_raise_recursion(ex)
        if failure = structured_engine_failure(ex, expr)
          raise failure
        end
        raise ex
      end

      private def structured_engine_failure(ex : KrikriJinja::TemplateError, expr : String) : Exception?
        if wrapped = Krikri::EnginePluginArgumentError.from_template_error(ex, expr)
          return wrapped
        end
        if raw = ex.raw_message
          if raw.includes?("has no len()")
            cause = ExpressionEvaluator.length_filter_failure_cause(raw, expr)
            return Krikri::FilterPluginError.new(
              Krikri::PluginFailure.message("filter", "ansible.builtin.length", cause), cause)
          end
          if wrapped = Krikri.filter_plugin_type_error_message(raw)
            return Krikri::FilterPluginError.new(wrapped, raw)
          end
        end
        if detail = Krikri::PluginFailure.executed_filter_detail(ex.raw_message)
          return Krikri::PluginFailure.filter_plugin_error(ex, detail)
        end
        if detail = Krikri::TestPluginError.executed_detail(ex.raw_message)
          return Krikri::TestPluginError.new(detail)
        end
        if detail = Krikri::LookupPluginError.executed_detail(ex.message)
          return Krikri::LookupPluginError.from_engine_error(detail)
        end
        nil
      end

      # Structured form of #lookup_simple_variable: same re-templating
      # guards (a variable whose own raw value is still unrendered Jinja is
      # rendered before being compared - the ansible-community.ansible-vault
      # `vault_version` case), but preserving the value's real JSON type
      # instead of collapsing containers to `to_s` text.
      private def lookup_simple_variable_typed(name : String) : JSON::Any
        name = name.strip

        if @vars.has_key?(name)
          value = @vars[name]
          # An `!unsafe` scalar keeps its native YAML type (ansible-core
          # re-resolves the tagged node's implicit tag at load time), so a
          # comparison against it must use that type, not the text -
          # `!unsafe "1" == 1` is true in real.
          if (text = value.as_s?) && (native = UnsafeValues.native_value?(text))
            return native
          end
          case raw = value.raw
          when String
            if raw.includes?("{%") || raw.includes?("{#")
              unless VarSubstitutor.unsafe_root?(@vars, name) || VarSubstitutor.verbatim_var?(@vars, name, raw)
                rendered = JinjaRenderer.new(@vars).render(raw)
                return Rerender.rendered_value(raw, rendered) if Rerender.zero_output_blank?(raw, rendered)
                return rendered_string_to_typed(rendered)
              end
              return JSON::Any.new(raw.strip)
            end
            if raw.includes?("{{")
              unless VarSubstitutor.unsafe_root?(@vars, name) || VarSubstitutor.verbatim_var?(@vars, name, raw)
                # A pure `{{ other }}` indirection resolves straight to the
                # referenced variable's own typed value - render-then-reparse
                # here turned "3" into Int64 3 and broke `x == '3'` under
                # type-strict equality (see Rerender.bare_indirection_value).
                if typed = Rerender.bare_indirection_value(@vars, raw)
                  return typed
                end
              end
              rendered = render_raw_template_string(raw, name)
              return rendered_string_to_typed(rendered)
            end
            return JSON::Any.new(raw.strip)
          else
            # A container variable's own value may have leaves that are
            # still unrendered Jinja (`accounts: ["{{ myuser }}"]`):
            # Ansible's recursive re-templating renders every leaf before
            # the comparison sees it, so `accounts != ['root']` compares by
            # the RENDERED list. Returning the raw Array (String leaves
            # still literal `{{ }}` text) made the same comparison answer
            # True and, in real roles, ran the gated task instead of
            # skipping it - l3d.dotfiles, round 5250154.
            if raw.is_a?(Array) || raw.is_a?(Hash)
              unless VarSubstitutor.unsafe_root?(@vars, name)
                # defer_unresolved like the filter-chain head (round
                # 952484): a leaf bottoming out at an undefined name is
                # left raw so a comparison that never touches it still
                # answers the way Ansible's lazy templating does.
                return JinjaRenderer.rerender_nested_templates(
                  value, VarSubstitutor.new(vars: @vars), defer_unresolved: true)
              end
              return value
            end
            return value
          end
        end

        JSON::Any.new(nil)
      end

      # A re-templated bare operand's rendered text, typed the way the
      # legacy lookup_simple_variable typed it (integer when the whole
      # render parses as one, string otherwise).
      private def rendered_string_to_typed(rendered : String) : JSON::Any
        if int_val = rendered.to_i64?
          return JSON::Any.new(int_val)
        end
        JSON::Any.new(rendered)
      end

      # `==`/`!=`: strict on operand type, matching real Python/Jinja2
      # (live-verified against ansible-playbook): `'9' == 9` and
      # `'a' == 7` are plain False, so only type-equal values compare
      # equal. The one cross-type equality Python does allow here is
      # Bool against int (True == 1, False == 0: bool is an int
      # subclass) - and int against float. The old numeric-string
      # fallback made `"9" == 9` answer True and ran tasks Ansible
      # skips; the filter-chain case that motivated it (dev-sec
      # os_hardening's own `(expiry_warndays.stdout | trim) == '7'`,
      # whose string result the render-then-parse round trip re-typed as
      # Int64) is fixed at that source instead - see the String recovery
      # in #evaluate_simple_value_typed's filter-chain branch, so that
      # comparison is now str-vs-str like Ansible's.
      private def values_equal?(left : JSON::Any, right : JSON::Any) : Bool
        return true if left.raw == right.raw

        # A BIGINT_SENTINEL_PREFIX-marked string (an integer too wide for
        # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) compares as the
        # number it represents, exactly like Python's arbitrary-precision
        # int: against another wide int exactly, against an Int64/float
        # operand numerically. A marked value against a STRING stays
        # unequal (Python never compares an int to a str as equal).
        if lbig = Krikri.bigint_digits(left)
          if rbig = Krikri.bigint_digits(right)
            return Krikri.bigint_cmp(lbig, rbig) == 0
          end
          return big_matches_numeric?(lbig, right)
        elsif rbig = Krikri.bigint_digits(right)
          return big_matches_numeric?(rbig, left)
        end

        exact_numeric_equal?(left, right)
      end

      # The numeric side of a wide-int comparison when the OTHER operand
      # is a real Int64/Float64/Bool: exact digit compare against an
      # Int64 (a wide int never equals one, but the helper keeps the
      # shape general), exact against a float through the float's exact
      # mantissa*2^exp value (Python's int/float equality is exact
      # arithmetic, and converting the wide digits to Float64 both
      # rounds and overflows - a 617-digit modulus raises "Invalid
      # Float64" outright). A NaN float equals nothing.
      private def big_matches_numeric?(big : String, other : JSON::Any) : Bool
        case raw = other.raw
        when Int64, Int32 then Krikri.bigint_cmp(big, raw.to_s) == 0
        when Float64      then !raw.nan? && Krikri::BigJson.bigint_cmp_float(big, raw) == 0
        when Bool         then Krikri.bigint_cmp(big, raw ? "1" : "0") == 0
        else                   false
        end
      end

      # Only the operand classes Python cross-compares numerically - a
      # String is deliberately absent, because Python never treats a
      # string as a number: `'7' == 7` is False, and `'7' < 7` is a
      # TypeError. Ordering comparisons never parse a String either -
      # two numeric strings order lexicographically, the way Python's
      # own str-vs-str ordering applies (issue #1136).
      private def numeric_integer_or_nil(value : JSON::Any) : Int64?
        case raw = value.raw
        when Int64, Int32 then raw.to_i64
        when Bool         then raw ? 1_i64 : 0_i64
        end
      end

      private def numeric_float_or_nil(value : JSON::Any) : Float64?
        raw = value.raw
        raw.is_a?(Float64) ? raw : nil
      end

      # Exact Python equality for the numeric classes: Int64 pairs compare
      # as integers (never via Float64, so 9007199254740992 !=
      # 9007199254740993), and Int64-vs-Float64 compares exactly through
      # the float's mantissa*2^exp value.
      private def exact_numeric_equal?(left : JSON::Any, right : JSON::Any) : Bool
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

      # Python/Jinja ordering comparisons involving NaN are all False (NaN is
      # unordered, not equal), so a nil comparison result answers False for
      # every ordering operator.
      private def ordered_result(cmp : Int32?, op : String) : Bool
        return false unless cmp
        case op
        when "<"  then cmp < 0
        when ">"  then cmp > 0
        when "<=" then cmp <= 0
        when ">=" then cmp >= 0
        else           false
        end
      end

      # Compare two values for an ORDERING comparison (`<`/`>`/`<=`/`>=`).
      #
      # Strict on operand class, matching Jinja2/Python, which raises
      # TypeError - and ansible-playbook fails the task - for any
      # ordering comparison between incomparable classes (dict vs float,
      # str vs int, None vs anything, list vs anything). The historical
      # behavior here stringified both operands and compared the texts,
      # silently answering every one of those (`dict <= 6.6` -> "False",
      # `missing_var < '17'` -> "True").
      #
      # Deliberately KEPT lenient (pre-existing, load-bearing for real
      # roles whose values are strings from module stdout): two raw
      # Strings compare lexicographically, matching Python's own
      # str-vs-str ordering (never numerically - issue #1136). But a
      # String paired with a real number is
      # never parsed as a number: ansible fails `'10' >= 1` (a role
      # default compared to a numeric literal, issue #219) with "'>=' not
      # supported between instances of '_AnsibleTaggedStr' and 'int'".
      # The operand expressions ride along because ansible names each
      # operand in that error by where the value came from, not just
      # what class it is. A Bool orders numerically as its int-subclass
      # value (True == 1 in Python: `True > False` and `bool_var < 2`
      # are valid Python).
      #
      # A nil result means at least one operand is NaN and the pair is
      # unordered, so every ordering comparison is False (Python/Jinja).
      private def compare_values(left : JSON::Any, right : JSON::Any, op : String,
                                 left_expr : String, right_expr : String) : Int32?
        # A BIGINT_SENTINEL_PREFIX-marked string (an integer too wide for
        # Int64 - see Krikri::BIGINT_SENTINEL_PREFIX) orders as the
        # number it represents: wide-vs-wide exactly by digit text, wide-
        # vs-Int64 exactly, wide-vs-float numerically. A marked value
        # against a String/None/list still fails like Python's TypeError
        # (the fall-through below), because the fall-through's
        # class-based raise is what Ansible produces there.
        lbig = Krikri.bigint_digits(left)
        rbig = Krikri.bigint_digits(right)
        if lbig && rbig
          return Krikri.bigint_cmp(lbig, rbig)
        elsif big = (lbig || rbig)
          # The helper compares BIG vs OTHER - exactly the asked ordering
          # when the wide value is the LEFT operand (left <=> right = big
          # <=> other) and its NEGATION when the wide value sits on the
          # right (left <=> right = -(right <=> left)). The old code
          # returned the raw big-vs-other result for both sides, so `5 <
          # m` was computed as m vs 5 and answered backwards.
          other = lbig ? right : left
          case raw = other.raw
          when Int64, Int32, Bool
            num = raw.is_a?(Bool) ? (raw ? 1_i64 : 0_i64) : raw.to_i64
            cmp = Krikri.bigint_cmp(big, num.to_s)
            return lbig ? cmp : -cmp
          when Float64
            return nil if raw.nan?
            cmp = Krikri::BigJson.bigint_cmp_float(big, raw)
            return lbig ? cmp : -cmp
          end
        end

        # Two raw strings: Python's own str-vs-str semantics - always
        # lexicographic, never numeric ('24.04' >= '6.4' is False because
        # '2' < '6'; fogartyp.ora-host's version gate, issue #1136 - the
        # old numeric-first cascade answered it True where real ansible's
        # assert fails the task). A numeric-string against a REAL number
        # was already refused above, like Python's TypeError (issue #219).
        if left.raw.is_a?(String) && right.raw.is_a?(String) && !lbig && !rbig
          return left.as_s <=> right.as_s
        end

        # Cross-class path never parses a String as a number (ansible
        # refuses the comparison the way Python does, see above). Numeric
        # ordering is exact: Int64 pairs stay integer comparisons and an
        # Int64 against a Float64 compares through mantissa*2^exp.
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

        raise ComparisonTypeError.new(
          "'#{op}' not supported between instances of '#{python_type_name(left, left_expr)}' and '#{python_type_name(right, right_expr)}'")
      end

      # Python's own class name for a JSON::Any operand, for the
      # TypeError-style message above (real message: "'<=' not supported
      # between instances of 'dict' and 'float'"). Strings are named by
      # where ansible got them: '_AnsibleTaggedStr' - its yaml loader
      # tags every string it reads from a playbook/default/vars file, so
      # those are not plain 'str' (issue #219) - but plain 'str' when the
      # operand's root variable is a gathered fact, which did not exist
      # when ansible loaded anything and so arrives untagged (issue
      # #344).
      private def python_type_name(value : JSON::Any, operand_expr : String) : String
        if value.raw.is_a?(String) && (fact_string_operand?(operand_expr) || Krikri.python_string_literal_operand?(operand_expr))
          "str"
        else
          case value.raw
          when String  then Krikri.bigint_digits(value) ? "int" : "_AnsibleTaggedStr"
          when Int64   then "int"
          when Float64 then "float"
          when Bool    then "bool"
          when Nil     then "NoneType"
          when Array   then "list"
          when Hash    then "dict"
          else              "object"
          end
        end
      end

      # Whether the operand's root variable is a gathered fact variable:
      # such a string was never part of any yaml document in the play, so
      # ansible never tagged it and it must not claim '_AnsibleTaggedStr'.
      private def fact_string_operand?(operand : String) : Bool
        root = operand.strip.match(/\A[A-Za-z_][A-Za-z0-9_]*/)
        !root.nil? && root[0].starts_with?("ansible_")
      end

      # Resolves a simple or dotted expression to its raw JSON::Any value
      # (nil if undefined) - the filter-chain head resolution above needs
      # real structure to hand FilterEngine (an array for `length`/`sort`,
      # not an already-stringified value), unlike lookup_simple_variable/
      # lookup_nested_variable above, which both collapse to a String.
      private def resolve_json(expr : String) : JSON::Any?
        expr = expr.strip
        parts = expr.split(".")
        base = @vars[parts[0]]?.try { |value| UnsafeValues.with_native_type(value) }
        return nil unless base

        current = VariableSubstitutor.walk_dotted_path(base, parts[1..])
        return nil unless current

        rerender_if_templated(current, expr)
      end
    end
  end
end
