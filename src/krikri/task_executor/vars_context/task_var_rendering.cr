require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The identity of task's own `vars:` declaration of *key*: its defining
    # position. Two tasks declaring the same name have different positions,
    # while one declaration re-rendered (a loop item, a second pass) or a
    # loaded task inheriting it keeps the same one (see
    # ResultDisplay.begin_eager_var_deprecation_capture).
    private def declaration_owner(task : Task, key : String) : String?
      origin = task.vars_origins[key]?
      return nil unless origin.is_a?(FileVarOrigin)
      "#{origin.path}:#{origin.line}:#{origin.column}"
    end

    # A task-level vars: value can itself be a template referencing other
    # vars (dev-sec os_hardening's own `vars: {mountinfo: "{{
    # ansible_facts.mounts | selectattr(...) | list | first | default(None)
    # }}"}`, computing a per-task helper from ansible_facts) -
    # VariableContext.build merges task.vars into the context as plain
    # unrendered strings (it runs before ansible_facts/magic vars even
    # exist), so without this a template-valued task var stayed literal
    # `"{{ ... }}"` text forever, and any {{ }}/when: referencing it
    # (`mountinfo.device`) resolved undefined. Rendered here, once the
    # context is fully assembled, so a task var can reference
    # ansible_facts/registered vars/other role vars - anything already in
    # scope by this point.
    # include_role:'s own vars: (unlike a block's or a plain task's vars:,
    # both handled by render_task_vars/propagate_role_context) were passed
    # to RoleLoader.load_single_role completely unrendered - a templated
    # value (linux-system-roles/logging's own `include_role: name: "{{
    # role_path }}/roles/rsyslog" vars: rsyslog_custom_config_files: "{{
    # __custom_config_files + logging_custom_config_files }}"`) landed in
    # the subrole's vars as the literal `"{{ ... }}"` text - a non-empty,
    # "defined" string instead of the empty list it should have rendered
    # to. Every task in the subrole referencing that var saw the raw
    # template text as its value; here that fed `loop: "{{
    # rsyslog_custom_config_files | flatten }}"`, turning a should-be-
    # empty (and thus skipped) loop into one bogus iteration whose `item`
    # was the whole unparsed template string, sent straight into `copy:
    # src: "{{ item }}"` and failing there instead.
    private def render_task_vars(task : Task, vars_context : Hash(String, JSON::Any), host_name : String, loop_lenient : Bool = false) : Nil
      task.vars.each_key do |key|
        raw = vars_context[key]?
        next unless raw

        # Miss signal for the strict-undefined keep-raw decision below:
        # a task-level `vars:` value whose render consumed a missing
        # attribute stays RAW, so real ansible-core 2.19's LAZY semantics
        # are preserved - the value renders at its USE site, and a strict
        # use (module-arg finalization) fails there with the attribute-
        # shaped error while a lenient use (task name, an `is defined`
        # guard, a skip) never renders it at all (live-verified matrix
        # vs 2.19.11). Deleting or pre-rendering "undefined" text would
        # both erase the distinction.
        signal_before = KrikriJinja.miss_count

        # Walk nested Hash/Array values too - a task-level `vars:` dict
        # like buluma.ara_api's `reconciled_configuration: { DEBUG:
        # "{{ ara_api_debug }}", DATABASE_CONN_MAX_AGE: "{{ ara_api_
        # database_conn_max_age }}", ... }` used to leave every nested
        # bare-mustache as an unevaluated STRING, so set_fact later
        # stored "False"/"0" instead of real bool/int and to_nice_yaml
        # wrote quoted strings Django rejected (round 190). Recursing
        # preserves the same type-preserving bare-mustache path the
        # top-level case already uses.
        begin
          # Rendered eagerly here but attributed/displayed at the consuming
          # render (ansible templates vars: lazily; issue #1022).
          vars_context[key] = VarSubstitutor.capture_var_deprecations(key, declaration_owner(task, key)) do
            VarSubstitutor.push_preparing_var(host_name, key, raw.raw.as?(String), raw)
            begin
              render_task_var_value(raw, vars_context, host_name, stop_at_miss: true,
                owner: key, site: UnsafeValues.site_key_for_origin(task.vars_origins[key]?))
            ensure
              VarSubstitutor.pop_preparing_var
            end
          end
        rescue VariableSubstitutor::FilterEngine::FilterFailureError
          # A KNOWN filter's own runtime failure stays with the value:
          # ansible templates a vars: value only when consumed, so an
          # unused one never raises (issue #1561); keeping raw text makes
          # a consumed one fail again at its use site.
          if loop_lenient
            # Lenient (looped-task pre-loop) mode: see build_vars_context's
            # loop_lenient_vars comment - the per-iteration re-render (with
            # `item` bound) or the zero-iteration skip owns the real verdict.
            vars_context.delete(key)
          else
            vars_context[key] = raw
          end
        rescue VariableSubstitutor::FilterEngine::UnknownFilterError
          # An unresolvable filter name is Jinja2's TemplateAssertionError,
          # raised while COMPILING the value - and ansible-core compiles a
          # task-level `vars:` entry only at the render that consumes it,
          # so one nothing consumes never fails (live-verified vs 2.21.6,
          # issue #2176: an unused bad-filter entry runs past where this
          # eager pre-render used to fail the task). Keeping the raw text
          # leaves the verdict with the value itself: the consuming render
          # raises it again, worded for that use site - "Error while
          # resolving value for 'KEY': Syntax error in template: No filter
          # named 'X'." inside the finalization chain, its innermost Origin
          # at this definition (nephelaiio.pip's
          # `pip_packages | default(_pip_packages_default)` set_fact:).
          vars_context[key] = raw
        rescue ex
          if lookup_failure?(ex) || ex.is_a?(VariableSubstitutor::UnknownTestError) ||
             ex.is_a?(VariableSubstitutor::TemplateSyntaxError) || ex.is_a?(KrikriJinja::TemplateError) ||
             ex.is_a?(PlusMinusOperandError)
            # Keep raw so the consuming render re-raises the real failure
            # (lookup #354; unknown test/template syntax and engine
            # TemplateError, verified vs ansible-core 2.21.6, whose
            # consumed form is the syntax/operator chain, not
            # "'bad' is undefined"). Deleting the key erased the real
            # failure into a plain undefined name at the use site.
            vars_context[key] = raw
          elsif render_failure?(ex)
            # Same raise-to-absent convention as before: a vars: expression
            # that legitimately raises is dropped rather than crashing the
            # whole task when when: would have skipped it. (Undefined
            # names never reach here: the lenient eager render records a
            # miss, and the strict probe below restores the raw value.)
            vars_context.delete(key)
          else
            raise ex
          end
        end
        if KrikriJinja.miss_count > signal_before
          # The probe is krikri-only: real ansible never templates a
          # task-level `vars:` value nothing consumes, so the reads it
          # makes must stay silent. A read the task DOES consume warns at
          # its own consuming render regardless (issue #1573,
          # vbotka.freebsd_ports' skipped debug task: its `msg:` block
          # reads a role default that spells a top-level fact).
          miss = VarSubstitutor.suppress_eager_scope_deprecations do
            Krikri::PythonFilterRunner.within_probe_render { strict_var_value_miss_message(raw, vars_context) }
          end
          vars_context[key] = raw if miss
        end
      end
    end

    # The strict-undefined probe for a task-level `vars:` VALUE (see
    # render_task_vars): returns ansible's error message when rendering
    # this value would CONSUME a missing attribute/undefined name, nil
    # otherwise. Whole-single-span strings probe as expressions; mixed
    # text probes as a strict template render; containers probe each
    # template-string leaf.
    private def strict_var_value_miss_message(raw : JSON::Any, vars_context : Hash(String, JSON::Any)) : String?
      r = raw.raw
      if r.is_a?(String)
        return nil unless r.includes?("{{") || r.includes?("{%") || r.includes?("{#")
        stripped = r.strip
        if VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
          Krikri.strict_undefined_probe_message(VarSubstitutor.whole_span_expression(stripped), vars_context)
        else
          VariableSubstitutor::JinjaRenderer.strict_render_undefined_message(r, vars_context)
        end
      elsif r.is_a?(Array)
        raw.as_a.each do |entry|
          miss = strict_var_value_miss_message(entry, vars_context)
          return miss if miss
        end
        nil
      elsif r.is_a?(Hash)
        raw.as_h.each_value do |entry|
          miss = strict_var_value_miss_message(entry, vars_context)
          return miss if miss
        end
        nil
      end
    end

    # *stop_at_miss*: set only by #render_task_vars' eager pass. Real
    # ansible-core templates a `vars:` value LAZILY, at the render that
    # consumes it, and that render walks a container in order and raises at
    # the FIRST leaf bottoming out at a name set nowhere - nothing after that
    # leaf renders, so the fact reads it would have made are never made. The
    # eager pass here records its reads for the consuming render to replay
    # (see VarSubstitutor#capture_var_deprecations), so it has to stop where
    # real stops rather than walk the rest of the value: timorunge
    # .freeipa_client's install options put an undefined `--domain=` leaf
    # first and a `default(ansible_fqdn)` leaf last, and real printed no
    # INJECT_FACTS_AS_VARS block at all where this pass recorded the last
    # item's read (issue #2252).
    private def render_task_var_value(value : JSON::Any, vars_context : Hash(String, JSON::Any), host_name : String, stop_at_miss : Bool = false, owner : String? = nil, site : String? = nil, substitutor : VarSubstitutor? = nil) : JSON::Any
      # One substitutor threaded through the whole recursion (#3299
      # follow-up): *vars_context* never changes across leaves (this
      # walk only reads it, building fresh result containers), and
      # VarSubstitutor#substitute resets its per-call span/memo state
      # on entry/exit while its evaluator/renderer are built once
      # lazily over the fixed @vars - so reuse across leaves is exact,
      # and saves a construction per string leaf.
      substitutor ||= VarSubstitutor.new(vars: vars_context, host_name: host_name)
      case raw = value.raw
      when Hash
        result_hash = Hash(String, JSON::Any).new
        raw.each do |k, v|
          miss_signal = KrikriJinja.miss_count
          result_hash[k] = render_task_var_value(v, vars_context, host_name, stop_at_miss, owner, site, substitutor)
          break if stop_at_miss && task_var_render_stops_at?(v, miss_signal, vars_context)
        end
        JSON::Any.new(result_hash)
      when Array
        rendered = Array(JSON::Any).new(raw.size)
        raw.each do |v|
          miss_signal = KrikriJinja.miss_count
          rendered << render_task_var_value(v, vars_context, host_name, stop_at_miss, owner, site, substitutor)
          break if stop_at_miss && task_var_render_stops_at?(v, miss_signal, vars_context)
        end
        JSON::Any.new(rendered)
      when String
        # Untrusted text (a `!unsafe` scalar or module output handed on
        # through vars: or a loop binding) is data, never a template. A
        # binding-aware verdict first: a same-text twin in another task or
        # file scope must not drop the mark, and an untagged declaration
        # must still render (#2918).
        unless raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")
          return value
        end
        if owner
          return UnsafeValues.with_native_type(value) if UnsafeValues.unsafe_for?(owner, raw, site)
        else
          return value if UnsafeValues.verbatim?(raw)
        end

        # A nested leaf of a container value registers itself as the value
        # being re-rendered (see VarSubstitutor.with_preparing_leaf), so a
        # fact read inside it lands at the LEAF's own declaration - issue
        # 1022's `params.files[0]` pointing at the list item, not the
        # `params:` key.
        rendered_value = VarSubstitutor.with_preparing_leaf(raw) do
          if native = evaluate_bare_mustache_preserving_type(raw, vars_context)
            native
          else
            rendered = substitutor.try(&.substitute(raw)) || VarSubstitutor.new(vars: vars_context, host_name: host_name).substitute(raw)
            parsed = if rendered.starts_with?('{') || rendered.starts_with?('[')
                       begin
                         JSON.parse(rendered)
                       rescue JSON::ParseException | ArgumentError
                         nil
                       end
                     end
            parsed || VariableSubstitutor::Rerender.rendered_value(raw, rendered)
          end
        end
        if (text = rendered_value.as_s?) && text != raw
          UnsafeValues.mark_rendered_output(text)
        end
        rendered_value
      else
        value
      end
    end

    # Whether the strict probe finds a consuming miss in *value*, i.e. real
    # ansible's in-order render would STOP right after it (see
    # render_task_var_value's *stop_at_miss*).
    # The cheap miss_count delta keeps the strict probe off every ordinary
    # leaf, and the probe is what tells a real miss from a legitimate one the
    # value forgives - a `default()`/`is defined`-guarded leaf renders in
    # real, so the render walks on past it.
    private def task_var_render_stops_at?(value : JSON::Any, miss_signal : Int32, vars_context : Hash(String, JSON::Any)) : Bool
      return false if KrikriJinja.miss_count == miss_signal
      !VarSubstitutor.suppress_eager_scope_deprecations do
        Krikri::PythonFilterRunner.within_probe_render { strict_var_value_miss_message(value, vars_context) }
      end.nil?
    end

    # A raw value that's EXACTLY one bare `{{ expr }}` span (nothing else
    # around it, no second span) can be evaluated straight to its real
    # JSON::Any type (bool/int/float/array/hash) via krikri-jinja's own
    # `evaluate_value!` instead of going through VarSubstitutor#substitute
    # (always returns a String) and then re-parsing - which only ever
    # attempted JSON.parse for a result starting with '{' or '[', silently
    # leaving a scalar bool/int/float as its Python-repr-style STRING
    # ("True"/"False", from the engine's own str(bool) rendering) instead of a
    # real JSON::Any bool. Found via robertdebock.tomcat's own `import_role:
    # name: robertdebock.service` vars: (`enabled: "{{ instance.
    # service_enabled | default(tomcat_service_enabled) }}"` - a real bool
    # default, filter chain and all) - `item.enabled is boolean` failed the
    # included role's own assert.yml because "enabled" was landing as the
    # STRING "True", same bug class as the well-documented Python-repr-list
    # one (apt.cr/package.cr/pip.cr/find.cr), just for a scalar bool here.
    # `render_include_role_vars`/`render_task_vars` had the identical
    # narrow-heuristic gap; shared here so both get the fix in one place.
    # Falls back to nil (caller does its usual String-based rendering) for
    # anything krikri-jinja can't evaluate this way, or that isn't a single bare
    # span to begin with.
    private def evaluate_bare_mustache_preserving_type(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      return nil if UnsafeValues.verbatim?(raw)
      stripped = raw.strip
      return nil unless stripped.starts_with?("{{") && stripped.ends_with?("}}")

      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.includes?("{{") || inner.includes?("}}")

      VariableSubstitutor::JinjaRenderer.evaluate_structured(
        inner, vars_context, strict: true
      )
    rescue ex
      raise ex unless structured_evaluate_failure?(ex)
      nil
    end
  end
end
