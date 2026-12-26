require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # environment: - strict-undefined substitution for both accepted
    # forms, meant to run inside the same protected "finalization of task
    # args" block as substitute_task_params so a referenced-but-undefined
    # variable FAILS the task (Ansible: "Error processing keyword
    # 'environment': 'proxy_env' is undefined") instead of rendering the
    # lenient "undefined" sentinel into an env var, ryandaniels.
    # server_update_reboot round 300094. Dict form: keys and values are
    # each templated strictly (Ansible templates the keyword's whole
    # value). String form (`environment: "{{ proxy_env }}"`): a single
    # bare {{ }} span resolves natively so a variable holding a dict
    # stays a dict; anything else must render to a JSON object.
    private def substitute_task_environment(task : Task, substitutor : VarSubstitutor) : Hash(String, String)?
      return nil if task.inherited_environment.empty? && !task.environment && !task.environment_raw

      merged = Hash(String, String).new
      # The entry being rendered, for the failure's Origin.
      current : {String?, String} = {nil, ""}
      begin
        # Ansible's environment: keyword is extend=True down the
        # play > block > task chain: every layer's dict merges onto the
        # previous one with the innermost value winning per variable,
        # and a layer that cannot be turned into a dict is skipped (see
        # substitute_environment_raw), not fatal for the whole chain.
        task.inherited_environment.each_with_index do |layer, index|
          if layer.is_a?(Hash(String, String))
            origins = task.inherited_environment_origins[index]?
            layer.each do |key, value|
              current = {key, value}
              resolved_key, resolved_value = substitute_environment_entry(key, value, substitutor, origins.try(&.[key]?))
              merged[resolved_key] = resolved_value
            end
          else
            current = {nil, layer.as(String)}
            if resolved = substitute_environment_raw(layer.as(String), substitutor, task)
              merged.merge!(resolved)
            end
          end
        end

        if env = task.environment
          env.each do |key, value|
            current = {key, value}
            resolved_key, resolved_value = substitute_environment_entry(
              key, value, substitutor, {task.source_file, task.source_line})
            merged[resolved_key] = resolved_value
          end
        elsif raw = task.environment_raw
          current = {nil, raw}
          merged.merge!(substitute_environment_raw(raw, substitutor, task) || Hash(String, String).new)
        end
        merged
      rescue e : UndefinedVariableError | ExpressionFailure | VariableSubstitutor::FilterEngine::FilterFailureError
        # ansible-core 2.19 prefixes the fatal msg with "Task failed: "
        # (live-captured), the same wrapping the name:/become: keyword
        # failures use - finalize_args_failure_message passes an
        # already-prefixed message through unchanged.
        error = EnvironmentKeywordError.new(e.message, current[0], current[1],
          e.as?(UndefinedVariableError).try(&.blamed_name))
        error.plugin_failure = !e.is_a?(UndefinedVariableError)
        raise error
      end
    end

    # One entry of an environment: dict, rendered with the entry registered
    # as the fiber's templated param. ansible-core templates the keyword's
    # leaves as tagged YAML scalars, so a top-level fact read inside one
    # prints the INJECT_FACTS_AS_VARS block Origin'd at THAT entry's value
    # token - robertdebock.sudo_pair's
    # `PATH: "{{ ansible_env.PATH }}:/usr/local/bin"` reports
    # tasks/main.yml:30:11 in check mode (issue #1526) - and each entry is
    # its own templating operation, so two fact-reading entries print one
    # block each (live-verified vs 2.21.6). Without the registration the
    # read has no placeable Origin here and the block vanished.
    #
    # *site* is the entry's own (file, line): a task's own keyword points at
    # the task, while a layer inherited from the play or an enclosing block
    # points at the layer's own statement, where real templated it
    # (lfit.python-install's block-level
    # `PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'`, issue #2249). A layer
    # entry whose position the parser could not record passes nil and
    # renders unregistered, so its reads stay silent rather than being
    # pinned to the wrong token.
    private def substitute_environment_entry(key : String, value : String, substitutor : VarSubstitutor, site : {String?, Int32}?) : {String, String}
      return {substitutor.substitute(key, strict: true), substitutor.substitute(value, strict: true)} unless site

      VarSubstitutor.set_current_task_param(site[0], site[1], key, value)
      begin
        {substitutor.substitute(key, strict: true), substitutor.substitute(value, strict: true)}
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # The string form of one environment: layer (`environment:
    # "{{ proxy_env }}"`): a single bare {{ }} span resolves natively so
    # a variable holding a dict stays a dict; anything else must render
    # to a JSON object. Ansible never fails a task over an environment
    # value it cannot turn into a dict - it prints "could not parse
    # environment value, skipping: <repr of the whole layer list>" and
    # still runs the task with no extra env. The warning covers every
    # unparseable shape ansible-playbook 2.19.11 shows it for: an
    # empty/whitespace raw string (`environment: ""` warns `['']`), a
    # template rendering to a non-JSON string (`environment: "foo bar"`
    # warns `['foo bar']` and the task succeeds), and a template
    # rendering to non-object JSON (`proxy_env: []`,
    # ryandaniels.connectivity_test). The repr covers the whole layer
    # list - play and block layers first, then the task's own - because
    # Ansible's environment keyword is extend/prepend, so that list IS
    # the value it fails to parse (`[{'PLAY_VAR': 'one'},
    # '{{ proxy_env }}']`). Ansible prints each distinct message once
    # per run, which emit_display_warning dedupes the same way. A bare
    # `environment:` key never reaches here - the parser leaves
    # environment_raw nil for a null value - so no warning fires for
    # it, and a template rendering to `omit` stays silent the same way
    # (omit means "deliberately no environment", not "couldn't parse").
    # Every failure path returns nil (never raises); an empty raw string
    # warns the same way (bare `environment:` key) instead of crashing
    # JSON.parse.
    private def substitute_environment_raw(raw : String, substitutor : VarSubstitutor, task : Task) : Hash(String, String)?
      stripped = raw.strip
      if stripped.empty?
        warn_unparsed_environment(task)
        return nil
      end
      native = if VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
                 VariableSubstitutor::VariableLookup.new(substitutor.vars).resolve(VarSubstitutor.whole_span_expression(stripped))
               end

      resolved_object = native.try(&.as_h?)
      unless resolved_object
        rendered = native ? native.to_s : substitutor.substitute(raw, strict: true)
        # Ansible drops the whole environment when its template renders
        # to `omit` (e.g. `environment: "{{ proxy_env | default(omit) }}"`
        # with proxy_env undefined) instead of passing the omit marker
        # through, which would fail JSON parsing downstream. No warning
        # here either: omit means "deliberately no environment", not
        # "couldn't parse".
        return nil if rendered.includes?(OMIT_SENTINEL)
        # A literal non-JSON string (`environment: "foo bar"`) must
        # warn like any other unparseable value, not crash: Ansible
        # never fails the task here (2.19.11: `['foo bar']`, task
        # succeeds).
        parsed = begin
          JSON.parse(rendered)
        rescue JSON::ParseException
          warn_unparsed_environment(task)
          return nil
        end
        object = parsed.as_h?
        # Ansible never fails a task over a non-dict environment
        # value - it just warns "could not parse environment value,
        # skipping" and treats the environment as empty. The common
        # trigger is a role default like `proxy_env: []`, meant to be
        # overridden by the caller with a real dict but left as an
        # empty list otherwise (ryandaniels.connectivity_test round
        # 601446: the whole package: task failed here in krikri while
        # ansible-playbook just installed the packages with no
        # extra env). Confirmed against ansible-core 2.19 for `[]`, a
        # non-empty list, and a plain string - none of those raise.
        unless object
          warn_unparsed_environment(task)
          return nil
        end
        resolved_object = object
      end

      # Ansible renders a string-form environment one level deeper than a
      # bare variable read: the resolved dict's keys and values go through
      # the template engine again before reaching the task, so a role
      # variable like bootstrap_environment whose VALUES are themselves
      # templates (`PKG_HOME: "{{coreos_pkg_home}}"`,
      # sigma.coreos-bootstrap issue #831) reaches the script fully
      # rendered. Passing the raw nested templates through instead made
      # the traced script see `stat -c %U '{{coreos_pkg_home}}'` and curl
      # a malformed `{{coreos_pypy_url}}/...` URL (curl exit 3) where
      # ansible failed later at the checksum step (rc 1) with different
      # output. Strict, like the dict form above: an undefined nested
      # name fails the task through the same environment-keyword error
      # wrapping in substitute_task_environment.
      stringified = Hash(String, String).new
      resolved_object.each do |key, value|
        raw_value = value.as_s? ? value.as_s : value.to_s
        stringified[substitutor.substitute(key, strict: true)] = substitutor.substitute(raw_value, strict: true)
      end
      stringified
    end

    # The warning payload for an environment value that could not be
    # turned into a dict covers the WHOLE layer list (Ansible's
    # environment keyword is extend/prepend, so the value being parsed
    # is play and block layers first, then the task's own), e.g.
    # 2.19.11 prints "[{'PLAY_VAR': 'one'}, '{{ proxy_env }}']" for a
    # play-level dict environment plus a task-level template that
    # rendered to a non-dict. String layers stay as their raw
    # (unrendered) text, the same way Ansible shows the template
    # itself, not its result.
    private def warn_unparsed_environment(task : Task) : Nil
      repr = ResultDisplay.python_repr(environment_layer_values(task))
      ResultDisplay.emit_display_warning("could not parse environment value, skipping: #{repr}")
    end

    # The keyword's whole value as ansible holds it: every layer, outermost
    # first, unrendered.
    private def environment_layer_values(task : Task) : JSON::Any
      layers = [] of JSON::Any
      task.inherited_environment.each do |layer|
        layers << case layer
        when Hash(String, String)
          hash = JSON::Any.new({} of String => JSON::Any)
          layer.each { |key, value| hash.as_h[key] = JSON::Any.new(value) }
          hash
        else
          JSON::Any.new(layer.as(String))
        end
      end
      if env = task.environment
        hash = JSON::Any.new({} of String => JSON::Any)
        env.each { |key, value| hash.as_h[key] = JSON::Any.new(value) }
        layers << hash
      elsif raw = task.environment_raw
        layers << JSON::Any.new(raw)
      end
      JSON::Any.new(layers)
    end

    # An enclosing block:'s `name:` keyword - strict-undefined templating
    # of the whole enclosing chain (outermost first) at child-execution
    # time, raising the same failure shape the `environment:` handler
    # above produces: ansible-core 2.19 fails the child task with
    # "Task failed: Error processing keyword 'name': 'container_name' is
    # undefined" when the block name's chain bottoms out at a variable
    # set nowhere (round 813203, ikke_t.podman_container_systemd run
    # without grafana_podman's `container_name` above it - this engine
    # rendered the block name leniently for display and kept executing
    # deep into the role, diverging on every counter after). The strict
    # substitute reports the INNERMOST missing name (see
    # raise_if_nested_value_undefined), matching Ansible. Only
    # fires when the child actually goes to run: Ansible finalizes
    # the block name after the child's own `when:` passes, so a
    # when-skipped child sails through and the failure lands on the next
    # child that runs (live-verified against 2.19.11). A task's OWN name
    # stays lenient - Ansible banners it as "<< error 1 - 'nope' is
    # undefined >>" and still runs/skips it normally.
    private def substitute_block_name_chain(task : Task, substitutor : VarSubstitutor) : Nil
      return unless chain = task.block_name_chain

      chain.each_with_index do |raw_name, idx|
        next unless raw_name.includes?("{{")
        begin
          substitutor.substitute(raw_name, strict: true)
        rescue e : UndefinedVariableError
          # The chain's middle link must point at the failing BLOCK's own
          # `name:` value, which no scan of the child task's source can
          # find - the parser carries each entry's position alongside.
          origin = task.block_name_chain_origins.try { |origins| origins[idx]? }
          raise BlockNameKeywordError.new(e.message || "", origin, e.blamed_name)
        end
      end
    end

    # A block `name:` keyword's strict-undefined failure: ansible-core
    # 2.19 fails the child at the KEYWORD level, not as a "Finalization
    # of task args" failure - the fatal msg stays the bare keyword text
    # (finalize_args_failure_message passes any "Task failed:" message
    # through unchanged) and the [ERROR] block is the three-link keyword
    # chain: "Task failed." at the child task, "Error processing keyword
    # 'name'." at the BLOCK's name value, and the bare "'X' is undefined"
    # at the variable DEFINITION whose own value references the missing
    # name (the become_user keyword chain's conversion_origin mechanism,
    # issue #209). Routing through the generic finalization shape instead
    # printed a "Finalization of task args for '<module>' failed" middle
    # link ansible never shows, plus a spurious second "Module failed"
    # block.
    private def block_name_keyword_failure_json(ex : BlockNameKeywordError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      conversion = ex.conversion
      result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
        "keyword"           => JSON::Any.new(ex.keyword),
        "conversion"        => JSON::Any.new(conversion),
        "origin"            => JSON::Any.new(ex.keyword_origin),
        "conversion_origin" => JSON::Any.new(undef_chain_origin_block(task, conversion)),
      } of String => JSON::Any)
      result
    end
  end
end
