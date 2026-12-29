require "json"
require "../base_action_plugin"
require "../param_sentinels"
require "../plugin_helpers/strict_bool_params"
require "../conditional_evaluator"
require "../variable_substitutor"
require "../jinja_syntax_text"
require "../krikri_jinja_filters"

module Krikri
  # assert: (ansible.builtin.assert) as a controller-side action plugin -
  # ported verbatim from plugins/assert.cr. `that:` conditions only ever
  # reference variables already resolved into @vars, exactly like
  # when:/changed_when: - there's no filesystem/network access or
  # controller-vs-target distinction to make, so this closes the gap
  # plugins/assert.cr's own comment already flagged ("Implemented as a
  # plain module rather than the control-node-only action plugin
  # Ansible uses ... there's nothing an action plugin buys here" - true
  # for correctness, but a real remote SSH round trip + upload for every
  # assert: task was a real, avoidable cost). plugins/assert.cr is kept
  # as a real, working binary for `--async`/manual invocation.
  #
  # `quiet:` (bool, default false) is display-only: a passing assert
  # with `quiet: true` still carries `msg` in its result/registered var
  # (live-verified against ansible-core 2.19.4), but the success
  # message is not printed. Ansible implements the same thing by
  # adding `_ansible_verbose_always` when NOT quiet; here a quiet
  # success instead tags the result with `_ansible_quiet: true` (private
  # `_ansible_*` keys are stripped before register, so the registered
  # var shape matches Ansible's exactly either way) and
  # ResultDisplay suppresses the msg for it. Failures report
  # msg/assertion/evaluated_to identically with or without `quiet:`.
  class AssertActionPlugin < ActionPlugin
    # AnsibleModule argspec-validates assert's `quiet:` (type: bool)
    # at module setup - the same StrictBoolValidation the module plugins
    # use, since this action plugin computes the whole result without
    # ever running plugins/assert.cr. Live-verified against ansible-core
    # 2.19.11: `quiet: blah` fails with "argument 'quiet' is of type str
    # and we were unable to convert to bool: The value 'blah' is not a
    # valid boolean. Valid booleans include: ...".
    include PluginHelpers::StrictBoolValidation

    protected def bool_params : Array(String)
      %w[quiet]
    end

    # ansible-core 2.21's _normalize_and_evaluate_conditional rejects a
    # non-string, non-bool condition with this wording before compiling
    # anything (live-verified vs 2.21.6: `that: [123]`, `[1.5]`, `[[1]]`,
    # `[{a: 1}]` and a whole-template list whose ITEMS are non-string all
    # fail it, while a bare YAML bool item is accepted as the bool itself).
    NON_STRING_CONDITIONAL_MESSAGE = "Conditional expressions must be strings."

    # A whole-template expression that resolved to a non-string, non-bool
    # native value (a list/dict/number). Raised from evaluate_one_item so
    # evaluate_conditions can turn it into the same Task failed: message
    # real's _normalize_and_evaluate_conditional produces, with the value's
    # own lineage resolved by decorate_assert_that_origin.
    class ResolvedConditionalError < Exception
    end

    @whole_list_expr : String? = nil
    @that_list_wire : Bool = false

    def execute : ActionResult
      @whole_list_expr = nil
      @that_list_wire = false
      # Ansible validates its argument spec before it looks at `that:`
      # contents: a bad `quiet:` type or a non-string/list `fail_msg`/
      # `success_msg` fails even when `that:` (or the messages) are
      # otherwise unusable (live-verified vs 2.21.6: a missing `that:`
      # with a dict `fail_msg:` still reports the dict, and a dict
      # `fail_msg:` beats a bad `quiet:` - declaration order).
      that_json = @params["that"]?
      unless that_json
        return ActionResult.final(Krikri.mark_failed_key_order(
          ActionResult.plugin_result_json(false, true, "missing required arguments: that"), FAILED_KEY_ORDER_ASSERT))
      end

      if result = str_or_list_error_result
        return result
      end
      if result = quiet_param_error_result
        return result
      end

      conditions = decode_that_items(that_json)
      substitutor = VarSubstitutor.new(vars: @vars, host_name: @host.name)

      # A `that:` that is itself one whole template resolving to a list
      # replaces the item list whole before validation (real's
      # finalize_task_arg resolves only that shape, and only a list
      # result is taken - live-verified vs 2.21.6: `that: "{{ mylist }}"`
      # passes its items, `that: "{{ badlist }}"` fails on the bad item).
      # A list ITEM carrying the same template is evaluated as one item
      # and its resolved value keeps its native type: a list/dict result
      # is the non-boolean conditional error, not a per-item expansion.
      if (whole = whole_that_list_item(conditions, substitutor))
        conditions = whole
      end

      result = evaluate_conditions(conditions, substitutor) || success_result
      if @whole_list_expr && (hash = result.final_result.try(&.as_h?))
        hash["_ansible_that_whole_list"] = JSON::Any.new(true)
      end
      result
    end

    # The finalize_task_arg list replacement above: the single-item wire
    # is one whole template whose expression resolves to a list. An
    # undefined reference fails there as real's conditional wording (its
    # render raises before the trust check can run); a non-list result
    # keeps the original item for the ordinary per-item path.
    private def whole_that_list_item(conditions : Array(JSON::Any), substitutor : VarSubstitutor) : Array(JSON::Any)?
      return nil if @that_list_wire
      return nil unless conditions.size == 1
      item = conditions[0]
      text = item.as_s? || return nil
      stripped = text.strip
      return nil unless ConditionalEvaluator.all_template_conditional?(stripped)
      expr = VarSubstitutor.whole_span_expression(stripped)
      value = begin
        substitutor.check_strict_undefined(expr)
        substitutor.evaluate_structured_strict(expr)
      rescue
        return nil
      end
      return nil unless value && value.raw.is_a?(Array)
      @whole_list_expr = expr
      value.raw.as(Array(JSON::Any))
    end

    # The `that:` wire is normally a JSON array of strings (see
    # parse_module_params); a NON_STRING_MEMBER_PREFIX-marked member decodes
    # back to its native YAML value (scalar or container) so the plugin can
    # fail it with real's type wording. Plain strings are ALWAYS condition
    # expressions - a string that happens to look like JSON (`"[1, 2]"`) is
    # evaluated as an expression, never heuristically decoded into a native
    # container. A wire that is not an array at all is still ONE condition:
    # ansible wraps a non-list `that` (`that = [that]`) rather than
    # rejecting it, so a bare string reaching this plugin must be
    # evaluated, never raise a decode exception out of the action.
    private def decode_that_items(that_json : String) : Array(JSON::Any)
      wire = decode_that_wire(that_json)
      # The parser marks EVERY member of a `that:` LIST wire with
      # NON_STRING_MEMBER_PREFIX (even strings, JSON-encoded), while a
      # bare top-level string condition stays unmarked. That distinction
      # records whether real's finalize_task_arg saw a string (which it
      # may resolve to a list) or a list (left untouched).
      @that_list_wire = wire.any? do |item|
        (text = item.as_s?) ? text.starts_with?(Krikri::NON_STRING_MEMBER_PREFIX) : false
      end
      wire.map do |item|
        text = item.as_s?
        next item unless text
        if (scalar = Krikri.non_string_member_scalar(text))
          scalar
        else
          JSON::Any.new(text)
        end
      end
    end

    private def decode_that_wire(that_json : String) : Array(JSON::Any)
      parsed = begin
        JSON.parse(that_json)
      rescue JSON::ParseException
        return [JSON::Any.new(that_json)]
      end
      raw = parsed.raw
      raw.is_a?(Array(JSON::Any)) ? raw : [parsed]
    end

    # Ansible's assert action declares fail_msg (alias msg) and
    # success_msg with its str_or_list_of_str callable, which rejects any
    # non-string scalar and any list with a non-string member before the
    # action runs (live-verified vs 2.21.6: `fail_msg: 123`/`{a: 1}`/`true`
    # and a `[1, 2]` list fail with this wrapped TypeError, naming the
    # canonical `fail_msg` even when the `msg` alias carried the value).
    private def str_or_list_error_result : ActionResult?
      [{"fail_msg", msg_argument("fail_msg")}, {"success_msg", msg_argument("success_msg")}].each do |key, value|
        next if value.nil? || (value.is_a?(String) && value.empty?)
        bad_type = msg_bad_type(value)
        next unless bad_type
        msg = "argument '#{key}' is of type #{bad_type} and we were unable to convert to str_or_list_of_str: a string or list of strings is required"
        return ActionResult.final(Krikri.mark_failed_key_order(
          ActionResult.plugin_result_json(false, true, msg), FAILED_KEY_ORDER_ASSERT))
      end
      nil
    end

    # The Python type name Ansible's callable wrapper reports for a
    # rejected msg value, or nil when the value is a valid string/list.
    private def msg_bad_type(value : String | JSON::Any) : String?
      return nil if value.is_a?(String)
      case raw = value.raw
      when Array   then raw.any? { |item| !item.raw.is_a?(String) } ? "list" : nil
      when Int64   then "int"
      when Float64 then "float"
      when Bool    then "bool"
      when Nil     then "NoneType"
      when Hash    then "dict"
      end
    end

    private def quiet_param_error_result : ActionResult?
      if (raw = @params["quiet"]?) &&
         (msg = bool_param_error_msg("quiet", JSON::Any.new(raw), tagged: true))
        ActionResult.final(Krikri.mark_failed_key_order(
          ActionResult.plugin_result_json(false, true, msg), FAILED_KEY_ORDER_ASSERT))
      end
    end

    # The [ERROR] chain's second Origin points at the failing that: item,
    # so each conditional-error arm tags its result with that item's index.
    # The non-bool arm additionally passes the failing item's RAW text
    # through (_ansible_that_raw): the fatal msg's " at '...'" lineage
    # clause needs the tested value's DEFINING site, which only the
    # executor's var_origin_for can resolve - the action plugin sees
    # @vars alone (same split as every other origin-decorated failure).
    private def that_index_error(msg : String, current_index : Int32, raw : String? = nil,
                                 nil_value : Bool = false, cause_expr : String? = nil,
                                 cause_index : Int32? = nil) : ActionResult
      result = ActionResult.conditional_error_result_json(msg)
      result.as_h["_ansible_that_index"] = JSON::Any.new(current_index.to_i64)
      result.as_h["_ansible_that_raw"] = JSON::Any.new(raw) if raw
      result.as_h["_ansible_that_nil"] = JSON::Any.new(true) if nil_value
      if expr = cause_expr
        result.as_h["_ansible_that_cause_expr"] = JSON::Any.new(expr)
        if idx = cause_index
          result.as_h["_ansible_that_cause_index"] = JSON::Any.new(idx.to_i64)
        end
      end
      set_that_evaluated(result, current_index)
      ActionResult.final(result)
    end

    # Ansible warns (its templating-delimiters deprecation) for every
    # `that:` item it evaluated, up to and including the one that failed
    # or errored - a later item is never evaluated and never warned.
    private def set_that_evaluated(result : JSON::Any, current_index : Int32) : Nil
      result.as_h["_ansible_that_evaluated"] = JSON::Any.new((current_index + 1).to_i64)
    end

    # The native-item gate for one `that:` item (see decode_that_items):
    # a bool is the bool itself, null/empty is real's empty-conditional
    # failure, and every other non-string type is real's must-be-strings
    # failure - all live-verified vs 2.21.6. Yields an early-return
    # ActionResult for the error shapes; otherwise :pass (evaluate the
    # string item) or :fail (a false bool item).
    private def native_item_gate(item : JSON::Any, idx : Int32, &) : Symbol
      if (native = native_that_value(item))
        case raw = native.raw
        when Bool
          return raw ? :pass : :fail
        when Nil
          yield that_index_error("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", idx, nil_value: true)
        else
          yield that_index_error("Task failed: #{NON_STRING_CONDITIONAL_MESSAGE}", idx,
            cause_expr: @whole_list_expr,
            cause_index: @whole_list_expr ? idx : nil)
        end
      elsif item.as_s.strip.empty?
        yield that_index_error("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", idx)
      else
        :pass
      end
    end

    # One `that:` item's verdict: the native gate first (see
    # native_item_gate), then the string evaluation. Yields an
    # early-return ActionResult for the gate's error shapes.
    private def evaluate_one_item(item : JSON::Any, idx : Int32, substitutor : VarSubstitutor, &) : Bool
      gated = native_item_gate(item, idx) { |gate_result| yield gate_result }
      return true if gated == :pass && native_that_value(item)
      return false if gated == :fail
      condition = item.as_s
      reject_unsafe_conditional(condition)
      reject_multi_span_template_conditional(condition, substitutor)
      reject_template_delimiter(condition)
      LookupReplay.scope do |_|
        if ConditionalEvaluator.all_template_conditional?(condition.strip)
          if resolved = resolve_whole_template_for_item(condition, substitutor)
            value, expr = resolved
            return handle_whole_template_value(value, expr, condition, idx) { |gate_result| yield gate_result }
          end
        end
        substituted = if ConditionalEvaluator.render_embedded_constants?(condition)
                        substitute_item(condition, substitutor)
                      else
                        # ALLOW_EMBEDDED_TEMPLATES off: the item's embedded
                        # constants stay verbatim (issue #2948).
                        condition
                      end
        evaluate_that(substituted, condition)
      end
    end

    # A whole-template item's expression resolved natively, keeping its
    # type. ansible's finalize_task_arg only flattens a top-level list (see
    # whole_that_list_item); every other whole-template value goes through
    # _normalize_and_evaluate_conditional as-is: a bool is its own verdict,
    # a string is the evaluated expression (empty is the broken-conditional
    # wording), None/empty is the broken-conditional wording, and a
    # non-string container/scalar is the non-boolean conditional error.
    private def resolve_whole_template_for_item(condition : String, substitutor : VarSubstitutor) : {JSON::Any, String}?
      stripped = condition.strip
      return nil unless ConditionalEvaluator.all_template_conditional?(stripped)
      expr = VarSubstitutor.whole_span_expression(stripped)
      begin
        substitutor.check_strict_undefined(expr)
      rescue ex : UndefinedVariableError
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message, ex.blamed_name)
      end
      value = begin
        substitutor.evaluate_structured_strict(expr)
      rescue
        return nil
      end
      value ? {value, expr} : nil
    end

    private def handle_whole_template_value(value : JSON::Any, expr : String, condition : String, idx : Int32, &) : Bool # ameba:disable Metrics/CyclomaticComplexity
      case raw = value.raw
      when Nil
        yield that_index_error("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", idx, nil_value: true)
        false
      when Bool
        raw
      when String
        if raw.strip.empty?
          yield that_index_error("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", idx, cause_expr: expr)
          false
        else
          if expr.starts_with?("'") || expr.starts_with?("\"")
            raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
          end
          evaluate_that(raw, condition)
        end
      when Int64
        raise ResolvedConditionalError.new("Conditional result (#{raw != 0 ? "True" : "False"}) was derived from value of type 'int'. Conditionals must have a boolean result.")
      when Float64
        raise ResolvedConditionalError.new("Conditional result (#{raw != 0.0 ? "True" : "False"}) was derived from value of type 'float'. Conditionals must have a boolean result.")
      when Array(JSON::Any)
        raise ResolvedConditionalError.new("Conditional result (#{raw.empty? ? "False" : "True"}) was derived from value of type 'list'. Conditionals must have a boolean result.")
      when Hash(String, JSON::Any)
        raise ResolvedConditionalError.new("Conditional result (#{raw.empty? ? "False" : "True"}) was derived from value of type 'dict'. Conditionals must have a boolean result.")
      else
        false
      end
    end

    # A lookup with an undefined term raises the templating class, which
    # the conditional rescue arms below do not take (issue #3575).
    private def substitute_item(condition : String, substitutor : VarSubstitutor) : String
      substitutor.substitute(condition)
    rescue ex : UndefinedVariableError
      raise ConditionalEvaluator::UndefinedVariableError.new(ex.message, ex.blamed_name)
    end

    private def evaluate_conditions(conditions : Array(JSON::Any), substitutor : VarSubstitutor) : ActionResult?
      # raise_undefined: true - Ansible is strict for assert:'s own
      # that: exactly as it is for when:, and reports it with the SAME
      # message ("Error while evaluating conditional: 'x' is undefined"),
      # not as an ordinary "Assertion failed". Live-verified against
      # ansible-core 2.19.12 on Rocky 9.6 (round173, buluma.mount's
      # "assert | Test if item.path in mount_requests is set correctly").
      # A filter/default()/is-defined chain stays lenient, same
      # REGEX_BARE_VAR_REF-shaped boundary as every other strict site.
      #
      # strict: true - ansible-core 2.19 also rejects a non-bool
      # `that:` RESULT outright ("Conditional result (True) was derived
      # from value of type 'int'. Conditionals must have a boolean
      # result."), not just a genuinely undefined reference. This was
      # missing here even though `evaluate_when` (the identical check for
      # `when:`) already passes it - found via mrlesmithjr.postgresql's
      # own preflight.yml: `that: postgresql_version | default(false)`
      # where `postgresql_version` defaults to a real int (14, not a
      # bool) - Ansible fails the whole play at this first task;
      # this plugin silently treated the nonzero int as truthy and let
      # the play continue for 5 more tasks before diverging elsewhere.
      # Both conditional-error rescues carry changed=false (ansible-core 2.21.6 registers changed=false+failed=true+msg for
      # a failed conditional, live-verified; see
      # ActionResult.conditional_error_result_json itself).
      current_index = 0
      failing_idx = -1
      begin
        failing = nil.as(JSON::Any?)
        conditions.each_with_index do |item, idx|
          current_index = idx
          if passed = evaluate_one_item(item, idx, substitutor) { |gate_result| return gate_result }
            next if passed
          else
            failing = item
            failing_idx = idx
            break
          end
        end
      rescue ex : ConditionalEvaluator::TemplateDelimiterError | ConditionalEvaluator::UntrustedExpressionError | Krikri::ExpressionFailure | VariableSubstitutor::FilterEngine::FilterFailureError
        # Every one of these reaches assert: as real's two-level chain, the
        # fatal msg prefixed with the plain "Task failed: " and no
        # conditional wrapper (the second Origin always points at the
        # failing that: item, _ansible_that_index):
        #   * the templating-delimiters rejection (ansible-core 2.19.11);
        #   * the templar trust failure, whose help_text paragraph
        #     ResultDisplay adds when it renders that chain;
        #   * a LOOKUP plugin that RAN and failed while something the item
        #     read rendered - issue #2240's role compares two vars whose
        #     templates start at `lookup('file', ...)`, and real fails the
        #     task with "Task failed: The lookup plugin 'file' failed:
        #     ..." (live-verified vs 2.21.6). Before this arm the raise
        #     escaped the plugin uncaught and killed the run with a bare
        #     Crystal stack dump;
        #   * a filter/test plugin's own RUNTIME failure (the version test's
        #     "Version comparison failed: ..." among them; probe: `assert:
        #     that: "'9.3.0' is version('x.y.z', '>=')"`). Also used to
        #     escape uncaught, found via vbotka.freebsd_packages. A filter
        #     that ran and raised belongs here too (live-verified vs 2.21.6),
        #     ahead of the compile-time arm below, which would otherwise
        #     take it: FilterFailureError subclasses UnknownFilterError.
        return that_index_error("Task failed: #{ConditionalEvaluator.conditional_failure_detail(ex, raw_clause_at(conditions, current_index))}", current_index)
      rescue ex : ConditionalEvaluator::UndefinedVariableError
        # ansible-core 2.21.6 prefixes assert:'s undefined-
        # conditional failure with "Task failed: " exactly like its
        # non-bool one (live-verified: `assert: that: x` on an undefined
        # var → fatal msg "Task failed: Error while evaluating
        # conditional: 'x' is undefined").
        return that_index_error("Task failed: #{ConditionalEvaluator.conditional_failure_detail(ex, raw_clause_at(conditions, current_index))}", current_index)
      rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
        # A compile-time-rejected filter/test name in a `that:` item is
        # Ansible's "Syntax error in expression: " failure class, not
        # the undefined-reference one - live-verified vs 2.21.6
        # (`assert: that: "x | version_compare('1', '>=')"` → fatal
        # "Task failed: Syntax error in expression: No filter named
        # 'version_compare'."). Before this rescue the raise escaped
        # the plugin uncaught and killed the whole process (found via
        # adarnimrod.apache's ca-store Assertions preflight). The
        # delimiter sentence rides along when the RAW item carries one
        # (see ConditionalEvaluator.expression_syntax_error).
        return that_index_error("Task failed: #{ConditionalEvaluator.conditional_failure_detail(ex, raw_clause_at(conditions, current_index))}", current_index)
      rescue ex : KrikriJinja::TemplateError
        # Jinja's own parse failure for a `that:` item ansible compiles as
        # an expression (`x ==`, `(x == 5`, `# comment`) - real phrases it
        # "Syntax error in expression: <detail>" (live-verified vs 2.21.6),
        # where this engine's hand-rolled evaluator used to collapse the
        # truncated text to an empty-operand undefined reference.
        return that_index_error("Task failed: Syntax error in expression: #{JinjaSyntaxText.detail(ex, raw_clause_at(conditions, current_index))}", current_index)
      rescue ex : RenderExpressionError | VariableSubstitutor::TemplateSyntaxError
        # A `{% do %}` tag or a runtime expression failure writes itself
        # through the shared conditional wording table; assert: adds only
        # the plain "Task failed: " prefix.
        return that_index_error("Task failed: #{render_or_template_detail(ex, conditions, current_index)}", current_index)
      rescue ex : ResolvedConditionalError
        return that_index_error("Task failed: #{ex.message}", current_index, raw_clause_at(conditions, current_index))
      rescue ex : ConditionalEvaluator::ConditionalBooleanError
        # Ansible's assert: prefixes this specific failure
        # "Task failed: " rather than when:'s own "Error while
        # evaluating conditional: " - verified against the exact
        # message ansible-core 2.19.4 raises for a non-bool `that:`
        # result (mrlesmithjr.postgresql's own `that: postgresql_
        # version | default(false)` with a real int default). The
        # failing item's index AND raw text ride along: real 2.19
        # prints the same two-level [ERROR] chain the other wording
        # classes get (the "caused by" Origin at the failing that:
        # item) plus the ALLOW_BROKEN_CONDITIONALS hint, and labels
        # the fatal msg itself with the tested value's defining site;
        # that_index_error also records how many items were evaluated,
        # so the templating-delimiters deprecation covers this arm too.
        return that_index_error("Task failed: #{ConditionalEvaluator.conditional_failure_detail(ex, raw_clause_at(conditions, current_index))}", current_index,
          conditions[current_index]?.try(&.as_s?))
      end

      failing ? failure_result(failing, failing_idx) : nil
    end

    # The failing that: item's own raw text, which expression_syntax_error's
    # delimiter sentence and the shared wording table key on.
    private def raw_clause_at(conditions : Array(JSON::Any), index : Int32) : String
      conditions[index]?.try(&.as_s?) || ""
    end

    private def render_or_template_detail(ex : Exception, conditions : Array(JSON::Any), index : Int32) : String
      if ex.is_a?(RenderExpressionError)
        ConditionalEvaluator.conditional_failure_detail(ex, raw_clause_at(conditions, index))
      else
        ex.message.to_s
      end
    end

    # An `!unsafe`-tagged `that:` item is untrusted expression text:
    # ansible-core's templating trust check refuses it before compiling
    # or rendering it (issue #2949). A tagged non-string scalar follows
    # the native gate instead.
    private def reject_unsafe_conditional(condition : String) : Nil
      if ConditionalEvaluator.untrusted_conditional?("that", condition, @vars)
        raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
      end
    end

    # A condition that begins and ends with template delimiters but is not
    # one whole template takes real's all-template path: it is rendered
    # first - an undefined reference fails THERE ("Error while evaluating
    # conditional: '<x>' is undefined") - and the rendered string, carrying
    # no trusted tag, is then refused by the template trust check rather
    # than compiled as an expression. That is the failure the delimiter
    # error covers for every OTHER delimiter-bearing shape (live-verified
    # vs 2.21.6 on issue #1826's role).
    private def reject_multi_span_template_conditional(condition : String, substitutor : VarSubstitutor) : Nil
      return unless ConditionalEvaluator.multi_span_template_conditional?(condition)

      # strict: real's render is ordinary templating, which raises on an
      # undefined reference before the trust check can run, and assert's
      # undefined arm owns that wording (live-verified vs 2.21.6:
      # `that: "{{ nope }} and {{ other }}"` fails "Error while
      # evaluating conditional: 'nope' is undefined").
      begin
        substitutor.substitute(condition, strict: true)
      rescue ex : UndefinedVariableError
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message, ex.blamed_name)
      end
      raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
    end

    # Ansible compiles the remaining RAW `that:` items as expressions - no
    # `{{ }}` pre-render - so a delimiter inside one is its "Template
    # delimiters are not supported in expressions" syntax error, not
    # something to render away and then evaluate (chriswayg.mailcow /
    # rockandska.rabbitmq's own assert preflights, rounds 1500413/1500208).
    # Checked on the raw text, while the delimiters are still visible, and
    # after the multi-span shape above, which owns the delimiter-bearing
    # items that real renders whole.
    private def reject_template_delimiter(condition : String) : Nil
      if delimiter = ConditionalEvaluator.template_delimiter_error(condition)
        raise ConditionalEvaluator::TemplateDelimiterError.new(delimiter)
      end
    end

    # The decoded native value behind a marked/container `that:` item, or
    # nil for a plain string item. A native string (impossible from the
    # parser wire, kept for direct invocations) is not native here.
    private def native_that_value(item : JSON::Any) : JSON::Any?
      return nil if item.as_s?
      item
    end

    # A condition that evaluated false: the first failing `that:` entry
    # decides the message, and the result echoes it as `assertion` /
    # `evaluated_to` so the callback can dump the failed assertion.
    # A `+` operand-type failure raised from inside a lookup's argument
    # (`lookup('ini', '... default=' + omit)`) bypasses the conditional
    # evaluator's own wrapping; ansible fails it as an expression render
    # error with the that: item as the chain's second Origin.
    private def evaluate_that(substituted : String, raw : String) : Bool
      # Jinja compiles the raw item before anything runs: a truncated or
      # otherwise unparseable shape (`x ==`, `(x == 5`, `# comment`,
      # adjacent operands) is real's "Syntax error in expression: ..."
      # failure, where the hand-rolled evaluator below collapses it to
      # an empty-operand undefined reference (live-verified vs 2.21.6).
      # The parse probe only ever REPORTS a syntax failure - a clean
      # parse falls through to the ordinary evaluation unchanged.
      KrikriJinja.parse_expression(raw) unless ConditionalEvaluator.all_template_conditional?(raw.strip)
      ConditionalEvaluator.raise_templated_undefined_condition(raw, substituted, @vars)
      ConditionalEvaluator.evaluate(substituted, @vars, strict: true, raise_undefined: true)
    rescue ex : PlusMinusOperandError
      raise RenderExpressionError.new(ex.message.to_s)
    rescue ex : ConditionalEvaluator::OrderingTypeError
      raise RenderExpressionError.new(ex.message.to_s)
    rescue ex : Krikri::UndefinedVariableError
      raise ConditionalEvaluator::UndefinedVariableError.new(ex.message, ex.blamed_name)
    end

    private def failure_result(failing : JSON::Any, failing_index : Int32) : ActionResult
      # Ansible's argument spec folds the `msg` alias INTO `fail_msg`
      # (the alias value wins when both are given - live-verified vs
      # 2.21.6: `msg: aliasmsg` + `fail_msg: failmsg` fails with
      # "aliasmsg"), so the alias is consulted first here.
      fail_msg = msg_argument("msg") || msg_argument("fail_msg") || "Assertion failed"
      # An empty fail_msg ("" or []) makes real's action fail by raising
      # its own empty-msg error instead: the registered result's msg is
      # refilled to "Task failed: Action failed: Unknown error."
      # (live-verified vs 2.21.6 on both shapes; a non-empty list keeps
      # its native list shape - issue #1184).
      empty_fail_msg = (fail_msg.is_a?(String) && fail_msg.empty?) ||
                       (fail_msg.is_a?(JSON::Any) && fail_msg.raw.is_a?(Array) && fail_msg.as_a.empty?)
      fail_msg = "Task failed: Action failed: Unknown error." if empty_fail_msg
      # A bare YAML bool item (`that: [false]`) is reported as the bool
      # itself; a string item keeps its text, "true"/"false" included.
      assertion = failing.raw.is_a?(Bool) ? failing : JSON::Any.new(failing.as_s)
      # Insertion order matters for LOOPED failures: process_looped_item
      # strips the private _ansible_key_order marker before ResultShape's
      # restack, so the tail preserves this order (real: evaluated_to then
      # assertion); the solo marker still places them the same way.
      extra = {"evaluated_to" => JSON::Any.new(false), "assertion" => assertion}
      extra["_ansible_error_detail_plain"] = JSON::Any.new("Unknown error.") if empty_fail_msg
      # Real assert tags the FAILURE result _ansible_verbose_always too
      # (its action sets it once up front for any non-quiet run), so
      # the default callback dumps the failed assertion pretty-printed
      # - 4-space indent, sorted keys (live-verified against 2.21.6; the
      #   registered result is restacked to 2.21's changed, failed,
      #   exception, msg, evaluated_to, assertion order).
      unless quiet_param?
        extra["_ansible_verbose_always"] = JSON::Any.new(true)
      end
      result = Krikri.mark_failed_key_order(
        ActionResult.plugin_result_json(false, true, fail_msg, extra), FAILED_KEY_ORDER_ASSERT)
      set_that_evaluated(result, failing_index)
      ActionResult.final(result)
    end

    # Every `that:` condition held. Real assert tags its successful result
    # _ansible_verbose_always so the default callback dumps it (`ok: [host]
    # => {"changed": false, "msg": ...}`); a quiet: success is dumped by
    # nothing and prints a bare `ok: [host]` (both live-verified against
    # ansible-core 2.21.6).
    private def success_result : ActionResult
      success_msg = msg_argument("success_msg") || "All assertions passed"
      extra = if quiet_param?
                {"_ansible_quiet" => JSON::Any.new(true)}
              else
                {"_ansible_verbose_always" => JSON::Any.new(true)}
              end
      # This action's own wire success runs changed, msg, failed
      # (originally captured vs 2.19.11); 2.21's ResultShape field-led
      # restack exports changed, failed, msg on register (live-verified
      # vs 2.21.6).
      ActionResult.final(ActionResult.plugin_result_json(false, false, success_msg, extra,
        key_order: ["changed", "msg", "failed"], include_empty_msg: success_msg.is_a?(String) && success_msg.empty?))
    end

    # The msg argument Ansible's assert action assigns into result['msg']
    # VERBATIM (`result['msg'] = fail_msg`, no str() coercion): a
    # NATIVE_TYPED_PREFIX wire value (how the parser/executor carry a
    # list-valued fail_msg/success_msg - live-verified vs 2.21.6 on
    # linux-system-roles.mssql's EULA assert, issue #1184: the fatal dump
    # keeps the real list and the [ERROR] chain reprs it "['a', 'b']")
    # decodes back to the container it was; a plain string stays a string,
    # and a marked STRING stays the str Ansible keeps.
    private def msg_argument(key : String) : String | JSON::Any?
      raw = @params[key]? || return nil
      return JSON::Any.new(nil) if raw == Krikri::NONE_SENTINEL
      if raw.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        parsed = Krikri.decode_native_wire_json(raw[Krikri::NATIVE_TYPED_PREFIX.size..]) rescue nil
        if parsed
          return parsed.as_s? || parsed
        end
      end
      raw
    end

    # ansible bool conversion for quiet: All its true spellings (y/yes/on/1/
    # true/t, native true/1/1.0), shared with every other bool consumer.
    private def quiet_param? : Bool
      Krikri.lenient_boolean_true?(@params["quiet"]?)
    end
  end
end
