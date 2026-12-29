require "json"
require "../unsafe_values"
require "../base_action_plugin"
require "../param_sentinels"
require "../variable_substitutor"
require "../task_executor/result_display"
require "../variable_substitutor/variable_lookup"
require "../template_syntax_error_text"
require "../unknown_filter"
require "../conditional_evaluator"
require "../jinja_syntax_text"

module Krikri
  # debug: (ansible.builtin.debug) as a controller-side action plugin -
  # ported verbatim from plugins/debug.cr (this and assert: were the
  # only two plugins that ever read the full vars context in-process,
  # which is why the removed NEEDS_FULL_VARS branch in
  # build_plugin_config existed - issue #3470).
  # ansible-core's own debug module has always been action-plugin-only
  # (action/debug.py) - it never had a target-side module at all, so
  # running it as a real remote plugin binary here was itself a
  # divergence from Ansible's own architecture, not just a missed
  # optimization. plugins/debug.cr is kept as a real, working binary for
  # `--async`/manual invocation, but the normal task-execution path never
  # reaches it anymore.
  class DebugActionPlugin < ActionPlugin
    # One replaced undefined per ansible's marker behavior (see
    # #render_lazy_templates and JinjaRenderer#evaluate_value_with_undefined_markers!):
    # its message and, for a leaf inside a looked-up variable, that leaf's
    # own definition Origin. The result carries these for the warning
    # block; an expression's own markers leave the Origin nil because the
    # display resolves the `var:` argument's token for them, exactly as
    # real's evaluate_expression does.
    @leaf_errors = [] of Tuple(String, String?)

    def execute : ActionResult
      msg = @params["msg"]?
      var_name = @params["var"]?

      # Ansible's own debug action takes the var: branch only when the
      # argument is PYTHON-TRUTHY (its `if raw_var_arg := new_module_args
      # ['var']` check), so a null var - a bare `var:` with no value, or
      # a block-tag template that rendered nothing and is therefore None,
      # both of which ride this wire as NONE_SENTINEL - and an empty
      # `var: ""` all fall through to the msg side and print debug's
      # "Hello world!" default (live-verified vs 2.21.6). Without this,
      # the sentinel itself became the result KEY and printed as an
      # undefined-variable marker.
      var_name = nil if var_name.try { |v| v.empty? || v == Krikri::NONE_SENTINEL }

      # A natively typed msg (literal YAML number/bool, or a whole-span
      # `{{ expr }}` evaluated structurally) arrives JSON-encoded behind the
      # NATIVE_TYPED_PREFIX - Ansible keeps that exact type in the result.
      native_msg = native_typed_msg(msg)
      if native_msg
        msg = native_msg.as_s? || (native_msg.raw.nil? ? "" : Krikri.encode_native_wire_json(native_msg))
      end

      # msg and var are mutually exclusive in Ansible.builtin.debug -
      # but that check (like every other option check) belongs to the
      # action plugin's own argument-spec validation, which runs on the
      # controller BEFORE this plugin is reached: ArgspecValidator's debug
      # entry carries the (msg, var) mutually-exclusive pair and the real
      # message ("parameters are mutually exclusive: msg|var",
      # live-verified vs 2.19.11), reported with the action-level chain
      # and the callback result's msg-only dump.

      required_verbosity = verbosity_level(@params["verbosity"]?)
      current_verbosity = @verbosity

      if current_verbosity < required_verbosity
        # Ansible's registered result for a verbosity-skipped debug
        # carries skipped (and skip_reason) but NO msg key at all (live:
        # podman-diff debug_edge_cases D3 - a follow-up
        # `d3.msg | default('none')` prints 'none' on real). The old
        # msg: "skipped" leaked into the registered var.
        # Real's below-threshold branch also records the reason, which its
        # callback prints in the -v skip line (the standard skip keys are
        # filtered out before the dump but skipped_reason is not).
        return ActionResult.final(result_json(changed: false, failed: false, msg: "",
          extra: {"skipped" => JSON::Any.new(true), "skipped_reason" => JSON::Any.new("Verbosity threshold not met.")}))
      end

      # Ansible.builtin.debug documents msg as defaulting to
      # "Hello world!" and prints it for a bare `debug:` task (verified
      # against ansible-core 2.19.4). This is the copy that actually runs
      # for a normal debug task - plugins/debug.cr carries the same
      # default for --async/manual invocation.
      msg = "Hello world!" unless msg || var_name

      unless msg || var_name
        return ActionResult.final(result_json(changed: false, failed: true, msg: "msg or var parameter required"))
      end

      # Real debug's var: result carries the value under the VARIABLE
      # NAME key, not under msg (live: podman-diff debug_edge_cases
      # D1/D4 - `d1.msg` is undefined on real, `d1[varname]` is the
      # value). An unresolvable var: name maps to the literal string
      # "VARIABLE IS NOT DEFINED!" under that same key and the task
      # still SUCCEEDS. _ansible_verbose_always keeps the display dump
      # unconditional (see ResultDisplay's empty-msg branch).
      return debug_var(var_name) if var_name

      # This action's own wire result runs msg, failed, changed (the
      # insertion order originally captured vs 2.19.11), which 2.21's
      # ResultShape field-led restack exports as changed, failed, msg on
      # register (live-verified vs 2.21.6 via `{{ r | to_json }}`); an
      # explicitly empty msg stays in that dict (`"msg": ""`) - its
      # exit_json emits the msg key even when the caller passed "" - so the
      # empty key must reach the dump, both for the loop-item and the
      # non-loop case. A NULL msg is the one shape that drops the key
      # entirely: 2.21's UnifiedTaskResult exports msg only when non-None
      # (live-verified vs 2.21.6: both a YAML `msg:` null literal and a
      # templated null register as {changed, failed} with no msg).
      if msg == Krikri::NONE_SENTINEL ||
         ((typed_null = native_msg) && typed_null.raw.nil?)
        return ActionResult.final(JSON.parse({
          "changed"                 => false,
          "failed"                  => false,
          "_ansible_verbose_always" => true,
        }.to_json))
      end
      final = result_json(false, false, msg.to_s, {"_ansible_verbose_always" => JSON::Any.new(true)},
        key_order: ["msg", "failed", "changed"], include_empty_msg: true)
      if (typed = native_msg) && typed.as_s?.nil?
        return ActionResult.final(JSON::Any.new({
          "changed"                 => JSON::Any.new(false),
          "failed"                  => JSON::Any.new(false),
          "msg"                     => typed,
          "_ansible_verbose_always" => JSON::Any.new(true),
        }))
      end
      ActionResult.final(final)
    end

    # The decoded value behind a NATIVE_TYPED_PREFIX `msg`, or nil for an
    # ordinary string one (or an unparsable payload, which Ansible would
    # never produce - the prefix is only ever written by this engine).
    private def native_typed_msg(msg : String?) : JSON::Any?
      return nil unless msg && msg.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      Krikri.decode_native_wire_json(msg[Krikri::NATIVE_TYPED_PREFIX.size..]) rescue nil
    end

    # The task's own `verbosity:` threshold. Ansible's spec types it 'int' and
    # a bool IS an int in Python, so a natively-typed `verbosity: true` is 1
    # (the task then skips unless -v) and `false` is 0. The demoted wire
    # text is the only signal left by the time the plugin runs - a QUOTED
    # "true" is rejected by the spec check upstream and never gets here.
    private def verbosity_level(value : String?) : Int32
      return 0 unless value
      # A natively-typed bool literal demotes to Python str() text
      # ("True"/"False" - see non_string_param_text); the int-typed spec
      # converts the native bool to 1/0 either way.
      return 1 if value == "true" || value == "True"
      return 0 if value == "false" || value == "False"
      value.to_i? || 0
    end

    # Whether finalizing *raw* produces a string ansible's expression
    # evaluator would refuse as untrusted, plus the Origin real blames when
    # that string was built by a VARIABLE's own template (a bare reference to
    # a plain value is trusted; `a: "{{ b }}"` inherits b's trust, while
    # `a: "{{ 'x' }}"` renders to a fresh string). Every other template shape
    # constructs its text in the argument itself, so the caller keeps the
    # var: value as the Origin.
    private def var_template_untrusted(raw : String) : {Bool, String?}
      return {false, nil} unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
      if match = raw.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/)
        return untrusted_var_value_chain(match[1])
      end
      {true, nil}
    end

    # Follow a variable's stored value through bare references only. An
    # execution-resolved root (registered result, set_fact, fact) is
    # AnsibleUnsafe, so templating it yields untrusted text (live-verified vs
    # 2.21.6: `var: "{{ r.stdout }}"` fails while a bare `var: r.stdout`
    # succeeds). A value that is itself one bare reference inherits its
    # target's verdict; any other template text builds a fresh string and is
    # blamed on that value's own definition.
    private def untrusted_var_value_chain(name : String) : {Bool, String?}
      return {true, nil} if VarSubstitutor.unsafe_root?(@vars, name)
      value = @vars[name]?
      text = value.try(&.as_s?)
      return {false, nil} unless text
      return {false, nil} unless text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
      if match = text.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/)
        return untrusted_var_value_chain(match[1])
      end
      {true, VarSubstitutor.published_var_origin(@host.name, name)}
    end

    private def untrusted_var_failure(value_origin : String?) : ActionResult
      result = ActionResult.crash_failure("#{Krikri::DEBUG_VAR_EXPRESSION_PREFIX}#{ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE}")
      if value_origin && (hash = result.final_result.try(&.as_h?))
        hash["_ansible_debug_untrusted_origin"] = JSON::Any.new(value_origin)
      end
      result
    end

    private def debug_var(var_name : String) : ActionResult
      VarSubstitutor.reset_failing_span
      begin
        debug_var_body(var_name)
      ensure
        VarSubstitutor.reset_failing_span
      end
    end

    private def debug_var_body(var_name : String) : ActionResult
      @leaf_errors.clear
      # ansible's task-arg finalizer templates `var:` before the action runs,
      # but only a bare reference to a trusted variable (or a literal) keeps
      # the result trusted. Anything the template BUILDS - a literal in the
      # expression (`{{ 'foo' }}`), a filter's result (`{{ foo | upper }}`),
      # a variable whose own value is itself a template - is a fresh string
      # carrying no trusted tag, so evaluate_expression refuses it. The
      # executor already templated the argument (and would have raised the
      # "Finalization of task args" error for an undefined reference), so
      # the raw text is only needed to recover that trust distinction.
      if raw_var = @params["_ansible_debug_raw_var"]?
        untrusted, value_origin = var_template_untrusted(raw_var)
        if untrusted
          return untrusted_var_failure(value_origin)
        end
      end
      var_value = begin
        VariableSubstitutor::VariableLookup.new(@vars).resolve(var_name)
      rescue ex : RenderExpressionError | Krikri::PythonLookupRunner::LookupError | Krikri::LookupPluginError | Krikri::FilterPluginError | Krikri::TestPluginError
        return expression_failure_result(ex, var_name)
      end
      # ansible-core decides what `var:` MEANS by evaluating its raw text as
      # a Jinja EXPRESSION (action/debug.py: evaluate_expression(
      # raw_var_arg)), not by looking the text up as a variable name.
      # hurricanehrndz.sssd's `var: MOLECULE_TESTRUN|default(false)` is a
      # filter chain, so real debug resolves it to false while krikri
      # reported the whole chain as an undefined NAME (issue #970). The
      # bare name/dotted/bracket lookup stays FIRST, since that is what the
      # overwhelming majority of `var:` uses are and its unsafe/lazy-render
      # handling below depends on having resolved a real variable.
      unless var_value
        begin
          # The strict-undefined probe names the undefined a WHOLE-value
          # result would print as its marker: a chain over an undefined name
          # renders to an empty string in the lenient evaluation there
          # (`nosuch|upper` would print "" instead of real's inline marker),
          # and a `mandatory` chain fails the task. Skipped for an
          # expression that runs a lookup, so the probe's own second
          # evaluation can never re-run a command.
          undefined_msg = nil
          unless var_name.includes?("lookup(") || var_name.includes?("query(")
            undefined_msg = Krikri.strict_undefined_probe_message(var_name, @vars)
          end
          # The evaluation runs under ansible's replacing marker behavior:
          # an undefined inside the expression's containers becomes the
          # inline marker instead of failing, and every marker's message
          # rides the result for the warning block (see #leaf_errors).
          # `debug: var:` evaluates its raw text through ansible's
          # evaluate_expression(), which uses vanilla Jinja string-literal
          # decoding (unlike inline task-param templating): a quoted `\\q`
          # decodes to `\q` before the filter sees it (issue #3609).
          renderer = VariableSubstitutor::JinjaRenderer.new(@vars, decode: true)
          errors_before = @leaf_errors.size
          marker_trip = false
          marked = begin
            renderer.evaluate_value_with_undefined_markers!(var_name, @leaf_errors)
          rescue ex : KrikriJinja::TemplateError
            # A consumed undefined inside the expression is ansible's
            # MARKER, not a failure: real routes its UndefinedMarker to the
            # replacing behavior, so `nosuch + 1` prints the marker while a
            # non-undefined runtime failure (a filter plugin's own raise, a
            # division by zero) still fails the task.
            raise ex unless ex.kind == KrikriJinja::ErrorKind::Undefined
            marker_trip = true
            message = Krikri.jinja_attribute_miss_wording(ex)
            message = undefined_msg || Krikri.strict_undefined_message(var_name, @vars) if message.empty?
            origin = marker_trip_origin(var_name, message, prefer_direct: true)
            @leaf_errors << {message, origin}
            JSON::Any.new("<< error #{@leaf_errors.size} - #{message} >>")
          end
          if !marker_trip && (marked_text = marked.as_s?) && marked_text.starts_with?("<< error ")
            index = errors_before
            while index < @leaf_errors.size
              msg, origin = @leaf_errors[index]
              if origin.nil? && (filled = marker_trip_origin(var_name, msg))
                @leaf_errors[index] = {msg, filled}
              end
              index += 1
            end
          end
          # The probe's message is the one real prints only when the whole
          # expression resolves to nothing (`nosuch`, `nosuch|upper`, a
          # `d.nope` miss); a container that still has a shape keeps its
          # structure and every leaf's own marker instead (live-verified vs
          # 2.21.6: `var: "[a]"` is a one-element list holding the marker),
          # and a dict literal's undefined KEY beats both because keys
          # evaluate before values (`{a: zzz}` reports 'a', not 'zzz').
          if undefined_msg && !marker_trip
            if marked.raw.is_a?(Array) || marked.raw.is_a?(Hash)
              var_value = marked
            elsif (renderer.undefined_dict_literal_key?(var_name) ||
                  (@leaf_errors.size > errors_before && !@leaf_errors[errors_before][1].nil?)) &&
                  (marked_text = marked.as_s?) && marked_text.starts_with?("<< error ")
              var_value = marked
            else
              @leaf_errors.pop(@leaf_errors.size - errors_before)
              return undefined_var_result(var_name, undefined_msg)
            end
          else
            var_value = marked
          end
        rescue ex : Exception
          # A `var` expression that raises (division by zero, a failing
          # filter such as mandatory) fails the task in real debug with
          # this framing rather than printing a marker. It is an uncaught
          # exception out of the action plugin, so real's fatal msg carries
          # its "Task failed: " wrapper and the [ERROR] block is the
          # action-level two-segment chain.
          return expression_failure_result(ex, var_name)
        end
      end
      unless var_value
        return undefined_var_result(var_name, undefined_var_message(var_name))
      end

      # A `var:` expression whose whole value is the Omit singleton can
      # never be carried in a result: real's engine raises
      # AnsibleValueOmittedError out of evaluate_expression, debug's action
      # catches it and stores Python's repr of Omit ("<<Omit>>") under the
      # variable-name key, warning that a placeholder was used instead
      # (action/debug.py; live-verified vs 2.21.6: `debug: var=omit` prints
      # "omit": "<<Omit>>" plus that [WARNING]).
      if var_value.try(&.as_s?) == Krikri::OMIT_SENTINEL
        return debug_omitted_result(var_name)
      end

      # Real debug's var: templates the looked-up value through the
      # Templar (action/debug.py: self._templar.template(...)), so a
      # LAZY var - a play/role `vars:` entry whose own value is an
      # unrendered `{{ ... }}` chain (folded-scalar `expected_ips: >-`
      # wrapping `map('extract', hostvars, ...)` is the real-world
      # shape) - is rendered at debug time, and a templating error
      # inside it (extract on a missing hostvars attribute, a
      # strict-mode undefined reference, ...) fails the task exactly
      # like Ansible aborting the play. This path used to stop at
      # the raw lookup and print the unrendered template string as the
      # "value", letting bad-inventory playbooks run on with an ok:.
      # Unsafe gate (VarSubstitutor.unsafe_root?): a var resolved through an
      # execution-resolved root (registered result / set_fact / fact) is
      # AnsibleUnsafe in ansible-core - printed verbatim, never
      # re-templated. Without this, `debug: var=r.stdout` on a hostile
      # module result whose text looks like a template executed the
      # template on the controller.
      unsafe = VarSubstitutor.unsafe_root?(@vars, var_name)

      if !unsafe && var_value.as_s? == "undefined" && (stored = @vars[var_name]?.try(&.as_s?)) &&
         stored.includes?("{{") && VarSubstitutor.single_top_level_span?(stored.strip)
        expression = VarSubstitutor.whole_span_expression(stored.strip)
        temp_errors = [] of Tuple(String, String?)
        candidate = begin
          VariableSubstitutor::JinjaRenderer.new(@vars)
            .evaluate_value_with_undefined_markers!(expression, temp_errors)
        rescue
          nil
        end
        if candidate && candidate.as_s? != "undefined"
          temp_errors = temp_errors.map do |(text, found_at)|
            if found_at.nil? && (filled = marker_trip_origin(stored, text))
              {text, filled}
            else
              {text, found_at}
            end
          end
          @leaf_errors.concat(temp_errors)
          var_value = candidate
        end
      end

      begin
        rendered = unsafe ? var_value : render_lazy_templates(var_value, var_name)
      rescue ex : VariableSubstitutor::TemplateSyntaxError
        # Ansible wraps a compile failure of the looked-up value in its
        # `var` expression framing (live-verified, issue #322), with the
        # failing value's own DEFINITION as a further cause segment - the
        # executor supplies that origin (see
        # shape_debug_var_expression_failure).
        return ActionResult.crash_failure("#{Krikri::DEBUG_VAR_EXPRESSION_PREFIX}#{ex.message}")
      rescue ex
        # Every other templating failure of the value - a missing lookup, a
        # deprecated filter, a failing test - reaches the same framing
        # (live-verified vs 2.21.6). An unresolvable filter or test NAME is
        # a Jinja compile failure there, so the Templar prefixes it with
        # "Syntax error in template: " even when the failing text lives in
        # the variable's own definition (live-verified vs 2.21.6); a
        # lookup's runtime failure keeps its bare wording.
        detail = ex.message || "templating var '#{var_name}' failed"
        if UnknownFilter.detail?(detail) || detail.starts_with?("No test named '")
          detail = TemplateSyntaxErrorText.wrap(detail)
        elsif !detail.starts_with?("Error rendering template:") &&
              !detail.starts_with?("The ") &&
              !detail.starts_with?("Syntax error") &&
              !detail.starts_with?("Encountered untrusted")
          detail = "Error rendering template: #{detail}"
        end
        return ActionResult.crash_failure("#{Krikri::DEBUG_VAR_EXPRESSION_PREFIX}#{detail}")
      end

      # A LAZY variable's own value can finalize to Omit too
      # (`lazy: "{{ omit }}"` read through `var: lazy`): real templates the
      # looked-up value before storing it, raises the same
      # AnsibleValueOmittedError and prints the same placeholder with the
      # `var:` argument's Origin (live-verified vs 2.21.6, issue #2858).
      if rendered.try(&.as_s?) == Krikri::OMIT_SENTINEL
        return debug_omitted_result(var_name)
      end

      # Real debug's Templar walks the looked-up value, revealing the
      # deprecated `skipped_reason` leaf an empty loop's aggregate carries
      # - the Origin is the `var:` argument's own value position (the
      # action plugin manager registers it around this dispatch), the
      # same one real's `evaluate_expression(raw_var_arg)` reports. See
      # ResultDisplay.emit_skipped_reason_deprecation.
      if Krikri::ResultDisplay.deprecated_skipped_reason_read?(rendered)
        Krikri::ResultDisplay.emit_skipped_reason_deprecation(VarSubstitutor.current_deprecation_origin("skipped_reason"))
      end

      # Real debug renders the resolved value as native JSON (a bool
      # stays `true`, an int `0`, an object nested) - live-verified
      # 2026-09-24: `debug: var=r.changed` prints `"r.changed": true`,
      # not a quoted string. Only the unresolvable case is a string.
      # The action's own wire debug var: result runs the VARIABLE-NAME
      # key, failed, changed (originally captured vs 2.19.11); 2.21's
      # ResultShape field-led restack exports changed, failed, ... then
      # the variable-name key on register (live-verified vs 2.21.6).
      # A stored date/datetime marker must render as JSON isoformat here
      # (real's debug var result holds the Python object, which the result
      # encoder serializes ISO), never the raw wire marker (issue #3626).
      rendered = Krikri.temporal_json_display(rendered) if rendered
      extra = {
        "_ansible_verbose_always" => JSON::Any.new(true),
        var_name                  => rendered,
      }
      marker_warning_list = marker_warnings
      unless marker_warning_list.empty?
        extra["warnings"] = JSON::Any.new(marker_warning_list.map { |warning| JSON::Any.new(warning) })
      end
      extra["_ansible_debug_var_errors"] = JSON::Any.new(@leaf_errors.map do |(error_msg, error_origin)|
        origin_json = error_origin ? JSON::Any.new(error_origin) : JSON::Any.new(nil)
        JSON::Any.new({"msg" => JSON::Any.new(error_msg), "origin" => origin_json})
      end)
      if origin = @params["_ansible_debug_var_origin"]?
        extra["_ansible_debug_var_origin"] = JSON::Any.new(origin)
      end

      ActionResult.final(result_json(false, false, "", extra, key_order: [var_name, "failed", "changed"]))
    end

    # Real's Omit placeholder result: the variable-name key carries
    # "<<Omit>>" and the [WARNING] naming the placeholder is emitted at
    # display time (see ResultDisplay.emit_debug_omit_warning), which is
    # where the run's stderr ordering puts every result warning. The
    # Origin rides the result because the task-param site that places it
    # is already popped by then.
    private def debug_omitted_result(var_name : String) : ActionResult
      extra = {
        "_ansible_verbose_always"    => JSON::Any.new(true),
        var_name                     => JSON::Any.new("<<Omit>>"),
        "_ansible_debug_var_omitted" => JSON::Any.new(true),
        "warnings"                   => JSON::Any.new([JSON::Any.new(OMIT_WARNING)]),
      }
      if origin = VarSubstitutor.current_deprecation_origin("omit")
        extra["_ansible_debug_var_omit_origin"] = JSON::Any.new(origin)
      end
      ActionResult.final(result_json(false, false, "", extra, key_order: [var_name, "failed", "changed"]))
    end

    # A `var:` expression that raises fails the task with real's framing.
    # See #expression_failure_detail for the three wrapper classes.
    private def expression_failure_result(ex : Exception, var_name : String) : ActionResult
      ActionResult.crash_failure("#{Krikri::DEBUG_VAR_EXPRESSION_PREFIX}#{expression_failure_detail(ex, var_name)}")
    end

    # ansible's `var:` evaluation failure classes (live-verified vs
    # 2.21.6): a lookup/filter plugin that RAN and failed keeps its bare
    # "The <kind> plugin 'x' failed: ..." wording; a Jinja compile failure
    # is "Syntax error in expression: <detail>"; every other rendering
    # failure is "Error rendering expression: <detail>". The engine's own
    # "line N: " prefix is not part of ansible's framing.
    private def expression_failure_detail(ex : Exception, var_name : String) : String
      detail = (ex.message || "expression evaluation failed").sub(/\Aline \d+: /, "")
      return detail if detail.starts_with?("The lookup plugin '") ||
                       detail.starts_with?("The filter plugin '")
      if ex.is_a?(KrikriJinja::TemplateError) && ex.kind.syntax?
        return "#{Krikri::EXPRESSION_SYNTAX_PREFIX}#{Krikri::JinjaSyntaxText.detail(ex, var_name)}"
      end
      "#{Krikri::EXPRESSION_RENDER_PREFIX}#{detail}"
    end

    # An unresolvable `var:` still SUCCEEDS, carrying the inline error
    # marker under the raw var text (2.21.6, live-verified; older releases printed "VARIABLE IS
    # NOT DEFINED!"). The marker's origin/excerpt warning block is emitted
    # later by ResultDisplay off this text.
    private def undefined_var_result(var_name : String, undefined_msg : String) : ActionResult
      extra = {
        "_ansible_verbose_always" => JSON::Any.new(true),
        var_name                  => JSON::Any.new("<< error 1 - #{undefined_msg} >>"),
        "warnings"                => JSON::Any.new([JSON::Any.new("Encountered 1 template error.\nerror 1 - #{undefined_msg}")]),
      }
      # Real evaluates the FINALIZED argument, so an unresolvable expression
      # it produces carries that value's own Origin: `var: "{{ foo }}"` with
      # foo: bar evaluates "bar" and blames bar's declaration, not the var:
      # line. The executor resolved that Origin; the warning renderer uses it
      # in place of its var: line scan.
      if origin = @params["_ansible_debug_var_origin"]?
        extra["_ansible_debug_var_origin"] = JSON::Any.new(origin)
      end
      ActionResult.final(result_json(false, false, "", extra, key_order: [var_name, "failed", "changed"]))
    end

    # The name real debug's inline marker quotes for an unresolvable `var:`
    # expression: the failing expression's SOURCE variable ('nosuch' for
    # `nosuch|upper`, live-verified vs 2.21.6), which only the filter-chain
    # probe can name. Every other shape (a bare, dotted or bracket path)
    # keeps the pre-existing root-name wording.
    private def undefined_var_message(var_name : String) : String
      Krikri.undefined_filter_chain_source(var_name, @vars) ||
        Krikri.strict_undefined_message(var_name, @vars)
    end

    # Render lazy template strings inside a looked-up var value
    # (recursively - real Templar.template templates containers
    # element-by-element too). The gate must admit `{% %}`/`{# #}` too:
    # real debug's Templar renders a value that is ONLY a statement block
    # (`a: "{% if true %}yes{% else %}no{% endif %}"` prints yes, issue
    # #1247), and an `{{`-only gate leaked that raw template text.
    # Untemplated strings pass through untouched; the render deliberately
    # lets exceptions propagate to the caller, which turns them into a
    # failed task.
    #
    # A leaf whose render CONSUMES an undefined value is ansible's inline
    # marker instead (real debug evaluates `var:` under the replacing
    # marker behavior, live-verified vs 2.21.6: `k: "{{ undef_leaf }}"`
    # prints the marker and keeps the dict, never the literal "undefined"
    # this path's lenient substitute used to produce). *path* is the
    # leaf's own key/index trail inside *var_name*, which is what real's
    # warning Origin points at.
    private def render_lazy_templates(value : JSON::Any, var_name : String, path : Array(String) = [] of String) : JSON::Any
      case value.raw
      when String
        raw = value.as_s
        # The debugged variable IS the binding (`var: token`), so a
        # `!unsafe` text is verbatim only for its own one (issue #2918).
        site = VarSubstitutor.published_var_site(@host.name, var_name)
        return UnsafeValues.with_native_type(value) if UnsafeValues.unsafe_for?(var_name, raw, site)
        # A `{% do %}` tag fails ansible's compile of the value even when
        # the text has no `{{ }}` span, so the lazy-render gate below must
        # not let it through.
        if (do_error = Krikri::TemplateDoTagScanner.do_tag_error(raw))
          raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(do_error))
        end
        return value unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
        # A string leaf that is WHOLLY one `{{ expr }}` span keeps the
        # expression's structured value: ansible-core's Templar templates
        # container values element-by-element, and a single-span element
        # keeps the result's native type (real: `envfiles_list:
        # ["{{ _envfile_default }}"]` prints as a list HOLDING a dict,
        # never the JSON text substitute collapses it to). The structured
        # evaluation runs through the engine's lazy variable preparation,
        # which renders any template still inside the result - a dict
        # whose values are themselves `{{ other }}` chains (the real
        # role's _envfile_default shape) comes out fully rendered.
        alias_leaf = evaluate_alias_leaf_markers(raw)
        if alias_leaf && alias_leaf[0] == :container && (leaf = alias_leaf[1]) && (leaf_errors = alias_leaf[2])
          @leaf_errors.concat(leaf_errors)
          return leaf
        end
        if (undefined_msg = leaf_undefined_message(raw))
          origin_override = marker_trip_origin(raw, undefined_msg)
          return JSON::Any.new(markerized_leaf(raw, undefined_msg, var_name, path, origin_override))
        end
        structured = lazy_leaf_structured(raw)
        if structured && structured.as_s? != "undefined"
          structured
        else
          if alias_leaf && alias_leaf[0] == :scalar && (leaf = alias_leaf[1]) && (leaf_errors = alias_leaf[2])
            @leaf_errors.concat(leaf_errors)
            return leaf
          end
          substituted = VarSubstitutor.new(vars: @vars, host_name: @host.name).substitute(raw)
          # A block-tag template that rendered NO output is a native None in
          # ansible (its Jinja concat returns None when the render produced
          # no nodes), and real debug prints it as null; a whole `{{ '' }}`
          # span keeps the empty string (live-verified 2.21.6) - same split
          # the executor's task-param substitution applies.
          VariableSubstitutor::Rerender.rendered_value(raw, substituted)
        end
      when Array
        JSON::Any.new(value.as_a.map_with_index { |item, index| render_lazy_templates(item, var_name, path + [index.to_s]) })
      when Hash
        rendered = Hash(String, JSON::Any).new
        value.as_h.each { |key, item| rendered[key] = render_lazy_templates(item, var_name, path + [key]) }
        JSON::Any.new(rendered)
      else
        value
      end
    end

    # The undefined message a LEAF template's render consumed, or nil when
    # it rendered cleanly (a tolerant `default()`/`is defined` shape
    # included). The strict probe is the authority: the lenient substitute
    # this path otherwise uses answers "undefined" for the same text
    # without telling anyone.
    private def leaf_undefined_message(raw : String) : String?
      # Skipped for a leaf that runs a lookup, so the probe's own second
      # render can never re-run a command (the same rule the whole-value
      # probe follows).
      return nil if raw.includes?("lookup(") || raw.includes?("query(")
      VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(raw, @vars)
    rescue
      nil
    end

    # Evaluates a single `{{ expr }}` leaf under the debug var marker mode
    # to see whether it resolves to a container (an alias like `a: "{{ l }}"`)
    # or a scalar marker (an alias to `d.k`). Returns {kind, value, errors}.
    private def evaluate_alias_leaf_markers(raw : String) : {Symbol?, JSON::Any?, Array(Tuple(String, String?))}?
      return nil if raw.includes?("lookup(") || raw.includes?("query(")
      return nil unless VarSubstitutor.single_top_level_span?(raw.strip)
      inner = VarSubstitutor.whole_span_expression(raw.strip)
      temp_errors = [] of Tuple(String, String?)
      begin
        inner_value = VariableSubstitutor::JinjaRenderer.new(@vars)
          .evaluate_value_with_undefined_markers!(inner, temp_errors)
        scalar_marker = (text = inner_value.as_s?) && text.starts_with?("<< error ")
        kind = if inner_value.raw.is_a?(Array) || inner_value.raw.is_a?(Hash)
                 :container
               elsif scalar_marker
                 :scalar
               end
        return nil unless kind
        temp_errors = fill_marker_origins(raw, temp_errors)
        {kind, inner_value, temp_errors}
      rescue ex : KrikriJinja::TemplateError
        return nil unless ex.kind == KrikriJinja::ErrorKind::Undefined
        message = Krikri.jinja_attribute_miss_wording(ex)
        origin = marker_trip_origin(raw, message, prefer_direct: true)
        {:scalar, JSON::Any.new("<< error 1 - #{message} >>"), [{message, origin}]}
      rescue
        nil
      end
    end

    private def fill_marker_origins(raw : String, errors : Array(Tuple(String, String?))) : Array(Tuple(String, String?))
      errors.map do |(msg, origin)|
        if origin.nil? && (filled = marker_trip_origin(raw, msg))
          {msg, filled}
        else
          {msg, origin}
        end
      end
    end

    # The marker text for one leaf that consumed an undefined: the whole
    # leaf when it is one `{{ }}` span or contains block tags (whose
    # consumed read this walk cannot place precisely), otherwise the leaf
    # with EACH undefined span replaced in place, so mixed text keeps its
    # literal parts around the markers (`"prefix {{ undef_leaf }} suffix"`,
    # live-verified vs 2.21.6).
    private def markerized_leaf(raw : String, undefined_msg : String, var_name : String, path : Array(String), origin_override : String? = nil) : String
      source = VariableSubstitutor::Rerender.template_source(raw)
      if VarSubstitutor.single_top_level_span?(source) ||
         raw.includes?("{%") || raw.includes?("{#")
        return record_leaf_marker(undefined_msg, var_name, path, origin_override)
      end
      substituted = VarSubstitutor.new(vars: @vars, host_name: @host.name)
      String.build do |io|
        rest = raw
        while (open = rest.index("{{"))
          io << rest[0...open]
          rest = rest[(open + 2)..]
          close = rest.index("}}") || break
          expression = rest[0...close]
          rest = rest[(close + 2)..]
          if (message = expression_undefined_message(expression))
            io << record_leaf_marker(message, var_name, path)
          else
            io << substituted.substitute("{{ #{expression} }}")
          end
        end
        io << rest
      end
    end

    # The undefined message one `{{ }}` span's expression consumes, or nil
    # (see #leaf_undefined_message; the span expression is the unit real's
    # marker replaces).
    private def expression_undefined_message(expression : String) : String?
      Krikri.strict_undefined_probe_message(expression, @vars)
    rescue
      nil
    end

    # Records one replaced undefined and returns its marker text. The
    # numbering is global across the whole result, matching the `error N`
    # line real's warning block prints for each.
    private def record_leaf_marker(message : String, var_name : String, path : Array(String), origin_override : String? = nil) : String
      @leaf_errors << {message, origin_override || leaf_marker_origin(var_name, path)}
      "<< error #{@leaf_errors.size} - #{message} >>"
    end

    # The Origin of the undefined leaf whose marker tripped a whole-var:
    # expression. The engine keeps only the message, so walk the variables
    # the expression names for a templated leaf whose strict render fails
    # with that same message (following a pure `{{ other }}` alias to the
    # value it reads, as real's marker keeps the innermost leaf's tag).
    private def marker_trip_origin(expr : String, message : String, prefer_direct : Bool = false) : String?
      code = expr.gsub(/'[^']*'|"[^"]*"/, " ")
      if prefer_direct && (m = message.match(/\A'([^']+)' is undefined\z/))
        if code.matches?(/(?<![A-Za-z0-9_.])#{Regex.escape(m[1])}(?![A-Za-z0-9_])/) && !@vars.has_key?(m[1])
          return nil
        end
      end
      found = [] of String
      code.scan(/[A-Za-z_][A-Za-z0-9_]*/) do |match|
        name = match[0]
        next unless @vars.has_key?(name)
        if origin = undefined_leaf_origin_in(name, [] of String, message, Set(String).new)
          found << origin
        end
      end
      found.uniq!
      found.size == 1 ? found[0] : nil
    rescue
      nil
    end

    private def undefined_leaf_origin_in(name : String, path : Array(String), message : String, seen : Set(String)) : String?
      return nil unless seen.add?(name)
      raw = @vars[name]?
      return nil unless raw
      undefined_value_origin(name, raw, path, message, seen)
    end

    private def undefined_value_origin(name : String, value : JSON::Any, path : Array(String), message : String, seen : Set(String)) : String?
      case raw = value.raw
      when String
        if raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
          if match = raw.strip.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\s*\}\}\z/)
            target_parts = match[1].split('.')
            root = target_parts[0]
            target_path = target_parts[1..]
            if @vars.has_key?(root)
              target_value = descend_var(@vars[root], target_path)
              if target_value && (origin = undefined_value_origin(root, target_value, target_path, message, seen))
                return origin
              end
            end
          end
          if probe = VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(raw, @vars)
            if Krikri.jinja_attribute_miss_wording(probe) == message
              return VarSubstitutor.published_var_origin(@host.name, name, path)
            end
          end
        end
        nil
      when Array
        raw.each_with_index do |item, index|
          if origin = undefined_value_origin(name, item, path + [index.to_s], message, seen)
            return origin
          end
        end
        nil
      when Hash
        raw.each do |key, item|
          if origin = undefined_value_origin(name, item, path + [key], message, seen)
            return origin
          end
        end
        nil
      end
    end

    private def descend_var(value : JSON::Any, parts : Array(String)) : JSON::Any?
      current = value
      parts.each do |part|
        case raw = current.raw
        when Hash
          current = raw[part]? || return nil
        when Array
          index = part.to_i?
          return nil unless index && index >= 0 && index < raw.size
          current = raw[index]
        else
          return nil
        end
      end
      current
    end

    # The Origin block real blames for a replaced undefined inside a
    # variable's value: that leaf's own defining position. Only a plain
    # top-level variable name can be placed this way (the executor's
    # per-host resolver walks the defining file's source map); an
    # expression path leaves it nil and the display uses the `var:`
    # argument's token instead.
    private def leaf_marker_origin(var_name : String, path : Array(String)) : String?
      root, components = split_var_path(var_name)
      return nil unless root
      VarSubstitutor.published_var_origin(@host.name, root, components + path)
    rescue
      nil
    end

    private def split_var_path(text : String) : {String?, Array(String)}
      match = text.match(/\A([A-Za-z_][A-Za-z0-9_]*)(.*)\z/) || return {nil, [] of String}
      root = match[1]
      rest = match[2]
      components = [] of String
      until rest.empty?
        if rest.starts_with?('.')
          rest = rest[1..]
          part = rest.match(/\A[A-Za-z_][A-Za-z0-9_]*/) || return {nil, [] of String}
          components << part[0]
          rest = rest[part[0].size..]
        elsif rest.starts_with?('[')
          close = rest.index(']') || return {nil, [] of String}
          inner = rest[1...close].strip
          key = if (inner.size >= 2 && inner.starts_with?('\'') && inner.ends_with?('\'')) ||
                   (inner.size >= 2 && inner.starts_with?('"') && inner.ends_with?('"'))
                  inner[1..-2]
                elsif inner.matches?(/\A-?\d+\z/)
                  inner
                else
                  return {nil, [] of String}
                end
          components << key
          rest = rest[(close + 1)..]
        else
          return {nil, [] of String}
        end
      end
      {root, components}
    end

    # nil whenever the structured span evaluation does not apply or the
    # span's own strings bottom out at an undefined reference: the
    # pre-existing lenient substitute above keeps rendering those (a
    # used-that-way undefined decision this fix does not change). A
    # TemplateRecursionError is deliberately NOT rescued - the cycle
    # re-pass through substitute would trip the same guard later, while
    # swallowing it here re-ran a possibly side-effecting resolution
    # looking for a value that cannot exist (see
    # Rerender.re_raise_recursion's rationale).
    private def lazy_leaf_structured(raw : String) : JSON::Any?
      begin
        VariableSubstitutor::Rerender.whole_span_structured(@vars, raw)
      rescue Krikri::UndefinedVariableError
        nil
      end
    end

    # Real debug's result `warnings` entries (action/debug.py calls
    # replacing_behavior.emit_warnings / display.warning for the Omit
    # placeholder): one aggregated string per consecutive same-Origin group,
    # matching the callback's console blocks while the registered result
    # keeps the list. Console rendering stays in ResultDisplay.
    OMIT_WARNING = "The result of the `var` expression could not be omitted; a placeholder was used instead."

    private def marker_warnings : Array(String)
      warnings = [] of String
      start = 0
      while start < @leaf_errors.size
        stop = start
        while stop + 1 < @leaf_errors.size && @leaf_errors[stop + 1][1] == @leaf_errors[start][1]
          stop += 1
        end
        count = stop - start + 1
        block = String.build do |io|
          io << "Encountered " << count << " template error" << (count == 1 ? "" : "s") << "."
          (start..stop).each do |idx|
            io << "\nerror " << (idx + 1) << " - " << @leaf_errors[idx][0]
          end
        end
        warnings << block
        start = stop + 1
      end
      warnings
    end

    private def result_json(changed : Bool, failed : Bool, msg : String, extra : Hash(String, JSON::Any) = Hash(String, JSON::Any).new, key_order : Array(String)? = nil, include_empty_msg : Bool = false) : JSON::Any
      ActionResult.plugin_result_json(changed, failed, msg, extra, key_order: key_order, include_empty_msg: include_empty_msg)
    end
  end
end
