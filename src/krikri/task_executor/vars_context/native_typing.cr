require "../executor_vars_context"
require "../../lookup_replay"
require "../../jinja_datetime"

module Krikri
  class TaskExecutor
    # Whole-single-span set_fact values carry their NATIVE type
    # across the strings-only param wire: ansible-core 2.19's
    # templar keeps the expression's own type for a template whose
    # whole AST is one output node (a Jinja string expression stays
    # a str even when the text looks numeric - "{{ '8.9' }}" is the
    # string "8.9", NOT the float 8.9; only an expression that
    # actually evaluates to a number, e.g. "{{ 8.9 }}" or
    # "{{ '8.9' | float }}", is one). The substituted string alone
    # cannot express that ("8.9" from a string expression and from a
    # float expression are identical text), and the set_fact plugin's
    # legacy string-shape coercion - a leftover of pre-2.19
    # ANSIBLE_JINJA2_NATIVE=off literal_eval behavior, introduced
    # with the plugin itself in 0.9.24 - turned every numeric-looking
    # string fact into a number. pluggero.openssh (round 981024):
    # `openssh_installed_version != openssh_pkg_mgr_version` compared
    # a coerced float against the real string and was always true,
    # reinstalling openssh on every run. Evaluating the expression
    # structurally here - INSTEAD of, never in addition to, the string
    # substitution - (evaluate_structured = the engine's
    # real typed evaluation) recovers the type at the one point it
    # is still known; the prefix marks the value on the wire so the
    # set_fact plugin decodes it instead of re-coercing (see
    # NATIVE_TYPED_PREFIX). Guarded to exactly the shapes
    # Ansible native-types: a failed/unresolvable structured
    # evaluation and the omit sentinel fall back to the plain
    # substitution (a None result keeps its own JSON-null branch below),
    # and multi-span/mixed text never enters this branch
    # (whole_single_span). Block-tag values are typed separately from
    # their render chunks (see block_tag_native_param_wire).
    #
    # An omit result normally returns nil so the caller falls back to the
    # plain substitution, which owns the whole-param drop. A CONTAINER
    # leaf is different: ansible drops just that member and keeps the
    # container, so the container walkers ask for omit_as_sentinel and
    # get the sentinel back to elide the leaf with.
    private def native_typed_value(substitutor : VarSubstitutor, stripped_value : String,
                                   omit_as_sentinel : Bool = false, as_string : Bool = false,
                                   tag_datetime : Bool = false) : String?
      LookupReplay.scope do |_|
        native_typed_value_unscoped(substitutor, stripped_value, omit_as_sentinel, as_string, tag_datetime)
      end
    end

    # A whole-span value consumed by a str/path option (copy's `content:`)
    # is converted through Python's str() by ansible's argspec, so a
    # datetime renders with the space-separated str() form rather than its
    # isoformat JSON one (issue #3613, live-verified vs ansible-core 2.21.6:
    # `copy: content: "{{ '2023-01-01 01:02:03' | to_datetime }}"` writes
    # `2023-01-01 01:02:03`, while debug's JSON result keeps the T form).
    private def native_typed_str_value(substitutor : VarSubstitutor, stripped_value : String) : String?
      JinjaDateTime.enter_str_output
      begin
        native_typed_value(substitutor, stripped_value, as_string: true)
      ensure
        JinjaDateTime.exit_str_output
      end
    end

    # Whether a structured evaluation failure has to be surfaced instead of
    # falling back to plain substitution. The structured pass may already
    # have run a side-effecting lookup/query or custom filter in the span,
    # and replaying it would run the side effect twice where real ansible
    # templates the arg once (issue #3958). A lookup that could not be
    # loaded never ran its body, and a read-only builtin lookup may be
    # replayed safely: the fallback then reports the failure with ansible's
    # own wording (issues #2762, #505). A failure from inside the
    # side-effecting call itself (a template lookup render error, a
    # recursion guard) needs the fallback's richer Origin chain, not this
    # pass's raw engine message; failures from executed lookups are already
    # converted to LookupPluginError before reaching here.
    private def surface_structured_failure?(stripped_value : String, substitutor : VarSubstitutor,
                                            ex : Exception) : Bool
      return false unless Krikri.probe_has_side_effecting_call?(stripped_value, substitutor.vars)
      return false if lookup_not_found_failure?(ex)
      return false if Krikri.lookup_calls_read_only?(stripped_value, substitutor.vars)
      ex.is_a?(Krikri::UndefinedVariableError) || ex.is_a?(Krikri::FilterPluginError) ||
        ex.is_a?(Krikri::TestPluginError) || ex.is_a?(Krikri::LookupPluginError)
    end

    private def lookup_not_found_failure?(ex : Exception) : Bool
      text = ex.message || ""
      text.includes?("The lookup plugin '") && text.includes?("' was not found.")
    end

    private def native_typed_value_unscoped(substitutor : VarSubstitutor, stripped_value : String,
                                            omit_as_sentinel : Bool = false, as_string : Bool = false,
                                            tag_datetime : Bool = false) : String?
      # An `!unsafe`-tagged literal is verbatim content, never an
      # expression: evaluating it here would render it AND run any side
      # effect it carries, exactly what the tag forbids. nil hands the
      # value to the plain substitution, which returns the registered
      # text untouched (issue #2908).
      return nil if UnsafeValues.verbatim?(stripped_value)
      expr = VarSubstitutor.whole_span_expression(stripped_value)
      mark = LookupReplay.mark
      # evaluate_structured is lenient about undefined names
      # (`undefined_var['key'] | list` yields []), so the strict check
      # substitute would have run happens here first - and raises.
      # Attach the span: this path bypasses #expand_mustache_spans, and
      # the container finalization chain needs it to point its fourth
      # stanza at the failing entry (issue #803).
      begin
        substitutor.check_strict_undefined(expr)
      rescue e : UndefinedVariableError
        e.span ||= expr
        raise e
      end
      typed_native = nil.as(KrikriJinja::AnyValue?)
      native_value = begin
        # Strict-undefined-aware structured evaluation (see
        # VarSubstitutor#evaluate_structured_strict): a whole-span bool/
        # scalar result computed from a CONSUMED missing attribute
        # (`{{ d.missing == 'x' }}`, `{{ not d.missing }}`,
        # `{{ d.missing is none }}`, a ternary over one) must fail the
        # task like ansible-core 2.19, not finalize natively.
        if LookupReplay.advanced_since?(mark)
          value = nil.as(JSON::Any?)
          typed = nil.as(KrikriJinja::AnyValue?)
          LookupReplay.replaying_from(mark) do
            pair = substitutor.evaluate_structured_strict_typed(expr)
            typed = pair[0]
            value = pair[1]
          end
          typed_native = typed
          value
        else
          pair = substitutor.evaluate_structured_strict_typed(expr)
          typed_native = pair[0]
          pair[1]
        end
      rescue e : KrikriJinja::TemplateError
        # A pipe lookup that RAN and failed is real's own task failure: the
        # plain-substitution fallback below would run the command a second time.
        if e.raw_message.starts_with?("The lookup plugin 'pipe' failed:")
          raise Krikri::LookupPluginError.new(e.raw_message)
        end
        # An executed collection lookup failing its own validation/import is
        # real's task failure wording; the fallback would re-run it only to
        # raise the same LookupPluginError, so rebuild it from the engine's
        # already-wrapped message instead.
        if detail = Krikri::LookupPluginError.executed_detail(e.raw_message)
          raise Krikri::LookupPluginError.from_engine_error(detail)
        end
        # A filter plugin that RAN and failed is real's own task failure, so
        # the plain-substitution fallback below would run where real stops
        # and hand the param the engine's demoted value (the yaml dumpers'
        # Markup refusal, issue #2890). Every other engine failure keeps
        # this path's pre-existing "not applicable" verdict.
        if detail = PluginFailure.executed_filter_detail(e.raw_message)
          raise PluginFailure.filter_plugin_error(e, detail)
        end
        raise e if surface_structured_failure?(stripped_value, substitutor, e)
        # The comparison re-type TypeError ("'<' not supported between
        # instances of ...", kind Type) is the expression's OWN failure, not
        # the side-effecting call's: the plain-substitution fallback below
        # would evaluate the expression again, re-running the lookup where
        # real templates it once (issue #3957). Any other engine failure may
        # come from inside the side-effecting call itself (a nested template
        # render error, a failed lookup - issue #3796) and keeps the
        # fallback's richer Origin chain, like the surface check above; an
        # executed lookup's own failure is already converted to
        # LookupPluginError before reaching here.
        if Krikri.probe_has_side_effecting_call?(expr, substitutor.vars) &&
           e.kind == KrikriJinja::ErrorKind::Type &&
           e.raw_message.matches?(/\A'[<>]=?' not supported between instances of/)
          if original = Krikri::EngineErrorStash.take
            raise original
          end
          raise e
        end
        nil
      rescue ex
        # A lookup that RAN and failed is the task's own failure, never a
        # reason to retry it through the plain-substitution fallback.
        if ex.is_a?(Krikri::PipeLookupError) || ex.is_a?(Krikri::FirstFoundLookupError) ||
           ex.is_a?(Krikri::PythonLookupRunner::LookupError) || ex.is_a?(Krikri::LookupPluginError)
          raise ex
        end
        raise ex unless render_failure?(ex)
        raise ex if surface_structured_failure?(stripped_value, substitutor, ex)
        nil
      end
      return nil unless native_value
      raw = native_value.raw
      if as_string
        return raw if raw.is_a?(String) && raw != OMIT_SENTINEL
        return nil if raw.nil? || (raw.is_a?(String) && raw == OMIT_SENTINEL)
      end
      # A None result (`{{ none }}`, or a var holding YAML `~`) IS kept
      # natively for set_fact and the other native-typed action params
      # (debug/assert msg, set_stats data, uri body, copy content):
      # ansible-core keeps Python None (`is none` -> True), not the empty
      # string. The wire form is just JSON null - the prefix decode turns
      # it into a null value. Module params that go through the generic
      # argspec flow keep their own explicit-None NONE_SENTINEL handling.
      return Krikri::NATIVE_TYPED_PREFIX + "null" if raw.nil?
      if raw.is_a?(String) && raw == OMIT_SENTINEL
        return omit_as_sentinel ? OMIT_SENTINEL : nil
      end
      # A native date/datetime on a set_fact value keeps its Python type
      # across the strings-only wire as a temporal marker (issue #3626),
      # kind-aware so date and datetime stay distinct.
      wire_value = if tag_datetime
                     case typed = typed_native.try(&.raw)
                     when JinjaDateTime::Date
                       JSON::Any.new(Krikri.temporal_wire_marker("date", typed.isoformat, typed.to_text, typed.repr))
                     when JinjaDateTime::DateTime
                       JSON::Any.new(Krikri.temporal_wire_marker("datetime", typed.isoformat, typed.to_text, typed.repr))
                     else
                       native_value
                     end
                   else
                     native_value
                   end
      Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(wire_value)
    end

    # Whether a whole-span template's rendered TEXT could be the text of a
    # non-string result, i.e. whether asking the expression for its native
    # type could tell us anything the text does not. This wire renders a
    # container in the JSON-compact form (`["a", "b"]`, `{"k": "v"}`) and
    # a scalar through Python's str() (`42`, `1.5`, `True`), so only those
    # leading shapes can hide a native type; every other render is a plain
    # string either way and stays exactly as substituted.
    private def native_text_render?(rendered : String) : Bool
      stripped = rendered.strip
      return false if stripped.empty?
      char = stripped[0]
      char == '[' || char == '{' || char == '-' || ('0'..'9').includes?(char) ||
        stripped == "True" || stripped == "False" ||
        stripped.in?({"inf", "+inf", "-inf", "nan", "-nan", "NaN", "Infinity", "-Infinity"})
    end

    # Re-evaluating a whole-span expression to recover its structural
    # type (None vs empty text, a list vs its text) must never run a
    # side-effecting or changing call a second time: the caller already
    # evaluated it once, and real templates a param exactly once
    # (issue #3293). The guard covers lookups/queries, custom
    # filter_plugins calls and the changing filters/globals named below;
    # an indirect call hidden behind a variable cannot be seen syntactically.
    # Returns nil for a guarded
    # expression and for any evaluation failure, like the old probes.
    private def whole_span_probe_structured(substitutor : VarSubstitutor,
                                            stripped_value : String) : JSON::Any?
      expr = VarSubstitutor.whole_span_expression(stripped_value)
      return nil if probe_re_evaluation_unsafe?(stripped_value, expr, substitutor.vars)
      begin
        VariableSubstitutor::ExpressionEvaluator.new(substitutor.vars)
          .evaluate_structured(expr)
      rescue ex
        raise ex unless structured_evaluate_failure?(ex)
        nil
      end
    end

    private def probe_re_evaluation_unsafe?(value : String, expr : String,
                                            vars : Hash(String, JSON::Any)? = nil) : Bool
      return true if Krikri.probe_has_side_effecting_call?(value, vars) ||
                     Krikri.probe_has_side_effecting_call?(expr, vars)
      scan = value.gsub(/'[^']*'/, " ").gsub(/"[^"]*"/, " ")
      !!(scan.includes?("password_hash") || scan.includes?("encrypt(") ||
        scan.includes?("random") || scan =~ /\bshuffle\s*\(/ ||
        scan =~ /\bnow\s*\(/ || scan =~ /\butcnow\s*\(/)
    end

    # The plugin-wire form of a whole-span `{{ expr }}` param whose
    # expression yields something other than a string, or nil when the
    # ordinary substitution must own the value.
    #
    # Real's templar hands the expression's own type onward: a list stays
    # a list, `{{ 42 }}` stays the int 42. Which text that leaves on this
    # strings-only wire depends on what the option's argument spec does
    # with it, so the two shapes are:
    #
    #  - a `str`/`path` option: Ansible's own check_type_str converts the
    #    value with to_native(), i.e. Python's str() - a container
    #    becomes its repr ("['a', 'b']", "{'k': 'v'}"), never the
    #    JSON-compact text this wire carries for containers elsewhere, so
    #    the conversion happens here and the param stays a plain string
    #    (issue #2674: `ping: data: "{{ ['a', 'b'] }}"`). A scalar needs
    #    no such conversion (see the body) and keeps the native marker.
    #  - every other option keeps its native type on the wire: the value
    #    rides NON_STRING_PARAM_PREFIX, the marker the parser already puts
    #    on a natively non-string param value, so BasePlugin and the
    #    executor-side hooks that mirror real's own type checks (add_host's
    #    AddHost field validation and groups chain, wait_for's list
    #    options, the argspec validator's own type wording) all see the
    #    type Ansible sees while every consumer that never asks still reads
    #    exactly the text this wire carried before (issue #2674:
    #    `add_host: name: "{{ 42 }}"` must be the int 42,
    #    `ansible_port: "{{ 2200 }}"` the int 2200).
    #
    # A plain string result is already exactly what the substitution would
    # render (unless its text could be misread as a native shape - see the
    # JSON-looking string marker below), a None keeps the explicit-null
    # NONE_SENTINEL flow, and omit stays the OMIT_SENTINEL that drops the
    # param - all three return nil here. So does an integer too wide for
    # JSON::Any (its sentinel would be re-quoted inside the payload) and a
    # side-effecting expression, which the caller has already excluded.
    private def whole_span_native_param_wire(substitutor : VarSubstitutor, stripped_value : String,
                                             module_name : String?, key : String) : String?
      preserve = Krikri.action_precheck_native_option?(module_name, key)
      typed = native_typed_value(substitutor, stripped_value, tag_datetime: preserve) || return
      return nil unless typed.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      payload = typed[Krikri::NATIVE_TYPED_PREFIX.size..]
      return nil if payload.includes?(Krikri::BIGINT_SENTINEL_PREFIX)
      native = begin
        Krikri.decode_native_wire_json(payload)
      rescue JSON::ParseException
        return nil
      end
      if native.raw.is_a?(String)
        # A tagged date/datetime for an action-plugin pre-check keeps its
        # type marker instead of collapsing into its ISO text (issue #3628,
        # kind-aware for date markers since #3626).
        if preserve && Krikri.temporal_wire_info(native.as_s)
          return Krikri::NON_STRING_PARAM_PREFIX + payload
        end
        # A whole-span template rendering to a JSON-looking string (e.g.
        # '{"a":1}') is still a Python str; mark it so the argspec
        # validator's JSON-shape heuristics and plugins that decode
        # bracket text keep seeing the string type (issue #3137/#3138).
        text = native.as_s
        trimmed = text.strip
        if plain_string_marker_module?(module_name) || apt_name_string_option?(module_name, key) ||
           trimmed.starts_with?('{') || trimmed.starts_with?('[')
          return Krikri::NON_STRING_PARAM_PREFIX + payload
        end
        return nil
      end
      return nil if native.raw.nil?
      # A str/path option whose value is a CONTAINER: real's check_type_str
      # renders it through Python str(), i.e. its repr, so the conversion
      # happens here and the param stays a plain string. A str/path
      # option's SCALAR value needs no conversion (Python's str() of an
      # int/bool/float already IS the text this wire carries) and keeps the
      # marker, so an action plugin that inspects the type before its
      # module's spec runs still sees the native value real hands it -
      # `copy: dest: "{{ 42 }}"` crashes on `.endswith` exactly like real
      # (live-verified vs 2.21.6) while `stat: path: "{{ 42 }}"` stats "42".
      # Action-plugin pre-checks read the raw object before that argspec
      # conversion can run, so they keep the native marker instead (issue
      # #3628).
      if str_coercing_option?(module_name, key) && (native.raw.is_a?(Array) || native.raw.is_a?(Hash))
        return preserve ? Krikri::NON_STRING_PARAM_PREFIX + payload : Krikri::ResultDisplay.python_repr(native)
      end
      Krikri::NON_STRING_PARAM_PREFIX + payload
    end

    # The plugin-wire form of a block-tag task argument's one native output
    # node (see #native_typed_block_tag_value and issue #2815). Real's
    # native typing keys on the render's runtime output nodes exactly like
    # the whole-span case above, so a list/dict/int/bool keeps its type
    # while a multi-node or literal-text render stays a str. debug/assert
    # msg values and set_stats' data are decoded natively by their own
    # consumers, so they keep the NATIVE_TYPED_PREFIX marker; every other
    # option rides NON_STRING_PARAM_PREFIX (or Python's repr for a str/path
    # option, and for the engine's own wire keys), and an explicit None
    # becomes the NONE_SENTINEL argspec flow - live-verified vs 2.21.6.
    private def block_tag_native_param_wire(native : JSON::Any, wire : String,
                                            module_name : String?, key : String,
                                            keep_marker : Bool) : String
      payload = wire[Krikri::NATIVE_TYPED_PREFIX.size..]
      if native.raw.is_a?(String)
        return (plain_string_marker_module?(module_name) || apt_name_string_option?(module_name, key)) ? Krikri::NON_STRING_PARAM_PREFIX + payload : native.as_s
      end
      return wire if keep_marker
      return Krikri::NONE_SENTINEL if native.raw.nil?
      if ENGINE_WIRE_PARAM_KEYS.includes?(key) || key.starts_with?('_')
        return Krikri::ResultDisplay.python_repr(native)
      end
      if str_coercing_option?(module_name, key) && (native.raw.is_a?(Array) || native.raw.is_a?(Hash))
        if Krikri.action_precheck_native_option?(module_name, key)
          return Krikri::NON_STRING_PARAM_PREFIX + payload
        end
        return Krikri::ResultDisplay.python_repr(native)
      end
      Krikri::NON_STRING_PARAM_PREFIX + payload
    end

    # apt's name/package/pkg is type=list, elements=str: a whole-span
    # template rendering to a JSON-looking STRING (e.g. "[]" or '["bash"]')
    # is still a Python str that check_type_list comma-splits, while a list
    # result is a native container.
    private def apt_name_string_option?(module_name : String?, key : String) : Bool
      return false unless module_name
      module_name.split('.').last == "apt" && key.in?({"name", "package", "pkg"})
    end

    # deploy_helper/dnf_config_manager's str/list checks must tell a
    # template-rendered JSON-looking STRING from a native container; mark
    # string results for those modules (issue #3137/#3138).
    private def plain_string_marker_module?(module_name : String?) : Bool
      return false unless module_name
      module_name.in?({"community.general.deploy_helper", "deploy_helper",
                       "community.general.dnf_config_manager", "dnf_config_manager"})
    end

    # Whether Ansible's argument spec converts this option through
    # check_type_str - the `str` and `path` types only (validation.py's
    # check_type_path runs check_type_str first). Every other declared
    # type keeps the value's own shape, and a module the argspec table
    # does not know (add_host and the other action-plugin-only modules, a
    # role's own library module) declares no type at all, so both keep the
    # native marker.
    private def str_coercing_option?(module_name : String?, key : String) : Bool
      return false unless name = module_name
      resolved = PlaybookParser.resolve_module_name(name) || name
      ArgspecValidator.option_type(resolved, key).in?({"str", "path"})
    end

    # The decoded JSON container behind a NATIVE_TYPED_PREFIX msg wire
    # value (parse_module_params's literal list/dict debug msg branch), or
    # nil for any other shape - an unprefixed value, an unparsable payload,
    # or a prefixed SCALAR (those keep the whole-span/native-typed flow
    # below).
    private def native_typed_msg_container(stripped_value : String) : JSON::Any?
      return nil unless stripped_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      parsed = begin
        Krikri.decode_native_wire_json(stripped_value[Krikri::NATIVE_TYPED_PREFIX.size..])
      rescue JSON::ParseException
        return nil
      end
      parsed.raw.is_a?(Array) || parsed.raw.is_a?(Hash) ? parsed : nil
    end

    # The bare JSON container behind a mysql_query bound-parameters wire
    # value (parse_module_params's positional_args/named_args branch), or
    # nil for any other shape.
    private def json_container_value(stripped_value : String) : JSON::Any?
      return nil unless stripped_value.starts_with?('[') || stripped_value.starts_with?('{')
      parsed = begin
        JSON.parse(stripped_value)
      rescue JSON::ParseException
        return nil
      end
      parsed.raw.is_a?(Array) || parsed.raw.is_a?(Hash) ? parsed : nil
    end

    # Renders a native-typed msg container's STRING leaves through the
    # substitutor (each list item is its own template in Ansible - mixed
    # text around a `{{ }}` span stays mixed text) and re-encodes the
    # NATIVE_TYPED_PREFIX wire; non-string leaves pass through natively.
    private def render_debug_msg_container(substitutor : VarSubstitutor, node : JSON::Any) : String
      Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(render_json_container_leaves(substitutor, node))
    end

    # ansible's template finalizer drops any container member that is
    # `Omit` outright (_finalize_dict/_finalize_list in _jinja_bits.py,
    # "Other occurrences of Omit will simply drop out of containers"), so
    # a leaf that resolved to omit must leave the mapping key / list
    # member absent - never an empty string or the internal sentinel.
    # JinjaRenderer.elide_omitted is the same rule the engine's own
    # containers already apply.
    private def render_json_container_leaves(substitutor : VarSubstitutor, node : JSON::Any) : JSON::Any
      case raw = node.raw
      when String
        msg_leaf_rendered(substitutor, raw)
      when Array
        VariableSubstitutor::JinjaRenderer.elide_omitted(
          JSON::Any.new(raw.map { |item| render_json_container_leaves(substitutor, item) }))
      when Hash
        rendered = Hash(String, JSON::Any).new
        raw.each { |k, v| rendered[k] = render_json_container_leaves(substitutor, v) }
        VariableSubstitutor::JinjaRenderer.elide_omitted(JSON::Any.new(rendered))
      else
        node
      end
    end

    # Strips Ansible's omit sentinel from a larger rendered value, keeping
    # the surrounding text (a whole-value omit is dropped by the caller
    # before this runs).
    private def strip_omit_sentinel(value : String) : String
      value.includes?(OMIT_SENTINEL) ? value.gsub(OMIT_SENTINEL, "") : value
    end

    # A list/dict msg leaf that is WHOLLY one `{{ expr }}` span keeps the
    # expression's structured value: real templates the msg container
    # element-by-element (the same per-leaf rule the text rendering here
    # follows) and a single-span element keeps its native type, so
    # `msg: ["{{ dict_var }}"]` shows a real dict (the same native-typing
    # bar the `var:` path and every structured set_fact leaf already pass)
    # - the old substitute-only leaf collapsed it to the quoted
    # JSON/repr text string. Undefined spans and mixed text fall back to
    # the strict substitute below, which owns exactly what real fails
    # with there ('missing' is undefined) and what renders as text.
    private def msg_leaf_rendered(substitutor : VarSubstitutor, raw : String) : JSON::Any
      # Same verbatim rule for a container element the author tagged
      # `!unsafe` (issue #2908).
      return JSON::Any.new(raw) if UnsafeValues.verbatim?(raw)
      if VariableSubstitutor::Rerender.whole_span_top_level?(raw) &&
         (structured = VariableSubstitutor::Rerender.whole_span_structured(substitutor.vars, VariableSubstitutor::Rerender.template_source(raw)))
        return structured
      end
      if raw.includes?("{%") || raw.includes?("{#")
        # A block-tag leaf keeps its single output node's native type, the
        # same per-leaf rule set_fact containers follow.
        rendered = substitutor.substitute(raw, strict: true, native: true)
        return JSON::Any.new(OMIT_SENTINEL) if rendered == OMIT_SENTINEL
        rendered = strip_omit_sentinel(rendered)
        return JSON::Any.new(nil) if VariableSubstitutor::Rerender.zero_output_blank?(raw, rendered)
        if rendered.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
          begin
            return Krikri.decode_native_wire_json(rendered[Krikri::NATIVE_TYPED_PREFIX.size..])
          rescue JSON::ParseException
            return JSON::Any.new(rendered)
          end
        end
        return JSON::Any.new(rendered)
      end
      rendered = substitutor.substitute(raw, strict: true, output: true)
      # A leaf whose whole render is omit drops out of the container; one
      # that only contains an omit span beside literal text keeps the
      # text, with the omit contributing nothing (Ansible's concat drops
      # the Omit output node - live-verified vs 2.21.6: "pre {{ omit }}
      # post" prints "pre  post").
      return JSON::Any.new(OMIT_SENTINEL) if rendered == OMIT_SENTINEL
      rendered = strip_omit_sentinel(rendered)
      # Real ansible renders a msg element that produces ZERO output nodes
      # (block tags or comments only, no literal text, no `{{ }}` spans) to
      # None, so a list msg dumps `null` there, not "". Same gate as the
      # other zero-node sites (GitHub issue #388): an emptiness coming
      # from spans themselves (`{{ '' }}`) keeps the "" those spans own.
      # dtoch56.test's own for-loop CPU-flag element is the real case
      # (issue #1196).
      VariableSubstitutor::Rerender.rendered_value(raw, rendered)
    end

    # Whole-single-span template leaves of a JSON-container set_fact
    # param evaluate structurally (same semantics as #native_typed_value,
    # per leaf); a leaf that isn't a clean whole-single-span template
    # bails the whole param back to the flat string substitution. An omit
    # leaf is not such a bail: ansible drops the member and keeps the
    # container, so the leaf is elided the same way the engine's own
    # containers elide it.
    private def native_typed_container_value(substitutor : VarSubstitutor, stripped_value : String,
                                             render_keys : Bool = false,
                                             tag_datetime : Bool = false) : String?
      return nil unless stripped_value.starts_with?('{') || stripped_value.starts_with?('[')
      parsed = begin
        JSON.parse(stripped_value)
      rescue JSON::ParseException
        return nil
      end
      typed = rewrite_native_json_leaves(substitutor, parsed, render_keys, tag_datetime)
      return nil unless typed
      Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(typed)
    end

    # The NATIVE_TYPED_PREFIX-marked counterpart of
    # native_typed_container_value, for the parse-time literal containers
    # (set_stats' `data` mapping): strips the marker, types the leaves,
    # then puts the marker back so the consumer still knows the argument's
    # own type. nil when the rewriter cannot type every leaf (a `{% %}`
    # block tag renders to plain text), leaving the marked value to the
    # flat substitution - the dict-ness survives either way.
    private def native_typed_marked_container_value(substitutor : VarSubstitutor, stripped_value : String) : String?
      return nil unless stripped_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      body = stripped_value[Krikri::NATIVE_TYPED_PREFIX.size..]
      # set_stats' `data` payload carries its sub-keys' native types
      # behind DATA_KEY_TYPES_SUFFIX (issue #2673) - not part of the JSON
      # document, and it must survive the leaf retyping so
      # execute_set_stats still sees it.
      suffix = ""
      if at = body.index(Krikri::DATA_KEY_TYPES_SUFFIX)
        suffix = body[at..]
        body = body[0...at]
      end
      # set_stats' action templates every `data` key itself before
      # validate_variable_name; other containers keep literal keys.
      typed = native_typed_container_value(substitutor, body, render_keys: true)
      typed ? typed + suffix : nil
    end

    # The JSON container a wire value carries: a parse-time literal
    # mapping/list (NON_STRING_PARAM_PREFIX, see parse_module_params) or
    # the NATIVE_TYPED_PREFIX-marked result of a whole-span template. nil
    # for every other shape - in particular a whole-span STRING, which
    # both consumers take verbatim (uri.py never json.dumps'es a str body,
    # and copy.py only json.dumps'es a dict/list content).
    private def marked_json_container(value : String) : JSON::Any?
      text = value.strip
      payload = if text.starts_with?(Krikri::NON_STRING_PARAM_PREFIX)
                  text[Krikri::NON_STRING_PARAM_PREFIX.size..]
                elsif text.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
                  text[Krikri::NATIVE_TYPED_PREFIX.size..]
                else
                  return nil
                end
      parsed = begin
        JSON.parse(payload)
      rescue JSON::ParseException
        return nil
      end
      parsed.raw.is_a?(Hash) || parsed.raw.is_a?(Array) ? parsed : nil
    end

    # The wire form for a native JSON container argument: leaves rendered
    # the way Ansible templates each mapping value (a whole-span int leaf is
    # an unquoted JSON number in json.dumps' output), re-marked as a
    # NON-STRING param so BasePlugin demotes it to plain JSON text for
    # every consumer that never asks (uri's non-json body formats, ...)
    # while the plugin that owns the json.dumps can still reach it.
    private def json_container_param_wire(substitutor : VarSubstitutor, value : String) : String?
      container = marked_json_container(value)
      return nil unless container
      wire = Krikri::NON_STRING_PARAM_PREFIX + render_json_container_leaves(substitutor, container).to_json
      # The per-leaf structured evaluation above can return a value that
      # is still a vault token (it does not run the substitutor's own
      # decryptability check), while ansible fails such a reference at
      # arg finalization like any other undecryptable param.
      VarSubstitutor.raise_undecryptable_vault! if wire.includes?("$ANSIBLE_VAULT")
      wire
    end

    private def rewrite_native_json_leaves(substitutor : VarSubstitutor, node : JSON::Any,
                                           render_keys : Bool = false,
                                           tag_datetime : Bool = false) : JSON::Any?
      case raw = node.raw
      when String
        # A container leaf the author tagged `!unsafe` stays verbatim, and
        # bailing the whole param out to the flat substitution would render
        # it anyway (the JSON text around it is not itself registered) -
        # so the leaf comes back untouched and the container keeps its
        # native type (issue #2908).
        return JSON::Any.new(raw) if UnsafeValues.verbatim?(raw)
        if VariableSubstitutor::Rerender.whole_span_top_level?(raw)
          typed = native_typed_value(substitutor, raw.strip, omit_as_sentinel: true, tag_datetime: tag_datetime)
          return JSON::Any.new(OMIT_SENTINEL) if typed == OMIT_SENTINEL
          return nil unless typed && typed.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
          begin
            Krikri.decode_native_wire_json(typed[Krikri::NATIVE_TYPED_PREFIX.size..])
          rescue JSON::ParseException
            nil
          end
        elsif raw.includes?("{%") || raw.includes?("{#")
          # A block-tag leaf renders ON ITS OWN, exactly like a scalar set_fact
          # param: ansible templates each mapping value / list item as its own
          # template, so the container keeps its container-ness and the leaf
          # keeps the native typing rule. Bailing here used to send the whole
          # JSON text through the flat substitution, which rendered the tag
          # but handed back a JSON STRING - a set_fact mapping became that
          # text (issue #2808: `deep: {a: "{% set x = 'abc' %}{{ x }}"}`
          # stored the string `{"a":"abc"}` instead of the mapping).
          rendered = substitutor.substitute(raw, strict: true, native: true)
          # A block tag whose render IS omit drops the member; an omit span
          # beside block-tag text contributes nothing and the text stays.
          return JSON::Any.new(OMIT_SENTINEL) if rendered == OMIT_SENTINEL
          rendered = strip_omit_sentinel(rendered)
          # A block tag emitting nothing is a real None, the same whole-value
          # rule substitute_task_params applies (see its own comment).
          return JSON::Any.new(nil) if VariableSubstitutor::Rerender.zero_output_blank?(raw, rendered)
          if rendered.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
            begin
              return Krikri.decode_native_wire_json(rendered[Krikri::NATIVE_TYPED_PREFIX.size..])
            rescue JSON::ParseException
              return nil
            end
          end
          JSON::Any.new(rendered)
        elsif raw.includes?("{{")
          # Mixed text around a span (`"{{ cfg }}:/config"`) is a plain
          # string in Ansible and must not stop a sibling whole-span leaf
          # (`env: "{{ envv }}"`) from staying a native dict; bailing here
          # stringified that sibling into Python-repr text.
          rendered = substitutor.substitute(raw, strict: true, output: true)
          # An omit span beside literal text renders nothing and keeps the
          # surrounding text (live-verified vs 2.21.6: "pre {{ omit }} post"
          # stores "pre  post").
          return JSON::Any.new(OMIT_SENTINEL) if rendered == OMIT_SENTINEL
          rendered = strip_omit_sentinel(rendered)
          JSON::Any.new(rendered)
        else
          node
        end
      when Array
        items = [] of JSON::Any
        raw.each do |item|
          typed = rewrite_native_json_leaves(substitutor, item, tag_datetime: tag_datetime)
          return nil unless typed
          items << typed
        end
        VariableSubstitutor::JinjaRenderer.elide_omitted(JSON::Any.new(items))
      when Hash
        result = JSON::Any.new(Hash(String, JSON::Any).new)
        hash = result.as_h
        raw.each do |key, value|
          typed = rewrite_native_json_leaves(substitutor, value, tag_datetime: tag_datetime)
          return nil unless typed
          out_key = render_keys ? substitutor.substitute(key.to_s, strict: true) : key.to_s
          hash[out_key] = typed
        end
        VariableSubstitutor::JinjaRenderer.elide_omitted(result)
      else
        node
      end
    end

    # See the parse-time mode_octal_rescue_applies? in PlaybookParser for
    # the rationale; the module name here may still be as-written or nil,
    # so it resolves through the same loader the raw-command check in
    # #substitute_task_params uses before consulting the argspec table.
    private def templated_mode_octal_rescue_applies?(module_name : String?) : Bool
      return true unless module_name
      resolved = PlaybookParser.resolve_module_name(module_name) || module_name
      # find.py rejects a truthy non-string mode outright; keeping the
      # native value lets the plugin run that guard.
      return false if resolved == "ansible.builtin.find"
      spec_type = ArgspecValidator.option_type(resolved, "mode")
      return true unless spec_type
      spec_type == "raw"
    end
  end
end
