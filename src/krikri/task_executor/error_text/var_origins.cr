require "../executor_vars_context"

module Krikri
  class TaskExecutor
    # The VarOrigin of the layer that actually supplies *name*'s value
    # for this task/host - replaying build_vars_context's exact merge
    # sequence (including the registered-var skip that lifts registered
    # results above the role-var layers) and returning the winning
    # layer's origin. nil when the winner has no known origin (runtime
    # values - registered results, facts, set_fact - and definitions no
    # source map covers): the warning block for such a context is then
    # omitted, never mislabeled.
    #
    # runtime_marker (used only by the conditional-value origin
    # decoration): the runtime layers report RuntimeVarOrigin instead of
    # nil - real's data lineage for those values labels the conditional
    # error with the when: token itself (originally live-verified 2.19.11), which
    # the caller resolves from the marker - and a set_fact value rides
    # its recorded @set_fact_origins entry. The name-template warning
    # callers keep the default (nil), so their behavior is untouched.
    private def var_origin_for(task : Task, host : Host, name : String, runtime_marker : Bool = false) : VarOrigin?
      winner : VarOrigin? = nil
      have = false
      set = ->(origin : VarOrigin?) do
        have = true
        winner = origin
      end

      # baseA, in its own merge order: play vars, inventory host vars,
      # registered results, then facts fill-only. The ORIGIN follows
      # ansible's precedence, where play vars outrank inventory host vars:
      # with both defined, real labels the play var's line (originally
      # live-verified 2.19.11). baseA's value merge lets the host var overwrite the play
      # var's value, which is a separate divergence and not a precedence
      # claim made here.
      if @play_vars.has_key?(name)
        set.call(@play_var_origins[name]?)
      elsif host.vars.has_key?(name)
        set.call(host.var_origins[name]?)
      end
      registered = @registered_vars[host.name]
      if registered.has_key?(name)
        set.call(runtime_marker ? RuntimeVarOrigin.new : nil)
      end
      if !have && @facts[host.name].has_key?(name)
        set.call(runtime_marker ? RuntimeVarOrigin.new : nil)
      end

      # The two fill-only defaults layers: task.role_defaults applied
      # first, so it wins what it has.
      if !have && (rd = task.role_defaults) && rd.has_key?(name)
        set.call(task.role_default_origins[name]?)
      end
      if !have && (@all_role_defaults.has_key?(name) || @dyn_public_defaults.has_key?(name))
        set.call(@all_role_default_origins[name]? || @dyn_public_default_origins[name]?)
      end

      # vars_files overwrite the whole baseA but lose to the role-var and
      # task-var layers. The cache key string is built only inside the
      # `has_key?` branch that needs it (issue #3299).
      if (vf = load_vars_files(host)) && vf.has_key?(name)
        set.call(@vars_files_origins_cache[vars_files_cache_key(host)]?.try(&.[name]?))
      end

      # Role vars in real's order (2.21.6, #3294): exports (play-wide)
      # merge before this role's own vars, so own vars win; both skip a
      # registered result (build_vars_context does the same).
      if (@all_role_vars.has_key?(name) || @dyn_public_vars.has_key?(name)) && !registered.has_key?(name)
        set.call(@all_role_var_origins[name]? || @dyn_public_var_origins[name]?)
      end
      if (rv = task.role_vars) && rv.has_key?(name) && !registered.has_key?(name)
        set.call(task.role_var_origins[name]?)
      end

      if task.vars.has_key?(name)
        set.call(task.vars_origins[name]?)
      end

      # baseB (included_vars/facts/set_facts) and -e/--extra-vars are the
      # final words; their values are never raw templates with a
      # knowable file origin - EXCEPT an include_vars: file's values
      # (real points the Origin at the included file's own value line,
      # originally live-verified vs 2.19.11) and an `-e @file` value (origin: the
      # file's value position).
      if base_context_b_for(host).has_key?(name)
        # A set_fact value carries its own origin (the value token in the
        # set_fact task's source file); the other baseB members with no
        # recorded origin (failure_vars) get the runtime marker.
        set.call(@set_fact_origins[host.name]?.try(&.[name]?) || (runtime_marker ? RuntimeVarOrigin.new : nil))
      end
      if (iv = @included_vars[host.name]?) && iv.has_key?(name)
        set.call(@included_var_origins[host.name]?.try(&.[name]?))
      end
      if @extra_vars.has_key?(name)
        raw = @extra_vars[name]
        set.call(@extra_var_origins[name]? || TextVarOrigin.new("<CLI option '-e'>", raw.as_s? || raw.to_s))
      end

      have ? winner : nil
    end

    # The Origin block of the value being re-rendered when a top-level fact
    # is read through it (see VarSubstitutor#fact_read_origin): real points
    # that warning at the DEFINING site of the value that names the fact,
    # so a role default reports its own defaults/main.yml line and value
    # column, not the task param that merely read the variable
    # (live-verified vs 2.21.6, issue #961). *leaf* is the key/index path
    # of a NESTED leaf below that value (empty for the whole value) - real
    # tags every stored value with its own defining position, nested
    # scalars included, so a fact read inside a container's template leaf
    # points at the LEAF's own declaration (issue #1030, Turgon37.bind's
    # `bind__zones_entry_default['SOA']['data']['serial']`). A layer
    # var_origin_for cannot place (a runtime value, a CLI extra var) yields
    # nil and the read stays silent rather than being mis-attributed.
    private def re_rendered_value_origin_block(task : Task, host : Host, name : String, leaf : Array(String) = [] of String) : String?
      origin = var_origin_for(task, host, name)
      return nil unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
      unless leaf.empty?
        return nil unless pos = nested_value_leaf_pos(origin, leaf)
        origin = FileVarOrigin.new(origin.path, pos[0], pos[1])
      end
      # The warning printer adds the blank line after the block itself, so
      # the excerpt's own trailing newline has to go (real's Origin block is
      # followed by exactly one blank line).
      var_origin_block(origin).chomp
    end

    # The source position of the nested leaf at *components* below the
    # value node *origin* marks, by descending the defining file's YAML
    # source map key-by-key from that node - the same descent
    # #templated_value_lineage_origin performs along a variable-access
    # chain. nil when the map has no node there (or the file cannot be
    # scanned), so an unplaceable leaf never mislabels its warning.
    private def nested_value_leaf_pos(origin : FileVarOrigin, components : Array(String)) : YamlSourceMap::Pos?
      map = cached_yaml_source_map(origin.path)
      descend_yaml_source_map(map, origin.line, origin.column, components)
    rescue File::Error | ArgumentError
      nil
    end

    # The file position real attributes a TEMPLATED include_role role-name
    # to: ansible-core 2.19 tags every YAML-sourced scalar with its
    # defining position and the tag SURVIVES plain container access, so a
    # name that is a pure variable-access chain (`{{ lib_map[role] }}`)
    # fails role resolution with the FINAL accessed scalar's own Origin -
    # the mapped value's position in the defining file, not the include
    # task's (originally live-verified vs 2.19.11, vbotka.rsnapshot's
    # `{{ rsnapshot_ansible_lib[ansible_role_name] }}`). A name whose
    # value a filter or operator DERIVED (`{{ lib_name | upper }}`) drops
    # the tag, and real falls back to the name value's own task-file
    # position - which is what this engine already prints, so every shape
    # this cannot attribute (non-chain expression, a base variable with no
    # file origin, a chain that does not reproduce the rendered name)
    # returns nil and the caller keeps that fallback. Never raises.
    private def templated_value_lineage(task : Task, host : Host, raw_name : String, rendered_name : String, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor, rendered_native : JSON::Any? = nil) : {VarOrigin, Array(String), JSON::Any}?
      return nil unless (match = raw_name.match(/\A\{\{(.*)\}\}\z/m))
      chain = ValueOriginChain.parse?(match[1]) || return nil

      base_origin = var_origin_for(task, host, chain.base)
      return nil unless base_origin.is_a?(FileVarOrigin) || base_origin.is_a?(TextVarOrigin)
      return nil if base_origin.is_a?(FileVarOrigin) && base_origin.column <= 0
      value = vars_context[chain.base]? || return nil

      # Resolve every dynamic subscript first - the value walk and the
      # source-map descent must agree on one component sequence.
      components = [] of String
      chain.steps.each do |step|
        case step.kind
        when :dynamic
          rendered = substitutor.substitute("{{ #{step.text} }}")
          return nil if rendered.includes?("{{") || rendered.strip == LENIENT_UNDEFINED_SENTINEL
          components << rendered.strip
        else
          components << step.text
        end
      end

      # Walk the merged value along the chain; a step that is neither a
      # mapping key nor an in-range sequence index means the rendered
      # name did not come from this shape - unattributable.
      components.each do |component|
        if (hash = value.as_h?) && (next_value = hash[component]?)
          value = next_value
        elsif (array = value.as_a?) && component =~ /\A\d+\z/ && (position = component.to_i?) && position < array.size
          value = array[position]
        else
          return nil
        end
      end
      if rendered_native
        return nil unless value == rendered_native
      else
        return nil unless value.as_s? == rendered_name
      end
      {base_origin, components, value}
    end

    private def templated_value_lineage_origin(task : Task, host : Host, raw_name : String, rendered_name : String, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor, rendered_native : JSON::Any? = nil) : {String, Int32, Int32}?
      lineage = templated_value_lineage(task, host, raw_name, rendered_name, vars_context, substitutor, rendered_native) || return nil
      base_origin, components, _value = lineage
      return nil unless base_origin.is_a?(FileVarOrigin)

      # The base origin's position locates the base value node in its own
      # file's source map; the chain then descends key-by-key to the
      # final scalar's own position.
      begin
        map = cached_yaml_source_map(base_origin.path)
      rescue File::Error | ArgumentError
        return nil
      end
      pos = descend_yaml_source_map(map, base_origin.line, base_origin.column, components) || return nil
      {base_origin.path, pos[0], pos[1]}
    rescue
      # An origin label must never turn a role-not-found failure into a
      # crash - any surprise (templating quirk, unexpected value shape)
      # just leaves the caller on its existing fallback.
      nil
    end

    private def templated_value_lineage_origin_block(task : Task, host : Host, raw_name : String, rendered_name : String, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor, rendered_native : JSON::Any? = nil) : String?
      lineage = templated_value_lineage(task, host, raw_name, rendered_name, vars_context, substitutor, rendered_native) || return nil
      base_origin, components, value = lineage
      if base_origin.is_a?(FileVarOrigin)
        begin
          map = cached_yaml_source_map(base_origin.path)
        rescue File::Error | ArgumentError
          return nil
        end
        pos = descend_yaml_source_map(map, base_origin.line, base_origin.column, components) || return nil
        ErrorBlock.origin_context(base_origin.path, pos[0], pos[1])
      elsif base_origin.is_a?(TextVarOrigin)
        text = value.as_s? || ResultDisplay.python_repr(value)
        var_origin_block(TextVarOrigin.new(base_origin.label, text)).chomp
      end
    rescue
      nil
    end
  end
end
