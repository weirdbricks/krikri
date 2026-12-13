require "json"
require "../base_action_plugin"
require "../param_sentinels"
require "../plugin_helpers/strict_bool_params"
require "../conditional_evaluator"
require "../variable_substitutor"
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
    # `[{a: 1}]` and a whole-template `{{ numlist }}` list all fail it,
    # while a bare YAML bool item is accepted as the bool itself).
    NON_STRING_CONDITIONAL_MESSAGE = "Conditional expressions must be strings."

    def execute : ActionResult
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
      # passes its items, `that: "{{ badlist }}"` fails on the bad item,
      # while a list ITEM carrying the same template renders per-item).
      if (whole = whole_that_list_item(conditions, substitutor))
        conditions = whole
      end

      evaluate_conditions(conditions, substitutor) || success_result
    end

    # The finalize_task_arg list replacement above: the single-item wire
    # is one whole template whose expression resolves to a list. An
    # undefined reference fails there as real's conditional wording (its
    # render raises before the trust check can run); a non-list result
    # keeps the original item for the ordinary per-item path.
    private def whole_that_list_item(conditions : Array(JSON::Any), substitutor : VarSubstitutor) : Array(JSON::Any)?
      return nil unless conditions.size == 1
      item = conditions[0]
      text = item.as_s? || return nil
      stripped = text.strip
      return nil unless ConditionalEvaluator.all_template_conditional?(stripped)
      expr = stripped[2..-3].strip
      value = begin
        substitutor.check_strict_undefined(expr)
        substitutor.evaluate_structured_strict(expr)
      rescue
        return nil
      end
      return nil unless value && value.raw.is_a?(Array)
      value.raw.as(Array(JSON::Any))
    end

    # The `that:` wire is a JSON array of strings (see parse_module_params);
    # a NON_STRING_MEMBER_PREFIX-marked member decodes back to its native
    # YAML scalar so the plugin can fail it with real's type wording, and a
    # member that is bare JSON container text (`[{a: 1}]`'s stringified
    # form) decodes to that container for the same reason.
    private def decode_that_items(that_json : String) : Array(JSON::Any)
      Array(String).from_json(that_json).map do |item|
        if (scalar = Krikri.non_string_member_scalar(item))
          scalar
        elsif item.starts_with?("[") || item.starts_with?("{")
          begin
            JSON.parse(item)
          rescue JSON::ParseException
            JSON::Any.new(item)
          end
        else
          JSON::Any.new(item)
        end
      end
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
         (msg = bool_param_error_msg("quiet", JSON::Any.new(raw)))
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
    private def that_index_error(msg : String, current_index : Int32, raw : String? = nil) : ActionResult
      result = ActionResult.conditional_error_result_json(msg)
      result.as_h["_ansible_that_index"] = JSON::Any.new(current_index.to_i64)
      result.as_h["_ansible_that_raw"] = JSON::Any.new(raw) if raw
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
          yield that_index_error("Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}", idx)
        else
          yield that_index_error("Task failed: #{NON_STRING_CONDITIONAL_MESSAGE}", idx)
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
      reject_multi_span_template_conditional(condition, substitutor)
      reject_template_delimiter(condition)
      substituted = whole_template_substituted(condition, substitutor) || substitutor.substitute(condition)
      evaluate_that(substituted, condition)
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
      # Both conditional-error rescues carry changed=false (ansible-core 2.19.11 registers changed=false+failed=true+msg for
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
      rescue ex : ConditionalEvaluator::TemplateDelimiterError | ConditionalEvaluator::UntrustedExpressionError | Krikri::LookupPluginError | FilterPluginError | TestPluginError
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
        #     escape uncaught, found via vbotka.freebsd_packages.
        return that_index_error("Task failed: #{ex.message}", current_index)
      rescue ex : ConditionalEvaluator::UndefinedVariableError
        # ansible-core 2.19.11 prefixes assert:'s undefined-
        # conditional failure with "Task failed: " exactly like its
        # non-bool one (live-verified: `assert: that: x` on an undefined
        # var → fatal msg "Task failed: Error while evaluating
        # conditional: 'x' is undefined").
        return that_index_error("Task failed: Error while evaluating conditional: #{ex.message}", current_index)
      rescue ex : VariableSubstitutor::FilterEngine::FilterFailureError
        # A filter that RAN and raised - the same split the when: paths
        # make (executor_run_loop's FilterFailureError arms): a built-in/
        # role-local filter's own failure keeps the plugin wrapper real
        # prints for it ("Task failed: The filter plugin
        # 'ansible.builtin.password_hash' failed: ...", live-verified vs
        # 2.21.6), while a bare runtime failure (first/last on an empty
        # sequence) is conditional-evaluation wording (live-verified).
        # FilterFailureError subclasses UnknownFilterError, so without
        # this arm it landed in the compile-time "Syntax error in
        # expression:" bucket below.
        return filter_failure_result(ex, current_index)
      rescue ex : VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError
        # A compile-time-rejected filter/test name in a `that:` item is
        # Ansible's "Syntax error in expression: " failure class, not
        # the undefined-reference one - live-verified vs 2.19.11
        # (`assert: that: "x | version_compare('1', '>=')"` → fatal
        # "Task failed: Syntax error in expression: No filter named
        # 'version_compare'."). Before this rescue the raise escaped
        # the plugin uncaught and killed the whole process (found via
        # adarnimrod.apache's ca-store Assertions preflight). The
        # delimiter sentence rides along when the RAW item carries one
        # (see ConditionalEvaluator.expression_syntax_error).
        return that_index_error("Task failed: #{expression_syntax_error_for(conditions, current_index, ex.message)}", current_index)
      rescue ex : KrikriJinja::TemplateError
        # Jinja's own parse failure for a `that:` item ansible compiles as
        # an expression (`x ==`, `(x == 5`, `# comment`) - real phrases it
        # "Syntax error in expression: <detail>" (live-verified vs 2.21.6),
        # where this engine's hand-rolled evaluator used to collapse the
        # truncated text to an empty-operand undefined reference. The
        # engine's token names translate to Jinja's own spellings:
        # unexpected VarEnd is an unexpected end of template, a trailing
        # token is "chunk after expression", and a lexer char error
        # carries its offset (with Jinja's line-1 suffix at offset 0).
        return that_index_error("Task failed: Syntax error in expression: #{jinja_syntax_detail(ex.raw_message, conditions[current_index]?.try(&.as_s?) || "")}", current_index)
      rescue ex : RenderExpressionError | VariableSubstitutor::TemplateSyntaxError
        # A `{% do %}` tag inside a variable the `that:` item reads is a
        # compile-time syntax error in ansible: the task fails cleanly
        # with that message instead of the process dying (issue #322).
        return that_index_error("Task failed: #{render_error_detail(ex)}", current_index)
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
        return that_index_error("Task failed: #{ex.message}", current_index,
          conditions[current_index]?.try(&.as_s?))
      end

      failing ? failure_result(failing, failing_idx) : nil
    end

    # A filter that RAN and raised inside a `that:` item: a built-in/
    # role-local filter's own failure keeps the plugin wrapper real
    # prints ("Task failed: The filter plugin '...' failed: ...",
    # live-verified vs 2.21.6), while a bare runtime failure is
    # conditional-evaluation wording (live-verified).
    private def filter_failure_result(ex : VariableSubstitutor::FilterEngine::FilterFailureError, current_index : Int32) : ActionResult
      if ex.message.try(&.starts_with?("The filter plugin '"))
        that_index_error("Task failed: #{ex.message}", current_index)
      else
        that_index_error("Task failed: Error while evaluating conditional: #{ex.message}", current_index)
      end
    end

    # The Jinja-spelling translation of an engine parse detail, keyed on
    # the raw item's own shape (see the rescue above).
    private def jinja_syntax_detail(detail : String, raw : String) : String
      case detail
      when "unexpected token VarEnd"
        raw.includes?("(") && !raw.includes?(")") ? "unexpected end of template, expected ')'." : "unexpected 'end of template'"
      when /^unclosed/
        "unexpected char \"'\" at 0\n  line 1"
      when "unexpected token after expression"
        raw.rstrip.ends_with?(")") && raw.count("(") < raw.count(")") ? "unexpected ')'" : "chunk after expression"
      when /^unexpected character (.+)\z/
        bad_char_detail($1, raw)
      when /^expected test name after 'is'/
        "unexpected end of template, expected 'name'."
      when /^expected "(.+?)", got ".*"/
        unexpected_token_detail($1)
      when /^unexpected "(.*)"\z/
        %(unexpected '#{$1}')
      else
        detail
      end
    end

    private def bad_char_detail(ch : String, raw : String) : String
      at = jinja_bad_char_offset(raw, ch)
      at.zero? ? "unexpected char #{ch} at 0\n  line 1" : "unexpected char #{ch} at #{at}"
    end

    private def unexpected_token_detail(tok : String) : String
      if tok == "}}" || tok == "}"
        "unexpected end of template, expected ')'."
      elsif tok == ")"
        "unexpected ')'"
      else
        %(unexpected '#{tok}')
      end
    end

    # The offset Jinja's lexer reports for a bad character: the first
    # occurrence outside a string literal (a quote in the text is what
    # makes Jinja append its line-1 suffix at offset 0 - the unterminated
    # string probe).
    private def jinja_bad_char_offset(raw : String, quoted_ch : String) : Int32
      ch = quoted_ch.strip("'\"")
      return 0 if ch.empty?
      in_squote = false
      in_dquote = false
      raw.each_char_with_index do |cur, idx|
        if cur == '\'' && !in_dquote
          in_squote = !in_squote
        elsif cur == '"' && !in_squote
          in_dquote = !in_dquote
        elsif cur.to_s == ch && !in_squote && !in_dquote
          return idx
        end
      end
      raw.index(ch) || 0
    end

    # A RenderExpressionError may arrive with the "Error rendering
    # expression: " prefix already attached (the operand/ordering arms of
    # evaluate_that add it); the conditional evaluator's own raises carry
    # the bare Python TypeError text, which real assert prefixes the same
    # way as when: does (live-verified vs 2.21.6: `that: "'x' in
    # my_none"` -> "Task failed: Error rendering expression: argument of
    # type 'NoneType' is not iterable").
    private def render_error_detail(ex : Exception) : String
      if ex.is_a?(RenderExpressionError) && !ex.message.to_s.starts_with?("Error rendering expression: ")
        "Error rendering expression: #{ex.message}"
      else
        ex.message || ""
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
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message)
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

    # The compile-time filter/test-name failure worded from the FAILING that:
    # item's own raw text, which is where real's delimiter sentence comes
    # from - the item is what Jinja compiled (issue #1907).
    private def expression_syntax_error_for(conditions : Array(JSON::Any), index : Int32, message : String?) : String
      ConditionalEvaluator.expression_syntax_error(message.to_s, conditions[index]?.try(&.as_s?) || "")
    end

    # The decoded native value behind a marked/container `that:` item, or
    # nil for a plain string item. A native string (impossible from the
    # parser wire, kept for direct invocations) is not native here.
    private def native_that_value(item : JSON::Any) : JSON::Any?
      return nil if item.as_s?
      item
    end

    # A whole-template item (`that: "{{ mylist }}"`): real resolves it to
    # the container BEFORE validation (its action's finalize_task_arg), so
    # a list result replaces the item list whole - a string result is then
    # refused by the trust check as an untrusted expression, and a
    # non-string scalar becomes that scalar's own condition. Returns the
    # substituted text for the scalar/string shapes, or nil to fall back
    # to the ordinary per-item substitution (which keeps the templated
    # item's raw text as its `assertion:`).
    private def whole_template_substituted(condition : String, substitutor : VarSubstitutor) : String?
      return nil unless ConditionalEvaluator.all_template_conditional?(condition.strip)
      expr = condition.strip[2..-3].strip
      begin
        substitutor.check_strict_undefined(expr)
      rescue ex : UndefinedVariableError
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message)
      end
      value = begin
        substitutor.evaluate_structured_strict(expr)
      rescue
        return nil
      end
      return nil unless value
      whole_template_value_text(value, expr)
    end

    # The condition text a whole-template item renders to: a container is
    # refused as untrusted, a variable's stored string carries its
    # trusted tag into the expression compile (real passes
    # `that: "{{ condstr }}"` where condstr is "x == 5") while a literal
    # produced by the template itself (`{{ 'x == 5' }}`) does not
    # (live-verified vs 2.21.6), and a scalar becomes its own condition.
    private def whole_template_value_text(value : JSON::Any, expr : String) : String?
      case raw = value.raw
      when Hash, Array
        raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
      when String
        if expr.starts_with?("'") || expr.starts_with?("\"")
          raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
        end
        raw
      when Nil
        raise ConditionalEvaluator::ConditionalBooleanError.new(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE)
      when Bool
        raw ? "True" : "False"
      when Int64
        raw.to_s
      when Float64
        raw.to_s
      end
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
      ConditionalEvaluator.evaluate(substituted, @vars, strict: true, raise_undefined: true)
    rescue ex : PlusMinusOperandError
      raise RenderExpressionError.new("Error rendering expression: #{ex.message}")
    rescue ex : ConditionalEvaluator::OrderingTypeError
      raise RenderExpressionError.new("Error rendering expression: #{ex.message}")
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
      extra = {"assertion" => assertion, "evaluated_to" => JSON::Any.new(false)}
      extra["_ansible_error_detail_plain"] = JSON::Any.new("Unknown error.") if empty_fail_msg
      # Real assert tags the FAILURE result _ansible_verbose_always too
      # (its action sets it once up front for any non-quiet run), so
      # the default callback dumps the failed assertion pretty-printed
      # - 4-space indent, sorted keys (live-verified against 2.19.11).
      unless true?(@params["quiet"]?)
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
    # ansible-core 2.19.11).
    private def success_result : ActionResult
      success_msg = msg_argument("success_msg") || "All assertions passed"
      extra = if true?(@params["quiet"]?)
                {"_ansible_quiet" => JSON::Any.new(true)}
              else
                {"_ansible_verbose_always" => JSON::Any.new(true)}
              end
      # Ansible's registered assert success runs changed, msg, failed
      # (live-verified vs 2.19.11 via `{{ r | to_json }}`).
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
        parsed = JSON.parse(raw[Krikri::NATIVE_TYPED_PREFIX.size..]) rescue nil
        if parsed
          return parsed.as_s? || parsed
        end
      end
      raw
    end

    private def true?(value : String?, default : Bool = false) : Bool
      return default unless value
      ["true", "yes", "1", "on"].includes?(value.downcase)
    end
  end
end
