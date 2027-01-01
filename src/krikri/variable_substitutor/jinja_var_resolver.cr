require "json"
require "krikri-jinja/krikri_jinja"
require "./jinja_renderer"
require "./omit_value"
require "../ansible_value_tags"

module Krikri
  module VariableSubstitutor
    # Supplies a renderer's variable scope to krikri-jinja one name at a
    # time, preparing each value (recursive re-templating, undefined
    # detection) only when an expression actually reads it. Scopes run into
    # the thousands of entries on a real hardening role while an expression
    # reads a handful, so converting eagerly would dominate evaluation.
    #
    # Precedence matches the Jinja engine context this replaces: the `vars` magic
    # dict wins over a real variable named "vars"; a real variable wins over
    # the `omit` sentinel; anything else is left to the engine's globals and
    # then its undefined value.
    class JinjaVarResolver < KrikriJinja::VariableResolver
      # Magic variables ansible builds from plain Python values/facts rather
      # than YAML scalars; the rest of the scope's names came from YAML/CLI.
      MAGIC_PLAIN_VARS = %w[
        inventory_hostname inventory_hostname_short group_names ansible_host
        role_name ansible_role_name ansible_parent_role_names ansible_play_role_names
        role_names ansible_role_names role_uuid ansible_playbook_python
        ansible_collection_name ansible_dependent_role_names ansible_config_file
        role_path ansible_search_path ansible_facts hostvars groups
        ansible_play_hosts_all ansible_play_hosts ansible_play_batch play_hosts
        ansible_version ansible_failed_hosts ansible_module_compression
        ansible_check_mode ansible_diff_mode ansible_verbosity
        ansible_inventory_sources ansible_run_tags ansible_skip_tags ansible_forks
        environment vars omit playbook_dir inventory_file inventory_dir
        ansible_connection ansible_ssh_host ansible_port ansible_ssh_port
        ansible_user ansible_ssh_user ansible_private_key_file ansible_ssh_private_key_file
        ansible_delegated_vars
      ]

      # Whether a variable NAME from this scope carries an ansible datatag.
      # Shared with the hand-rolled ConditionalEvaluator path, which resolves
      # operands as JSON and still needs the same provenance rule.
      def self.yaml_tagged_name?(host : String?, name : String, container : Bool = false) : Bool
        if VarSubstitutor.set_fact_var_name?(host, name)
          if container
            text = VarSubstitutor.set_fact_value_text(host, name)
            return false if text && text.includes?("from_json")
          end
          return true
        end
        return false if VarSubstitutor.resolved_var_name?(host, name)
        return false if MAGIC_PLAIN_VARS.includes?(name)
        true
      end

      @cache = {} of String => KrikriJinja::AnyValue
      # A container prepared under a subscript (`p[chosen]`) renders only the
      # reached members (issue #3007); these record WHICH paths that cached
      # value holds, so a later whole-value read in the same render (a
      # template file's second `{{ p }}`) renders the rest instead of
      # serving raw stored text. Names absent here are fully rendered.
      @partial_paths = {} of String => Array(Array(String))
      @partial_prepared = {} of String => JSON::Any
      @vars_dict_key_only = false

      # Depth of the whole-`vars`-dict materialization in progress (see
      # build_vars_dict): that pass resolves EVERY name whether the
      # template reads it or not, and ansible's top-level-fact
      # deprecation only fires for names a template actually reads, so
      # materialization must stay silent (otherwise any `vars`-using
      # template would deprecate every gathered fact at once). Keyed per
      # FIBER and a depth rather than one flag: a sibling host's genuine
      # read must keep warning while another host's template materializes
      # the dict, and preparing a var's own templated value during the
      # pass constructs further resolvers that can nest another
      # materialization, which must not clear its parent's guard on the
      # way out.
      @@materializing_vars = {} of Fiber => Int32

      def self.materializing_vars? : Bool
        (@@materializing_vars[Fiber.current]? || 0) > 0
      end

      def self.note_materializing_vars(delta : Int32) : Nil
        depth = (@@materializing_vars[Fiber.current]? || 0) + delta
        if depth > 0
          @@materializing_vars[Fiber.current] = depth
        else
          @@materializing_vars.delete(Fiber.current)
        end
      end

      # *strict*: the probe-style engine evaluations (evaluate_structured
      # with strict: true) need a demoted unresolvable value to reach the
      # engine as a STRICT Undefined, so consuming it (`~` concat,
      # arithmetic) raises there the way real Jinja's strict undefined
      # does - the lenient render path must keep stringifying to "",
      # and `default()`-tolerated shapes must stay tolerated
      # (live-verified vs 2.19.11: `badvar: "{{ undefined_deep }}"`
      # fails `"{{ 'a' ~ badvar ~ 'b' }}"` arg finalization but renders
      # `"{{ badvar | default('x') }}"` fine). Without the flag the probe
      # evaluation silently stringified the demoted value and the chain
      # failure never surfaced.
      def initialize(@raw_vars : Hash(String, JSON::Any), @substitutor : VarSubstitutor,
                     @strict : Bool = false, @extra_values : Hash(String, KrikriJinja::AnyValue)? = nil)
      end

      def resolve(name : String) : KrikriJinja::AnyValue? # ameba:disable Metrics/CyclomaticComplexity
        if cached = @cache[name]?
          # ansible's deprecation tags fire on the READ, not on the value's
          # preparation. One substitutor renders every param of a task, so a
          # later param reading a name this resolver already prepared is
          # still its own templating operation, and real prints its own
          # block (#1249: yum_repository's baseurl and gpgkey both read
          # `ansible_distribution` and real warns once per param). The
          # per-operation records in VarSubstitutor keep a repeated read
          # inside ONE operation silent, exactly like real's per-tag
          # first-access rule.
          if rendered = @partial_paths[name]?
            if updated = refresh_partial(name, rendered)
              note_resolved_name(name)
              return updated
            end
          end
          note_resolved_name(name)
          return cached
        end
        if extra = @extra_values
          if extra_value = extra[name]?
            @cache[name] = extra_value
            return extra_value
          end
        end
        value = if name == "vars"
                  # ansible-core 2.21's internal-`vars`-dict deprecation
                  # (vars/manager.py's _DEPRECATE_VARS tag on the dict and
                  # every value inside it): resolving this name IS the
                  # tagged dict read, so this is where real prints the
                  # block - Origin'd at whatever value was being templated
                  # at that moment (VarSubstitutor#vars_dict_read_origin),
                  # issue #1028.
                  VarSubstitutor.emit_vars_dict_deprecation(VarSubstitutor.vars_dict_read_origin)
                  build_vars_dict
                elsif @raw_vars.has_key?(name)
                  # ansible-core 2.19.11 emits the play_hosts read
                  # deprecation each time the magic variable resolves, even
                  # reached through the `vars` dict's own materialization -
                  # both funnel through this per-name resolution. The
                  # Origin comes from the fiber's current render/param
                  # context (play_hosts_read_origin); reads with no
                  # reproducible Origin stay silent.
                  Krikri::ResultDisplay.emit_play_hosts_deprecation(VarSubstitutor.play_hosts_read_origin) if name == "play_hosts"
                  emit_fact_deprecation(name)
                  # A task `vars:` value that rendered eagerly at
                  # vars-context build recorded its fact readings for the
                  # render that CONSUMES it (see
                  # VarSubstitutor.capture_var_deprecations) - this
                  # resolution is that consuming render. Not during `vars`
                  # dict materialization: resolving every name to build the
                  # dict consumes nothing.
                  VarSubstitutor.flush_pending_var_deprecations(name) unless JinjaVarResolver.materializing_vars?
                  convert(name)
                elsif name == "omit"
                  KrikriJinja::AnyValue.new(Krikri::OmitValue::INSTANCE)
                end
        @cache[name] = value if value && !(name == "vars" && @vars_dict_key_only)
        value
      end

      private def convert(name : String) : KrikriJinja::AnyValue
        raw = @raw_vars[name]
        paths = partial_render_paths(name, raw)
        boxed_cell = [] of KrikriJinja::AnyValue?
        if name == "hostvars"
          # Hostvars members that bottom out at an unset name are recorded
          # as deferred leaves; keep the scope open through box_prepared so
          # engine_value_from_json turns that raw member into an undefined
          # marker carrying the leaf's message (and Origin when known).
          return VarSubstitutor.with_deferred_leaf_scope do
            prepared = JinjaRenderer.prepare_hostvars(raw, @substitutor, paths: paths)
            if prepared && paths
              @partial_paths[name] = normalize_access_paths(paths)
              @partial_prepared[name] = prepared
            end
            box_prepared(name, raw, prepared, boxed_cell)
          end
        end
        prepared = JinjaRenderer.prepare_var(raw, @substitutor, name, boxed_cell)
        if prepared && paths
          @partial_paths[name] = normalize_access_paths(paths)
          @partial_prepared[name] = prepared
        end
        box_prepared(name, raw, prepared, boxed_cell)
      end

      private def box_prepared(name : String, raw : JSON::Any, prepared : JSON::Any?,
                               boxed_cell : Array(KrikriJinja::AnyValue?)) : KrikriJinja::AnyValue
        unless prepared
          unless @strict
            return KrikriJinja::AnyValue.new(KrikriJinja::Undefined.new(name))
          end
          undefined = KrikriJinja::StrictUndefined.new(name, chainable: true)
          if (raw_text = raw.raw).is_a?(String) && Krikri.templated_text?(raw_text)
            # The variable's own template bottomed out at a missing name:
            # carry that innermost failure as the strict undefined's hint,
            # so consuming it reports what real names (`'nope' is
            # undefined` from `bad: '{{ nope }}'`), not the outer variable.
            if failure = strict_resolve_hint(raw_text)
              # Only a plain missing-name bottom-out becomes the hint; an
              # operand/runtime failure from the template keeps its own
              # evaluation path (e.g. issue #1822's UndefinedMarker concat).
              if failure.message.matches?(/\A'[^']+' is undefined\z/)
                undefined.hint = failure.message
                undefined.name = failure.blamed_name if failure.blamed_name
              end
            end
          end
          return KrikriJinja::AnyValue.new(undefined)
        end
        # The read's own provenance: a filter that deprecates its INPUT
        # (from_yaml/from_yaml_all) prints the tag of the value it got, which
        # is this variable's - or a nested leaf's - defining position (see
        # VarSubstitutor#opaque_value_origin).
        VarSubstitutor.note_prepared_value(@substitutor.host_name, name, raw, prepared)
        # The Python object real's templar would hand this read (a tuple from
        # dictsort, a Markup from safe) when the JSON store could not keep it.
        value = if (boxed = boxed_cell.first?)
                  boxed
                else
                  JinjaRenderer.engine_value_from_json(prepared)
                end
        AnsibleValueTags.mark(value, yaml_tagged_variable?(name, value))
        value
      end

      private def strict_resolve_hint(raw : String) : Krikri::StrictUndefinedFailure?
        depth = (@@strict_hint_depth[Fiber.current]? || 0)
        return nil if depth >= 16
        @@strict_hint_depth[Fiber.current] = depth + 1
        begin
          JinjaRenderer.strict_render_undefined_failure(raw, @raw_vars)
        rescue e
          VariableSubstitutor::Rerender.re_raise_recursion(e)
          nil
        ensure
          if depth == 0
            @@strict_hint_depth.delete(Fiber.current)
          else
            @@strict_hint_depth[Fiber.current] = depth
          end
        end
      end

      @@strict_hint_depth = {} of Fiber => Int32

      # Whether a resolved variable's value reaches a filter as an
      # ansible-tagged Python object. Static YAML/CLI/layer values are tagged
      # recursively; register/fact/magic values are plain; set_fact scalar
      # results are tagged when finalized, while a container built through
      # from_json keeps plain leaves (issue #3511).
      private def yaml_tagged_variable?(name : String, value : KrikriJinja::AnyValue) : Bool
        container = value.raw.is_a?(Array) || value.raw.is_a?(Hash) || value.raw.is_a?(KrikriJinja::TupleValue)
        JinjaVarResolver.yaml_tagged_name?(@substitutor.host_name, name, container)
      end

      # The subscript paths a container is first prepared through, or nil
      # when that preparation is not narrowed (a whole-value read, a
      # non-container, or a deferred-container pass that never runs leaves).
      private def partial_render_paths(name : String, raw : JSON::Any) : Array(Array(String))?
        return nil unless raw.raw.is_a?(Hash) || raw.raw.is_a?(Array)
        return nil if VarSubstitutor.deferring_container_leaves?
        return nil if VarSubstitutor.resolved_var_name?(@substitutor.host_name, name)
        VariableSubstitutor::ExpressionReadPaths.read_paths(name)
      end

      # A later read of a partially prepared container: nil when its access
      # stays inside what is already rendered, otherwise the value re-prepared
      # with the already-rendered members overlaid onto the raw container so
      # their own templates (lookups included) never run a second time.
      private def refresh_partial(name : String, rendered : Array(Array(String))) : KrikriJinja::AnyValue?
        current = VariableSubstitutor::ExpressionReadPaths.read_paths(name)
        return nil if current && access_paths_covered?(current, rendered)
        raw = @raw_vars[name]?
        cached = @partial_prepared[name]?
        return nil unless raw && cached
        overlaid = overlay_access_paths(raw, cached, rendered)
        boxed_cell = [] of KrikriJinja::AnyValue?
        if name == "hostvars"
          return VarSubstitutor.with_deferred_leaf_scope do
            prepared = JinjaRenderer.prepare_hostvars(overlaid, @substitutor, paths: current)
            value = box_prepared(name, raw, prepared, boxed_cell)
            if prepared
              @cache[name] = value
              if current.nil?
                @partial_paths.delete(name)
                @partial_prepared.delete(name)
              else
                @partial_paths[name] = normalize_access_paths(rendered + current)
                @partial_prepared[name] = prepared
              end
            end
            value
          end
        end
        prepared = JinjaRenderer.prepare_var(overlaid, @substitutor, name, boxed_cell)
        value = box_prepared(name, raw, prepared, boxed_cell)
        if prepared
          @cache[name] = value
          if current.nil?
            @partial_paths.delete(name)
            @partial_prepared.delete(name)
          else
            @partial_paths[name] = normalize_access_paths(rendered + current)
            @partial_prepared[name] = prepared
          end
        end
        value
      end

      private def access_paths_covered?(needed : Array(Array(String)),
                                        rendered : Array(Array(String))) : Bool
        needed.all? do |path|
          rendered.any? { |done| path.size >= done.size && path[0, done.size] == done }
        end
      end

      private def normalize_access_paths(paths : Array(Array(String))) : Array(Array(String))
        unique = paths.uniq
        unique.reject do |path|
          unique.any? { |other| other.size < path.size && path[0, other.size] == other }
        end
      end

      private def overlay_access_paths(raw : JSON::Any, cached : JSON::Any,
                                       paths : Array(Array(String))) : JSON::Any
        return raw if paths.empty?
        case raw.raw
        when Hash
          overlay_hash_paths(raw, cached.as_h?, paths)
        when Array
          overlay_array_paths(raw, cached.as_a?, paths)
        else
          raw
        end
      end

      private def overlay_hash_paths(raw : JSON::Any, cached : Hash(String, JSON::Any)?,
                                     paths : Array(Array(String))) : JSON::Any
        result = Hash(String, JSON::Any).new(initial_capacity: raw.as_h.size)
        raw.as_h.each do |key, item|
          whole, deep = member_access_paths(paths, key)
          result[key] = overlay_selected_member(item, cached.try(&.[key]?), whole, deep)
        end
        JSON::Any.new(result)
      end

      private def overlay_array_paths(raw : JSON::Any, cached : Array(JSON::Any)?,
                                      paths : Array(Array(String))) : JSON::Any
        result = raw.as_a.map_with_index do |item, index|
          whole, deep = member_access_paths(paths, index.to_s)
          overlay_selected_member(item, cached.try(&.[index]?), whole, deep)
        end
        JSON::Any.new(result)
      end

      private def overlay_selected_member(item : JSON::Any, cached_item : JSON::Any?,
                                          whole : Bool, deep : Array(Array(String))) : JSON::Any
        return cached_item if whole && cached_item
        return overlay_access_paths(item, cached_item, deep) if !deep.empty? && cached_item
        item
      end

      private def member_access_paths(paths : Array(Array(String)), key : String) : Tuple(Bool, Array(Array(String)))
        whole = false
        deep = [] of Array(String)
        paths.each do |path|
          next unless path.first? == key
          if path.size == 1
            whole = true
          else
            deep << path[1..]
          end
        end
        {whole, deep}
      end

      # ansible-core 2.21 deprecates reading a gathered fact's top-level
      # `ansible_`-prefixed spelling (INJECT_FACTS_AS_VARS default). The
      # tag fires on an actual template READ - this per-name resolution -
      # and the warning's Origin is the position of whatever value real was
      # templating at that moment (VarSubstitutor#fact_read_origin).
      private def emit_fact_deprecation(name : String) : Nil
        return if JinjaVarResolver.materializing_vars?
        # See VarSubstitutor#emit_loop_item_fact_deprecation: a loop item
        # that IS a deprecated fact's own value trips the deprecation again
        # on every read, at this operation's own site.
        VarSubstitutor.emit_loop_item_fact_deprecation(name)
        # A value that came straight out of the `vars` dict still carries
        # its deprecation tag, so reading it trips it again (see
        # VarSubstitutor#set_vars_dict_tagged_name).
        VarSubstitutor.emit_vars_dict_tagged_value_deprecation(name, @raw_vars)
        # A STORED value keeps the tag ansible put on the object a fact read
        # produced (`register:`'s echoed loop items, `set_fact:`'s stored
        # value), so a read that renders or subscripts it warns again (see
        # VarSubstitutor#emit_stored_tagged_value_read_deprecation).
        VarSubstitutor.emit_stored_tagged_value_read_deprecation(name, @raw_vars)
        return unless VarSubstitutor.top_level_fact_name?(name, @raw_vars)
        VarSubstitutor.emit_fact_deprecation(VarSubstitutor.fact_read_origin(name),
          VarSubstitutor.tagged_value_write(@raw_vars, name))
      end

      # The read-time deprecations for a name this resolver serves from its
      # cache: preparing the VALUE is memoized, but ansible warns per
      # templating operation, so a later operation's read of the same name
      # still warns. Materializing the whole `vars` dict resolves every
      # name without any template reading it, which must stay silent.
      private def note_resolved_name(name : String) : Nil
        return if JinjaVarResolver.materializing_vars?
        if name == "vars"
          VarSubstitutor.emit_vars_dict_deprecation(VarSubstitutor.vars_dict_read_origin)
          return
        end
        return unless @raw_vars.has_key?(name)
        Krikri::ResultDisplay.emit_play_hosts_deprecation(VarSubstitutor.play_hosts_read_origin) if name == "play_hosts"
        emit_fact_deprecation(name)
        VarSubstitutor.flush_pending_var_deprecations(name)
        if raw = @raw_vars[name]?
          VarSubstitutor.emit_cached_leaf_fact_deprecations(@substitutor.host_name, name, raw, @raw_vars)
        end
      end

      # Ansible's `vars` magic variable: the whole current scope as a
      # dict, for dynamically computed names (`vars['prefix_' + suffix]`).
      # It contains itself one level deep, matching ansible-core 2.21.6:
      # `'vars' in vars` and `vars['vars'] is defined` are both true while
      # `vars['vars']['vars']` is undefined, and the nested copy is one key
      # shorter than the outer dict (30 vs 31 in a single-role play) since
      # the copy is taken before this key goes in. buluma.debug's
      # `debug: var=vars` (#2284) diverged on exactly this: the nested copy
      # is a second rendering of the whole scope, which ansible printed and
      # krikri did not.
      # One key's value for a subscripted `vars` read: prepare only the
      # key/path the expression reaches, leaving unread keys as raw stored
      # values (so `vars['p'].b` never forces the sibling lookup `p.a`).
      private def vars_dict_key_value(key : String, paths : Array(Array(String))) : KrikriJinja::AnyValue?
        matching = paths.select { |path| path.first? == key }
        return JinjaRenderer.engine_value_from_json(@raw_vars[key]) if matching.empty?
        return resolve(key) if matching.any? { |path| path.size == 1 }
        subpaths = matching.map { |path| path[1..] }
        accesses = {key => subpaths} of String => Array(Array(String))?
        result : KrikriJinja::AnyValue? = nil
        VariableSubstitutor::ExpressionReadPaths.with_accesses(accesses, @raw_vars) do
          result = resolve(key)
          nil
        end
        result
      end

      # Task-scope magic vars ansible's get_vars() snapshot does not carry
      # (TQM/PlayContext add them to the task vars afterwards). The executor
      # snapshot owner also filters these; kept here so a snapshot that still
      # contains them cannot inflate `vars | length` or membership.
      VARS_DICT_SNAPSHOT_EXCLUDED = %w[ansible_failed_hosts ansible_module_compression]

      private def build_vars_dict : KrikriJinja::AnyValue # ameba:disable Metrics/CyclomaticComplexity
        dict = {} of String => KrikriJinja::AnyValue
        # The executor's own snapshot (TaskExecutor#build_vars_context) is
        # the authoritative key set when the scope carries one: that is
        # real's VariableManager.get_vars() dict, which leaves out the
        # connection magic vars PlayContext.update_vars() only adds to
        # the task vars afterwards (issue #2290).
        snapshot_keys = @raw_vars["vars"]?.try(&.as_h?).try { |snapshot| snapshot.keys.to_set }
        # Structure-only reads (`vars | length`, `vars.keys()`,
        # `'x' in vars`) and keys the expression never accesses keep their
        # raw stored value so an unread member's lookup never runs. A
        # subscripted read (`vars['p'].b`) prepares just the key/path it
        # reaches, like ansible's lazy lazy dict.
        key_only = VariableSubstitutor::ExpressionReadPaths.key_only_read?("vars")
        @vars_dict_key_only = key_only
        access_paths = key_only ? nil : VariableSubstitutor::ExpressionReadPaths.read_paths("vars")
        JinjaVarResolver.note_materializing_vars(1)
        begin
          @raw_vars.each_key do |key|
            next if key == "vars"
            next if VARS_DICT_SNAPSHOT_EXCLUDED.includes?(key)
            next if snapshot_keys && !snapshot_keys.includes?(key)
            # The materialization's own per-key fetch is NOT a read of the
            # fetched name: the `vars`-dict copy of `play_hosts` is
            # re-tagged with the vars deprecate tag in ansible-core 2.21
            # (vars/manager.py), replacing the play_hosts one, so
            # consuming the dict never warns about play_hosts - only a
            # VALUE whose own template text reads the name does, and that
            # read goes through the normal #resolve from the per-key
            # preparation below (live-verified against 2.21.6: `{{
            # vars | length }}` prints no play_hosts block, while a stored
            # `d1: "{{ play_hosts }}"` inside the dumped dict prints one).
            # The fetch also stays UNCACHED, so a later template READ of
            # the name still resolves - and warns - like real.
            value = if key == "play_hosts"
                      @cache[key]? || convert(key)
                    elsif VarSubstitutor.preparing_var_in_flight?(key)
                      # A key whose OWN preparation is in progress must not
                      # be prepared again here: real's `vars` dict resolves a
                      # member lazily and never re-enters a value's own
                      # templating, while this pass resolves every name
                      # whether the template reads it or not - and a value
                      # whose template reads `vars` starts exactly such a
                      # pass mid-preparation. Re-entering the key re-runs its
                      # unresolvable probe (and a container-valued verdict's
                      # strict re-render), which spun `d: "{{
                      # vars.ansible_version }}"` to a standstill. The raw
                      # value passes through unrendered, the same lenient
                      # bail the repeat-name guard in
                      # JinjaRenderer.prepare_var gives, and still counts as
                      # a key, so `{{ vars | length }}` agrees with real.
                      JinjaRenderer.engine_value_from_json(@raw_vars[key])
                    elsif key_only
                      JinjaRenderer.engine_value_from_json(@raw_vars[key])
                    elsif (paths = access_paths)
                      vars_dict_key_value(key, paths)
                    else
                      resolve(key)
                    end
            # An undefined key still EXISTS in real's `vars` dict (`'c' in
            # vars` True, `vars['c'] | default('D')` -> D), so keep the
            # Undefined value instead of dropping the member.
            dict[key] = value if value
          end
          if extra = @extra_values
            extra.each do |key, value|
              next if key == "vars" || dict.has_key?(key)
              dict[key] = value
            end
          end
          # A dup taken before this insert: pointing the nested `vars` at
          # `dict` itself would make the structure cyclic.
          dict["vars"] = KrikriJinja::AnyValue.new(dict.dup)
        ensure
          JinjaVarResolver.note_materializing_vars(-1)
        end
        KrikriJinja::AnyValue.new(dict)
      end
    end
  end
end
