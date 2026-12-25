#!/usr/bin/env crystal

require "json"
require "../src/krikri/base_plugin"
require "../src/krikri/conditional_evaluator"
require "../src/krikri/variable_substitutor"
require "../src/krikri/param_sentinels"
# jinja_filters.cr registers the engine's custom test/filter library
# (`regex`, `version`, etc, via `the Jinja engine.test`/`the Jinja engine.filter` at
# top-level require time) into the process-wide the Jinja engine default
# library. The main engine binary pulls this in transitively via
# template_action_plugin.cr, so `when:`/`changed_when:`/etc conditions
# (evaluated inside that same process) see every registered test - but
# `assert:` compiles as its OWN standalone plugin binary (per this
# codebase's one-binary-per-module architecture) and evaluates its
# `that:` conditions through the exact same ConditionalEvaluator ->
# engine delegation fallback WITHOUT ever linking this file in, so an
# `is regex(...)`/`is version(...)`/etc test inside `that:` silently
# rendered to something other than the literal "True" and the
# assertion failed even for a condition that was actually true. Found
# via robertdebock.hashicorp's own assert.yml: `item.name is
# regex('^(consul|...|vault).*')`.
require "../src/krikri/krikri_jinja_filters"

module Krikri
  # assert plugin (ansible.builtin.assert) - fails (or passes) based on a
  # list of `that:` conditions, for role pre-flight validation.
  #
  # Implemented as a plain module rather than the control-node-only action
  # plugin Ansible uses (and this entry originally scoped): `that:`
  # conditions only ever reference variables already resolved into @vars
  # (the same full vars_context every other plugin's `params` were already
  # substituted against before this process was even started) - there's no
  # filesystem/network access or controller-vs-target distinction to make,
  # so there's nothing an action plugin buys here that a plain module
  # doesn't already have. Runs and evaluates identically under check mode
  # (Ansible does the same - the verdict doesn't depend on any state
  # change), never reports changed.
  #
  # Verified against `ansible-playbook` (not assumed from
  # `ansible-doc`): evaluation stops at the *first* failing condition
  # (conditions are not aggregated), the failed result includes the raw
  # (unsubstituted) `assertion` text and `evaluated_to: false`, the default
  # fail/success messages are exactly `"Assertion failed"` /
  # `"All assertions passed"`, and `msg:` is a real, still-working alias
  # for `fail_msg:` (renamed in Ansible 2.7, alias kept for compat).
  #
  # `quiet:` (bool, default false - the only other documented option) is
  # display-only: with `quiet: true` a PASSING assert still carries
  # `msg` in its result/registered var (live-verified - the registered
  # var is exactly {changed, failed, msg} either way), but the success
  # message is not printed by the task-result display. A FAILING assert
  # reports msg/assertion/evaluated_to identically with or without
  # `quiet:`. Implemented by tagging a quiet success result with the
  # private `_ansible_quiet: true` key (the same convention
  # Ansible's own `_ansible_verbose_always` inverse uses; private
  # `_ansible_*` keys are stripped before register, so the registered
  # var shape stays identical to Ansible's).
  #
  # This standalone binary mirrors AssertActionPlugin's type, empty,
  # syntax and message validation (live-verified vs ansible-core 2.21.6):
  # a missing `that:` reports "missing required arguments: that", a
  # non-string item reports "Conditional expressions must be strings.",
  # an empty/null item reports the empty-conditional wording, a bare
  # bool item is the bool itself, the `msg` alias folds into `fail_msg`
  # (alias wins), and a non-string/list `fail_msg`/`success_msg` fails
  # with Ansible's str_or_list_of_str wrapped TypeError before any
  # condition runs.
  class AssertPlugin < BasePlugin
    # ansible.builtin.assert's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.assert). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[quiet]
    end

    NON_STRING_CONDITIONAL_MESSAGE = "Conditional expressions must be strings."

    def execute : PluginResult
      that_json = @params["that"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required arguments: that") unless that_json
      if (msg = str_or_list_error_message)
        return PluginResult.new(changed: false, failed: true, msg: msg)
      end
      validate_bool_params!

      conditions = decode_that_items(that_json)
      substitutor = VarSubstitutor.new(vars: @vars, host_name: @host.name)
      begin
        if (whole = whole_that_list_item(conditions, substitutor))
          conditions = whole
        end
      rescue ex : ConditionalEvaluator::UndefinedVariableError
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: Error while evaluating conditional: #{ex.message}")
      end

      failing = nil.as(JSON::Any?)
      begin
        conditions.each do |item|
          verdict = evaluate_one_item(item, substitutor) { |gate_msg| return PluginResult.new(changed: false, failed: true, msg: gate_msg) }
          unless verdict
            failing = item
            break
          end
        end
      rescue ex : ConditionalEvaluator::UndefinedVariableError
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: Error while evaluating conditional: #{ex.message}")
      rescue ex : KrikriJinja::TemplateError
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: Syntax error in expression: #{ex.raw_message}")
      rescue ex : ConditionalEvaluator::ConditionalBooleanError
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: #{ex.message}")
      rescue ex : ConditionalEvaluator::TemplateDelimiterError | ConditionalEvaluator::UntrustedExpressionError | Krikri::LookupPluginError | FilterPluginError | TestPluginError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | RenderExpressionError | VariableSubstitutor::TemplateSyntaxError
        return PluginResult.new(changed: false, failed: true,
          msg: "Task failed: #{ex.message}")
      end

      failing ? failure_result(failing) : success_result
    end

    private def failure_result(failing : JSON::Any) : PluginResult
      fail_msg = msg_argument("msg") || msg_argument("fail_msg") || "Assertion failed"
      # An empty fail_msg ("" or []) refills to real's Unknown error brief.
      if (fail_msg.is_a?(String) && fail_msg.empty?) ||
         (fail_msg.is_a?(JSON::Any) && fail_msg.raw.is_a?(Array) && fail_msg.as_a.empty?)
        fail_msg = "Task failed: Action failed: Unknown error."
      end
      assertion = failing.raw.is_a?(Bool) ? failing : JSON::Any.new(failing.as_s)
      PluginResult.new(changed: false, failed: true, msg: fail_msg.is_a?(String) ? fail_msg : "", native_msg: fail_msg.is_a?(String) ? nil : fail_msg, assertion: assertion, evaluated_to: false)
    end

    private def success_result : PluginResult
      success_msg = msg_argument("success_msg") || "All assertions passed"
      # Ansible's registered assert success runs changed, msg, failed
      # (live-verified vs 2.19.11 via `{{ r | to_json }}`) - mirrors
      # AssertActionPlugin's key_order.
      msg_text = success_msg.is_a?(String) ? success_msg : ""
      native = success_msg.is_a?(String) ? nil : success_msg
      if true?(@params["quiet"]?)
        PluginResult.new(changed: false, failed: false, msg: msg_text, native_msg: native, _ansible_quiet: true, key_order: ["changed", "msg"])
      else
        PluginResult.new(changed: false, failed: false, msg: msg_text, native_msg: native, key_order: ["changed", "msg"])
      end
    end

    # One `that:` item's verdict via the native gate (see
    # native_item_gate) and the string evaluation. Yields the failure
    # msg for the gate's error shapes.
    private def evaluate_one_item(item : JSON::Any, substitutor : VarSubstitutor, &) : Bool
      gated = native_item_gate(item) { |gate_msg| yield gate_msg }
      return true if gated == :pass && native_that_value(item)
      return false if gated == :fail
      condition = item.as_s
      reject_unsafe_conditional(condition)
      reject_multi_span(condition, substitutor)
      reject_delimiter(condition)
      substituted = whole_template_substituted(condition, substitutor) || substitutor.substitute(condition)
      evaluate_that(substituted, condition)
    end

    # The native-item gate for one `that:` item (see decode_that_items):
    # a bool is the bool itself, null/empty is real's empty-conditional
    # failure, and every other non-string type is real's must-be-strings
    # failure - all live-verified vs 2.21.6. Yields the failure PluginResult
    # msg for the error shapes; otherwise :pass or :fail (false bool).
    private def native_item_gate(item : JSON::Any, &) : Symbol
      if (native = native_that_value(item))
        case raw = native.raw
        when Bool
          return raw ? :pass : :fail
        when Nil
          yield "Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}"
        else
          yield "Task failed: #{NON_STRING_CONDITIONAL_MESSAGE}"
        end
      elsif item.as_s.strip.empty?
        yield "Task failed: #{ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE}"
      else
        :pass
      end
    end

    # A `that:` wire that is not an array is still ONE condition: ansible
    # wraps a non-list `that` (`that = [that]`) rather than rejecting it, so
    # a bare string - a free-form `assert: that=...` task arg reaching the
    # plugin unwrapped - must be evaluated, never raise a decode exception
    # out of the module (issue #2919).
    private def decode_that_items(that_json : String) : Array(JSON::Any)
      decode_that_wire(that_json).map do |item|
        text = item.as_s?
        next item unless text
        if (scalar = Krikri.non_string_member_scalar(text))
          scalar
        elsif text.starts_with?("[") || text.starts_with?("{")
          begin
            JSON.parse(text)
          rescue JSON::ParseException
            JSON::Any.new(text)
          end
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

    private def native_that_value(item : JSON::Any) : JSON::Any?
      return nil if item.as_s?
      item
    end

    private def whole_that_list_item(conditions : Array(JSON::Any), substitutor : VarSubstitutor) : Array(JSON::Any)?
      return nil unless conditions.size == 1
      text = conditions[0].as_s? || return nil
      stripped = text.strip
      return nil unless ConditionalEvaluator.all_template_conditional?(stripped)
      expr = stripped[2..-3].strip
      value = begin
        substitutor.check_strict_undefined(expr)
        substitutor.evaluate_structured_strict(expr)
      rescue ex : UndefinedVariableError
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message)
      rescue
        return nil
      end
      return nil unless value && value.raw.is_a?(Array)
      value.raw.as(Array(JSON::Any))
    end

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

    # An `!unsafe`-tagged `that:` item is untrusted expression text:
    # ansible-core's templating trust check refuses it before compiling
    # or rendering it (issue #2949). A tagged non-string scalar follows
    # the native gate instead.
    private def reject_unsafe_conditional(condition : String) : Nil
      if ConditionalEvaluator.untrusted_conditional?("that", condition, @vars)
        raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
      end
    end

    private def reject_multi_span(condition : String, substitutor : VarSubstitutor) : Nil
      return unless ConditionalEvaluator.multi_span_template_conditional?(condition)
      begin
        substitutor.substitute(condition, strict: true)
      rescue ex : UndefinedVariableError
        raise ConditionalEvaluator::UndefinedVariableError.new(ex.message)
      end
      raise ConditionalEvaluator::UntrustedExpressionError.new(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
    end

    private def reject_delimiter(condition : String) : Nil
      if delimiter = ConditionalEvaluator.template_delimiter_error(condition)
        raise ConditionalEvaluator::TemplateDelimiterError.new(delimiter)
      end
    end

    private def evaluate_that(substituted : String, raw : String) : Bool
      # A whole-template item (`{{ my_param | int > 100 }}`) renders
      # before it compiles: parsing the raw text would die on the
      # delimiters where real evaluates the rendered value
      # (live-verified vs 2.21.6) - the same guard the action plugin
      # carries.
      KrikriJinja.parse_expression(raw) unless ConditionalEvaluator.all_template_conditional?(raw.strip)
      ConditionalEvaluator.evaluate(substituted, @vars, strict: true, raise_undefined: true)
    rescue ex : PlusMinusOperandError
      raise RenderExpressionError.new("Error rendering expression: #{ex.message}")
    rescue ex : ConditionalEvaluator::OrderingTypeError
      raise RenderExpressionError.new("Error rendering expression: #{ex.message}")
    end

    private def str_or_list_error_message : String?
      [{"fail_msg", msg_argument("fail_msg")}, {"success_msg", msg_argument("success_msg")}].each do |key, value|
        next if value.nil? || (value.is_a?(String) && value.empty?)
        bad_type = msg_bad_type(value)
        next unless bad_type
        return "argument '#{key}' is of type #{bad_type} and we were unable to convert to str_or_list_of_str: a string or list of strings is required"
      end
      nil
    end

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

    private def msg_argument(key : String) : String | JSON::Any?
      raw = @params[key]? || return nil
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

input = STDIN.gets_to_end
config = JSON.parse(input)

# Rebuild this process' unsafe-name/text registries from the config's
# serialized snapshot (see build_plugin_config) BEFORE evaluation: an
# `async:` task runs this binary in a detached process whose registries
# start empty, which would leave the re-render gates inside
# ConditionalEvaluator blind to hostile module results. No-op when the
# config carries no snapshot (manual invocation).
Krikri::VarSubstitutor.hydrate_unsafe_registry_from_config(config)

plugin = Krikri::AssertPlugin.new(config)
plugin.run
