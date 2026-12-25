require "../run_options"
require "../keyword_message"
require "../controller_python"
require "../deprecation_hint"
require "../value_origin_chain"
require "../connection_types"
require "../port_keyword"
require "./executor"
require "krikri-jinja/krikri_jinja"
require "../jinja_host_context"
require "../needle_lookup"
require "../conditional_undefined_cause"
require "../template_syntax_error_text"
require "../flow_sequence_source"

module Krikri
  class TaskExecutor
    # The keys parse_module_params adds to carry args Ansible's finalizer
    # has not turned into params yet (the free-form string, the whole-args
    # template, the argsplat warning markers). Their text is re-parsed
    # into key=value params, so anything substituted into them must not be
    # marked as a natively-typed VALUE.
    ENGINE_WIRE_PARAM_KEYS = Set{
      "_argsplat_block_marker", "_argsplat_warn", "_jinja_block_args",
      "_raw_params", "_templated_args",
    }

    # The lenient-substitution sentinel: VarSubstitutor renders an
    # unresolvable reference as this literal when not strict. Named here
    # (like Krikri::OMIT_SENTINEL, its strict-mode counterpart) so every
    # comparison site spells the same magic string once, deliberately.
    LENIENT_UNDEFINED_SENTINEL = "undefined"
    # ansible-core's DEFAULT_FORKS (ansible.cfg `forks`, default 5) - the
    # value `ansible_forks` reports when no -f/--forks was given.
    DEFAULT_FORKS = 5
    # ansible-core's PlayContext module_compression default
    # (DEFAULT_MODULE_COMPRESSION) - the `ansible_module_compression` magic var.
    MODULE_COMPRESSION_DEFAULT = "ZIP_DEFLATED"
    # How far forward from a task's own line the free-form source scans
    # (`free_form_directive_call?`/`free_form_value_in_source?`) may look
    # for the module key; bounded further by the next-task-marker break.
    KEYWORD_SCAN_LINE_WINDOW = 40
    # Lineage-chain depth caps: following a bare-reference chain
    # (`a: "{{ b }}"` behind `become: "{{ a }}"`) stops after this many
    # hops, so a cyclic var definition terminates instead of looping.
    KEYWORD_LINEAGE_MAX_DEPTH    = 10
    TEMPLATE_CHAIN_MAX_DEPTH     = 10
    UNSAFE_DECLARATION_MAX_DEPTH =  5
    # The resolved FQCN of the debug action - the one spelling every
    # debug-detection site compares against (via `finalization_module_name`
    # for tasks, via the already-resolved name for param templating).
    DEBUG_MODULE_FQCN = "ansible.builtin.debug"
    # Wording classes of a conditional-EVALUATION failure message (the
    # classes ansible decorates with the [ERROR] chain + "Task failed:"
    # fatal). `TemplateSyntaxErrorText.prefixed?` is the remaining class,
    # checked alongside this set.
    CONDITIONAL_EVALUATION_FAILURE_PREFIXES = Set{
      "Error while evaluating conditional:",
      "Conditional result (",
      "Syntax error in expression:",
      "Syntax error in expression.",
      "The filter plugin ",
      "The test plugin ",
      "Error rendering expression:",
      "Error rendering template:",
      ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE,
      ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE,
      ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE,
    }
    # The hint-suppressed classes are DERIVED from the evaluation-failure
    # list: every evaluation-failure class ends the block at its Origin
    # (no ALLOW_BROKEN_CONDITIONALS hint) EXCEPT the non-boolean-result,
    # empty-clause and non-string-clause classes, which carry the hint.
    CONDITIONAL_HINT_SUPPRESSED_PREFIXES = CONDITIONAL_EVALUATION_FAILURE_PREFIXES - Set{
      "Conditional result (",
      ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE,
      ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE,
    }

    # Errors a render can raise and a caller may degrade on (#3301). One
    # definition, used at every render-fallback site instead of repeating
    # the union. NOTE: `rescue ex : RenderFailure` here compiles but, in
    # this Crystal version, a union alias rescue catches every Exception -
    # verified with a small probe (a KeyError lands in the alias clause) -
    # so a site that must NOT swallow other errors rescues bare, checks
    # render_failure?, and re-raises anything else. Sites that swallow any
    # failure by design use a bare rescue with a comment saying why.
    alias RenderFailure = KrikriJinja::TemplateError | UndefinedVariableError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::TemplateSyntaxError | FilterPluginError | TestPluginError | VariableSubstitutor::TemplateRecursionError | RenderExpressionError | VarSubstitutor::UndecryptableVaultError | Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | Krikri::LookupPluginError | IpAddrCore::IpError | TypeCastError | ArgumentError | OverflowError | IndexError | JSON::ParseException | IO::Error
    alias StructuredEvaluateFailure = KrikriJinja::TemplateError | VariableSubstitutor::FilterEngine::UnknownFilterError | VariableSubstitutor::UnknownTestError | VariableSubstitutor::TemplateSyntaxError | FilterPluginError | TestPluginError | IpAddrCore::IpError | TypeCastError | ArgumentError | OverflowError | IndexError | IO::Error
    alias ConditionalFailure = ConditionalEvaluator::UndefinedVariableError | ConditionalEvaluator::ConditionalBooleanError | ConditionalEvaluator::OrderingTypeError | ConditionalEvaluator::TemplateDelimiterError | ConditionalEvaluator::UntrustedExpressionError | VariableSubstitutor::ComparisonTypeError | FilterPluginError | TestPluginError | RenderExpressionError | VariableSubstitutor::UnknownTestError | KrikriJinja::TemplateError | UndefinedVariableError | TypeCastError | ArgumentError | OverflowError | IndexError
    alias LookupFailure = Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | Krikri::LookupPluginError

    private def render_failure?(ex : Exception) : Bool
      ex.is_a?(KrikriJinja::TemplateError) || ex.is_a?(UndefinedVariableError) ||
        ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError) ||
        ex.is_a?(VariableSubstitutor::UnknownTestError) || ex.is_a?(VariableSubstitutor::TemplateSyntaxError) ||
        ex.is_a?(FilterPluginError) || ex.is_a?(TestPluginError) ||
        ex.is_a?(VariableSubstitutor::TemplateRecursionError) || ex.is_a?(RenderExpressionError) ||
        ex.is_a?(VarSubstitutor::UndecryptableVaultError) || ex.is_a?(Krikri::PipeLookupError) ||
        ex.is_a?(Krikri::FirstFoundLookupError) || ex.is_a?(Krikri::PythonLookupRunner::LookupError) ||
        ex.is_a?(Krikri::LookupPluginError) || ex.is_a?(IpAddrCore::IpError) ||
        ex.is_a?(TypeCastError) || ex.is_a?(ArgumentError) ||
        ex.is_a?(OverflowError) || ex.is_a?(IndexError) || ex.is_a?(JSON::ParseException) || ex.is_a?(IO::Error)
    end

    private def structured_evaluate_failure?(ex : Exception) : Bool
      ex.is_a?(KrikriJinja::TemplateError) || ex.is_a?(VariableSubstitutor::FilterEngine::UnknownFilterError) ||
        ex.is_a?(VariableSubstitutor::UnknownTestError) || ex.is_a?(VariableSubstitutor::TemplateSyntaxError) ||
        ex.is_a?(FilterPluginError) || ex.is_a?(TestPluginError) || ex.is_a?(IpAddrCore::IpError) ||
        ex.is_a?(TypeCastError) || ex.is_a?(ArgumentError) || ex.is_a?(OverflowError) ||
        ex.is_a?(IndexError) || ex.is_a?(IO::Error)
    end

    private def conditional_failure?(ex : Exception) : Bool
      ex.is_a?(ConditionalEvaluator::UndefinedVariableError) || ex.is_a?(ConditionalEvaluator::ConditionalBooleanError) ||
        ex.is_a?(ConditionalEvaluator::OrderingTypeError) || ex.is_a?(ConditionalEvaluator::TemplateDelimiterError) ||
        ex.is_a?(ConditionalEvaluator::UntrustedExpressionError) || ex.is_a?(VariableSubstitutor::ComparisonTypeError) ||
        ex.is_a?(FilterPluginError) || ex.is_a?(TestPluginError) || ex.is_a?(RenderExpressionError) ||
        ex.is_a?(VariableSubstitutor::UnknownTestError) || ex.is_a?(KrikriJinja::TemplateError) ||
        ex.is_a?(UndefinedVariableError) || ex.is_a?(TypeCastError) || ex.is_a?(ArgumentError) ||
        ex.is_a?(OverflowError) || ex.is_a?(IndexError)
    end

    private def lookup_failure?(ex : Exception) : Bool
      ex.is_a?(Krikri::PipeLookupError) || ex.is_a?(Krikri::FirstFoundLookupError) ||
        ex.is_a?(Krikri::PythonLookupRunner::LookupError) || ex.is_a?(Krikri::LookupPluginError)
    end

    # The outcome of one keyword-template render. Strict rendering is the
    # primary form so a value is evaluated once even when both a lenient
    # resolver and a strict undefined probe consult the same keyword;
    # #lenient_value restores substitute()'s old lenient sentinel for the
    # strict-undefined shape.
    private struct KeywordRenderResult
      getter rendered : String?
      getter error : Exception?

      def initialize(@rendered : String? = nil, @error : Exception? = nil)
      end

      def value : String
        @rendered || raise "keyword render produced neither a value nor an error"
      end

      def lenient_value : String
        if failure = @error
          return LENIENT_UNDEFINED_SENTINEL if failure.is_a?(UndefinedVariableError)
          raise failure
        end
        value
      end
    end

    private record KeywordRenderKey,
      task : Task,
      keyword : String,
      expr : String,
      generation : UInt64,
      host_name : String?,
      alias_free : Bool,
      site : Bool,
      origin_override : {String, Int32, Int32}?,
      loop_fingerprint : String

    private struct KeywordRenderEntry
      getter result : KeywordRenderResult
      getter vars_context : Hash(String, JSON::Any)

      def initialize(@result : KeywordRenderResult, @vars_context : Hash(String, JSON::Any))
      end
    end

    @keyword_render_cache = Hash(KeywordRenderKey, KeywordRenderEntry).new

    # The port: keyword's typed render outcome (issue #3296 leftover).
    # `port:` needs the TYPED value of a whole `{{ ... }}` (a number
    # prints unquoted in real's conversion error), so it cannot ride
    # KeywordRenderResult's string; it gets its own memo keyed by the
    # same shape, and the entry pins the vars-context object the render
    # read, exactly as KeywordRenderEntry does.
    private struct KeywordPortRenderEntry
      getter typed : JSON::Any?
      getter error : Exception?
      getter vars_context : Hash(String, JSON::Any)

      def initialize(@typed : JSON::Any?, @error : Exception?, @vars_context : Hash(String, JSON::Any))
      end
    end

    @keyword_port_memo = Hash(KeywordRenderKey, KeywordPortRenderEntry).new
    alias ParamKeyScan = NamedTuple(
      first_nonblank_idx: Int32?,
      fold_indices: Array(Int32),
      block_positions: Hash(String, {Int32, Int32}))

    @file_text_cache = Hash(String, {Time, Int64, String}).new
    @file_lines_cache = Hash(String, {Time, Int64, Array(String)}).new
    @yaml_source_map_cache = Hash(String, {Time, Int64, YamlSourceMap}).new
    @whole_identifier_regex_cache = Hash(String, Regex).new
    @finalization_module_name_cache = Hash(Task, String).new
    @free_form_raw_cache = Hash(Task, Bool).new
    @free_form_include_vars_cache = Hash(Task, Bool).new
    @free_form_directive_cache = Hash(Task, Bool).new
    @free_form_value_cache = Hash({Task, String}, Bool).new
    @param_key_scan_cache = Hash({UInt64, Int32}, {Array(String), ParamKeyScan}).new

    private def source_file_stamp(path : String) : {Time, Int64}
      info = File.info(path)
      {info.modification_time, info.size}
    end

    private def cached_file_text(path : String) : String
      stamp = source_file_stamp(path)
      if cached = @file_text_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      text = File.read(path)
      @file_text_cache[path] = {stamp[0], stamp[1], text}
      text
    end

    private def cached_file_lines(path : String) : Array(String)
      stamp = source_file_stamp(path)
      if cached = @file_lines_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      lines = File.read_lines(path)
      @file_lines_cache[path] = {stamp[0], stamp[1], lines}
      lines
    end

    private def cached_yaml_source_map(path : String) : YamlSourceMap
      stamp = source_file_stamp(path)
      if cached = @yaml_source_map_cache[path]?
        return cached[2] if cached[0] == stamp[0] && cached[1] == stamp[1]
      end
      map = YamlSourceMap.scan(cached_file_text(path))
      @yaml_source_map_cache[path] = {stamp[0], stamp[1], map}
      map
    end

    private def descend_yaml_source_map(map : YamlSourceMap, line : Int32, column : Int32, components : Array(String)) : YamlSourceMap::Pos?
      current = map.path_at?(line, column) || return nil
      components.each do |component|
        next_path = "#{current}/#{component}"
        return nil unless map.at?(next_path)
        current = next_path
      end
      map.at?(current)
    end

    # ansible_config_file is one answer for the whole run (it depends only
    # on $ANSIBLE_CONFIG and the four well-known paths), so it is resolved
    # once instead of stat-ing the candidates on every task.
    @ansible_config_file_magic_var : JSON::Any?

    # The alias-free vars snapshot #loop_source_vars_context rebuilds
    # (issue #3299): cached per (task identity, host name, generation),
    # the same keying the base-context caches use, so the loop-source /
    # become-keyword paths ask for it once per task resolution instead of
    # up to a handful of times. Callers receive a dup - a caller that
    # adds loop bindings (see #become_keyword_vars_context) must not
    # pollute the shared snapshot.
    @alias_free_context_cache : Hash(String, JSON::Any)? = nil
    @alias_free_context_key : String? = nil
    # The VarSubstitutor over that snapshot, cached alongside it, so the
    # become/become_user/become_method/... keyword renders of one task
    # resolution share one substitutor instead of allocating one per
    # keyword per task.
    @alias_free_substitutor_cache : VarSubstitutor? = nil
    @alias_free_substitutor_key : String? = nil
    # The delegate's fully-assembled variable set (see #delegated_vars_for),
    # cached per (origin host, delegate name, task identity, generation)
    # like the base-context caches. The cached hash is never handed out
    # directly - #delegated_vars_for returns a dup - because real hands
    # this very dict to PlayContext.set_task_and_variable_override, which
    # mutates it in place, and callers embed it under
    # `ansible_delegated_vars` in the origin's own context.
    @delegated_vars_cache : Hash(String, Hash(String, JSON::Any))? = nil
    # The run-level `-i` path's dir/file answers for #apply_path_magic_vars:
    # the fallback is host-independent, so it is resolved once per run
    # instead of re-statting (and, for a directory inventory, re-listing)
    # the path once per host per task.
    @inventory_path_magic : Hash(String, JSON::Any)? = nil

    # The play's own static role names (see #play_role_names) and the role
    # uuids real hands out (see #role_uuid_for), both memoized for the play.
    @play_role_names : Array(String)?
    @role_uuids : Hash(String, String)?
    @role_uuid_random : String?
    @node_mac : String?

    # The connection variables ansible's PlayContext.update_vars() copies
    # into a task's vars from the RESOLVED connection - a play/task
    # keyword, the -c default, the fallback user - and which krikri
    # synthesizes too, plus ansible_search_path (which TaskExecutor.py
    # writes into task_vars for the same reason). They are absent from
    # ansible's `vars` snapshot: VariableManager.get_vars() finishes that
    # dict before either runs, so only a real variable layer's own
    # definition of the exact spelling appears in it (buluma.debug's
    # `debug: var: vars`, issue #2290). The connection names are ansible's
    # MAGIC_VARIABLE_MAPPING spellings for
    # connection|remote_addr|port|remote_user|private_key_file.
    # `__krikri_keyword_port` is ConnectionSettings::KEYWORD_PORT_VAR: the
    # port: keyword spans no ansible variable, so it must never show up in
    # real's `vars` dump.
    SNAPSHOT_HIDDEN_TASK_VARS = %w[
      ansible_connection
      ansible_host ansible_ssh_host
      ansible_port ansible_ssh_port
      ansible_user ansible_ssh_user
      ansible_private_key_file ansible_ssh_private_key_file
      ansible_search_path
      __krikri_keyword_port
    ]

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
    # error with the when: token itself (live-verified 2.19.11), which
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
      # with both defined, real labels the play var's line (live-verified
      # 2.19.11). baseA's value merge lets the host var overwrite the play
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
      # live-verified vs 2.19.11) and an `-e @file` value (origin: the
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
    # task's (live-verified vs 2.19.11, vbotka.rsnapshot's
    # `{{ rsnapshot_ansible_lib[ansible_role_name] }}`). A name whose
    # value a filter or operator DERIVED (`{{ lib_name | upper }}`) drops
    # the tag, and real falls back to the name value's own task-file
    # position - which is what this engine already prints, so every shape
    # this cannot attribute (non-chain expression, a base variable with no
    # file origin, a chain that does not reproduce the rendered name)
    # returns nil and the caller keeps that fallback. Never raises.
    private def templated_value_lineage_origin(task : Task, host : Host, raw_name : String, rendered_name : String, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : {String, Int32, Int32}?
      return nil unless (match = raw_name.match(/\A\{\{(.*)\}\}\z/m))
      chain = ValueOriginChain.parse?(match[1]) || return nil

      base_origin = var_origin_for(task, host, chain.base)
      return nil unless base_origin.is_a?(FileVarOrigin) && base_origin.column > 0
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
      return nil unless value.as_s? == rendered_name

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

    # The PLAY-LEVEL variable layers only - Ansible's
    # get_vars(play=play, task=handler) shape: NO host-scoped variables
    # at all (no host vars, registered results, facts, set_facts or
    # include_vars). Used for handler-name templating, where real
    # deliberately excludes host variables ("host-specific variables
    # are not supported in handler names", live-verified vs 2.19.11: a
    # handler name referencing an inventory host_vars value fails with
    # "'x' is undefined" even though the task-layer value resolves).
    private def play_level_vars_context(task : Task, host : Host) : Hash(String, JSON::Any)
      vars_context = {} of String => JSON::Any

      # Real tiers (2.21.6, #3294): defaults < play vars < vars_files <
      # exported role vars < own role vars < task vars < -e. No host,
      # registered, fact or include layers here by design (see above).
      if (rd = task.role_defaults) && !rd.empty?
        rd.each { |key, value| vars_context[key] ||= value }
      end
      @all_role_defaults.each { |key, value| vars_context[key] ||= value }
      @dyn_public_defaults.each { |key, value| vars_context[key] ||= value }

      @play_vars.each { |key, value| vars_context[key] = value }

      unless @vars_files.empty?
        load_vars_files(host).each { |key, value| vars_context[key] = value }
      end

      @all_role_vars.each { |key, value| vars_context[key] = value }
      @dyn_public_vars.each { |key, value| vars_context[key] = value }
      if (rv = task.role_vars) && !rv.empty?
        rv.each { |key, value| vars_context[key] = value }
      end

      task.vars.each { |key, value| vars_context[key] = value }

      @extra_vars.each { |key, value| vars_context[key] = value }

      vars_context
    end

    private def build_vars_context(task : Task, host : Host, include_legacy_ssh_aliases : Bool = true, loop_lenient_vars : Bool = false) : Hash(String, JSON::Any)
      # See the @base_context_a_cache/@base_context_b_cache ivar comments
      # above for why this is 2 caches, not 1, and exactly what real
      # precedence order each preserves. role_defaults < baseA
      # (host.vars < play_vars < registered_vars) < role_vars < task.vars <
      # baseB (included_vars/facts/host-magic) is the SAME order
      # VariableContext.build + the old included_vars/facts/magic-var
      # block always applied - only the "did we just recompute this
      # host's unchanging inputs again" cost changed, not what wins a
      # same-key collision.
      # `Hash#dup` is a bulk copy of the internal entries array - measured
      # ~3.4x faster than rebuilding the same-sized hash via an `.each`
      # insert loop (200-entry hash, 200k iterations: 599ms vs 176ms,
      # `--release`). Only usable where the destination starts EMPTY,
      # which is exactly baseA's position here - it's the first tier
      # applied, and the one tier below it (role_defaults) is small and
      # per-role, not per-host, so folding it in via `||=` after the dup
      # (rather than `[]=` before it) is cheap however it's done and
      # correctly reproduces "role_defaults only fills what baseA doesn't
      # already have" - Ansible's own actual precedence, unchanged
      # from what `VariableContext.build`'s ordering used to guarantee
      # via unconditional overwrite-in-priority-order instead.
      vars_context = base_context_a_for(host).dup

      # A DELEGATED task's connection magic vars come from the DELEGATE's
      # play context, not the origin's: ansible's TaskExecutor resolves
      # the delegated host, builds its vars, then PlayContext.update_vars
      # seeds ansible_host/ansible_ssh_host, the port/user spellings and
      # the private key into the task's vars, each only where the origin's
      # own variables don't already define that name. So `{{
      # ansible_host }}` in a delegated task renders the delegate's
      # address, while an origin inventory ansible_host survives untouched
      # and only the legacy `ansible_ssh_host` spelling picks the
      # delegate's up - all live-verified against 2.21.5 (issue #1248).
      # Seeded BEFORE #synthesize_legacy_ssh_aliases runs, because real
      # fills that alias from the DELEGATE's address rather than echoing
      # the origin's ansible_host into it; every later author layer
      # (role/task vars, extra vars) still outranks this fill exactly as
      # real's fill-only-when-absent check on the final context does.
      # Withheld from the alias-free loop-source snapshot like the
      # aliases themselves: ansible resolves a loop source before
      # _calculate_delegate_to ever runs, so it sees none of this.
      seed_delegated_connection_vars(task, vars_context) if include_legacy_ssh_aliases

      # The legacy aliases are synthesized at the END of the merge (see the
      # PlayContext.update_vars comment there): real fills them from the
      # RESOLVED remote_user/remote_addr/port AFTER VariableManager.get_vars
      # assembled every layer, so a task-level `ansible_user` must reach the
      # alias too. Synthesizing here - before vars_files/role/task vars -
      # left ansible_ssh_user holding the inventory's stale value, which the
      # connection's legacy-spelling-first rule then dialed (issue #2875).
      #
      apply_vars_files_and_role_defaults(task, host, vars_context)

      apply_role_defaults_tier(task, vars_context)

      # Both role-vars layers sit above play/host vars but BELOW a
      # REGISTERED variable: Ansible ranks registered vars (19) well
      # above role vars (15), and baseA already holds them. Verified
      # against ansible-core 2.19.4 - a task that registers into a name
      # its own role's vars/main.yml also defines resolves to the
      # REGISTERED result there, where this engine used to hand back the
      # role var and lose the command's output entirely.
      apply_registered_and_role_vars(task, host, vars_context)

      apply_base_b_and_include_params(task, host, vars_context)

      apply_host_magic_vars(vars_context, task, host)

      apply_literal_delegate_vars(task, host, vars_context, include_legacy_ssh_aliases)

      registered = publish_and_render_task_vars(task, host, vars_context, loop_lenient_vars)

      apply_connection_user_and_extra_vars(task, vars_context, include_legacy_ssh_aliases)

      apply_templated_delegate_and_connection_keys(task, host, vars_context, include_legacy_ssh_aliases)

      publish_final_resolved_var_names(host, registered, vars_context)

      apply_vars_snapshot(vars_context, task, host)

      vars_context
    end

    # build_vars_context's play-wide role-defaults tier (issue #3295
    # leftover): extracted verbatim; the ||= fill order is the
    # precedence rule (see the retained comment).
    private def apply_role_defaults_tier(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      # Play-wide role layers. Ansible's precedence here was
      # established against ansible-core 2.19.4 with a three-way matrix
      # (see role_scope_spec.cr, which encodes every case), and the
      # ladder it produced is, low to high:
      #
      #   all roles' defaults < this role's own defaults < play vars
      #     < all roles' vars < this role's own vars
      #
      # so: another role's DEFAULT never beats this role's own, but
      # another role's VAR beats this role's own default (verified:
      # alpha's own `x_name` default resolves to beta's `x_name` var),
      # and outside any role the LAST-loaded role wins each layer.
      # Both defaults layers are applied with `||=` (fill-only), so the
      # one applied FIRST wins - this role's own defaults go in ahead of
      # the play-wide layer, which is what makes another role's default
      # lose to this role's own (verified: with `shared_default` set by
      # both roles, alpha's tasks see alpha's value and beta's see
      # beta's, while a task outside any role sees the LAST role's).
      if defaults = task.role_defaults
        defaults.each { |key, value| vars_context[key] ||= value }
      end

      @all_role_defaults.each { |key, value| vars_context[key] ||= value } unless @all_role_defaults.empty?
      @dyn_public_defaults.each { |key, value| vars_context[key] ||= value } unless @dyn_public_defaults.empty?
    end

    # build_vars_context's baseB + include-params tiers (issue
    # 3295 leftover): extracted verbatim; order retained.
    private def apply_base_b_and_include_params(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      # included_vars + set_facts for this host, then the magic tier on
      # top of them - see #apply_host_magic_vars for why the magic keys
      # live in the context itself and not only in the copy VarSubstitutor
      # makes.
      base_context_b_for(host).each { |key, value| vars_context[key] = value }

      # ansible-core's INCLUDE-PARAMS tier: a dynamic include_tasks:'s
      # vars: (Task#include_params, merged down the include chain) plus, for
      # the include statement itself, its own vars: (Task#get_include_params
      # merges self.vars for includes). vars/manager.py merges this AFTER
      # task vars, include_vars and set_fact and BEFORE extra vars, so the
      # raw values are re-seeded here - the render_task_vars pass below then
      # renders them exactly like a task-level vars: value - and extra vars
      # still override them further down. Magic vars keep their real rank
      # above include params by being applied after this.
      task.include_params.try(&.each { |key, value| vars_context[key] = value })
      task.statement_vars.try(&.each { |key, value| vars_context[key] = value })
    end

    # build_vars_context's literal ansible_delegated_vars seeding
    # (issue #3295 leftover): extracted verbatim.
    private def apply_literal_delegate_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any), include_legacy_ssh_aliases : Bool) : Nil
      # ansible_delegated_vars - the delegate's own variable set, keyed by
      # the delegate_to: name, which real builds in
      # VariableManager.get_delegated_vars_and_hostname() before the task's
      # args/when: are templated. Roles template it to build rsync/ssh
      # command lines for the delegate (issue #1248); it was entirely
      # missing here. Only a LITERAL delegate_to: is named this early - a
      # templated one names its host later in this method, once the vars
      # its template reads exist (#apply_templated_delegate_vars) - and
      # like the seeding above it is absent from the alias-free
      # loop-source snapshot.
      if include_legacy_ssh_aliases && (delegate_name = task.delegate_to)
        unless delegate_name.empty? || delegate_to_templated?(delegate_name)
          delegate = literal_delegate_host(delegate_name)
          vars_context["ansible_delegated_vars"] = JSON::Any.new({
            delegate_name => JSON::Any.new(delegated_vars_for(task, host, delegate, delegate_name)),
          })
        end
      end
    end

    # build_vars_context's pre-task-vars publish + render (issue
    # 3295 leftover): extracted verbatim; returns the registered
    # store the final publish below re-reads.
    private def publish_and_render_task_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any), loop_lenient_vars : Bool) : Hash(String, JSON::Any)
      # loop_lenient_vars: a LOOPED task's vars: must not hard-fail on the
      # pre-loop render. Ansible only ever evaluates a looped task's
      # vars: per actual loop iteration (item bound) - a zero-iteration
      # loop (stackhpc.luks round 960004: `with_items: "{{ luks_devices }}"`
      # over the role's empty `luks_devices: []` default, vars: calling the
      # role-local `item | luks_key` filter) never evaluates them AT ALL,
      # and a non-empty loop re-renders them per item in both loop paths
      # (executor_loops.cr restores the raw task.vars and re-renders with
      # `item` bound). The eager render here runs with `item` unbound, so
      # a filter that raises on None turned a should-be-skipped (or should-
      # be-fine) looped task into a bogus failure before the loop's real
      # iteration count was ever consulted. Lenient mode degrades the
      # filter failure to the same raise-to-absent delete a non-filter
      # error already gets: the var stays out of the pre-loop context
      # (loop-source resolution sees undefined, the honest verdict), and
      # the per-iteration re-render - or the zero-iteration skip - gives
      # the authoritative one.
      # Value-level complement (see UnsafeValues' own comment): record the
      # exact text of every brace-bearing string in this host's registered
      # results / set_facts / facts, so the same hostile text is refused a
      # re-render even after flowing through an author-defined template or
      # a set_fact copy. Only brace-bearing strings are recorded, so the
      # common case adds nothing.
      # Both registries are populated BEFORE rendering task-level vars:
      # that render re-templates referenced vars through the resolver-
      # backed engine, and publishing only afterwards left the registries
      # holding the PREVIOUS task's state - which never includes a result
      # that previous task itself registered. `vars: {a: "{{ r.stdout }}"}`
      # then re-rendered a hostile stdout and ran its lookup on the
      # controller. The name registry is republished below once
      # task/extra vars are merged.
      @registered_vars[host.name].each_value { |value| UnsafeValues.mark_value(value) }
      @set_facts[host.name]?.try(&.each_value { |value| UnsafeValues.mark_value(value) })
      @facts[host.name].each_value { |value| UnsafeValues.mark_value(value) }
      # The pre-task-vars publish below is the only one needed before the
      # render: the post-layers publish at the end of this method
      # overwrites this host's set with the final names, and the render
      # between them is the only reader of the intermediate state. The
      # set is built once here and once at the end, not twice over the
      # same inputs - a dedicated intermediate build is the only extra
      # cost, and it is the minimum that preserves the ordering the
      # comment above this block documents.
      registered = @registered_vars[host.name]
      VarSubstitutor.set_resolved_var_names(host.name, resolved_var_names_for(host, registered, vars_context))

      # Publish where each name's own stored value is defined, for the
      # INJECT_FACTS_AS_VARS read deprecation of a fact reached only
      # through another variable's value - ansible-core points that warning
      # at the DEFINING site of the value that names the fact (see
      # VarSubstitutor#fact_read_origin). Registered BEFORE the task-vars
      # render below: that render reads facts through variable values and
      # their declarations must resolve against THIS task, not whatever
      # task the previous registration names.
      VarSubstitutor.register_var_origin_lookup(host.name) { |name, leaf| re_rendered_value_origin_block(task, host, name, leaf) }
      VarSubstitutor.register_var_site_lookup(host.name) do |name|
        UnsafeValues.site_key_for_origin(var_origin_for(task, host, name))
      end
      # real injects a fact at the top level under its fact-cache KEY
      # spelling, so setup's `ansible_*` keys are not readable as their
      # bare `ansible_facts` name - see
      # VarSubstitutor#top_level_fact_name? (issue #1766).
      VarSubstitutor.register_injected_fact_spelling_lookup(host.name) { |name| @facts[host.name].has_key?(name) }
      render_task_vars(task, vars_context, host.name, loop_lenient: loop_lenient_vars)
      registered
    end

    # build_vars_context's connection/user/extra-vars/alias-fill
    # tiers (issue #3295 leftover): extracted verbatim; order retained.
    private def apply_connection_user_and_extra_vars(task : Task, vars_context : Hash(String, JSON::Any), include_legacy_ssh_aliases : Bool) : Nil
      # connection: local (or any other connection: override) on this
      # ONE task - independent of delegate_to:, which changes which
      # host's vars/facts apply rather than how the module runs. Every
      # local-vs-remote decision (PluginManager.local_connection?/
      # .remote_execution?, LocalExecutor vs SSHManager dispatch) reads
      # ansible_connection out of vars_context, so overriding it here
      # takes effect for this task's own dispatch without mutating the
      # host's own persistent vars. Previously entirely unparsed -
      # `connection: local` silently had no effect, running the task's
      # module against the real target over SSH instead of locally on
      # the controller. Found via robertdebock.backup's own "Create
      # backup_directory" task.
      if task_connection = task.connection
        vars_context["ansible_connection"] = JSON::Any.new(task_connection)
      end

      # remote_user: - the connection user, surfaced as ansible_user
      # exactly as Ansible does (verified: a play-level
      # `remote_user: playuser` renders `{{ ansible_user }}` as
      # playuser, and a task's own remote_user: overrides it for that
      # task). Applied before extra-vars below, which still outrank it.
      if user = task.remote_user || @remote_user
        vars_context["ansible_user"] = JSON::Any.new(user)
      end

      # Last word, deliberately: -e/--extra-vars outranks every other
      # scope, including a `set_fact` executed earlier in the same play
      # (facts arrive via base_context_b above, so applying these after
      # it is what reproduces Ansible's "you cannot set_fact over an
      # extra-var" behavior).
      @extra_vars.each { |key, value| vars_context[key] = value }

      # Ansible's PlayContext.update_vars surfaces the RESOLVED
      # remote_user as ansible_user AND its deprecated alias when no
      # variable supplies either - verified 2.21.6: with only
      # ANSIBLE_REMOTE_USER=root in the environment (issue #1067),
      # `{{ ansible_user }}` and `{{ ansible_ssh_user }}` both render
      # root, and with no user anywhere both stay undefined. -u resolves
      # there too (issue #2876: `-u cliuser` renders cliuser when no
      # variable names one, while an inventory ansible_user still wins).
      # The same holds for `[defaults]
      # remote_user` in ansible.cfg. Filled after every variable layer so
      # inventory/play/task/extra-vars values all outrank it - the exact
      # slot the remote_user setting holds in ansible's own resolution
      # (vars before keyword default before config).
      # Withheld from the alias-free snapshots (the
      # include_legacy_ssh_aliases: false rebuilds) like the synthesized
      # aliases themselves: ansible's fill is the same task-arg-only
      # magic surface, never a real variable a loop source can read.
      if include_legacy_ssh_aliases &&
         !(vars_context.has_key?("ansible_user") || vars_context.has_key?("ansible_ssh_user")) &&
         (env_user = ConnectionSettings.cli_remote_user || ConnectionSettings.configured_remote_user)
        vars_context["ansible_user"] = JSON::Any.new(env_user)
        vars_context["ansible_ssh_user"] = JSON::Any.new(env_user)
      end
    end

    # build_vars_context's templated-delegate naming, SSH-key
    # rendering and keyword-port tiers (issue #3295 leftover):
    # extracted verbatim; order retained.
    private def apply_templated_delegate_and_connection_keys(task : Task, host : Host, vars_context : Hash(String, JSON::Any), include_legacy_ssh_aliases : Bool) : Nil
      # PlayContext.update_vars fills each legacy alias from the attribute
      # the MAGIC_VARIABLE_MAPPING walk just resolved against the FINAL
      # variable dict, so this must run after every layer above (the task's
      # own `vars:` included). See #synthesize_legacy_ssh_aliases, and
      # loop_source_vars_context for why the loop-source snapshot
      # rebuilds without them.
      synthesize_legacy_ssh_aliases(vars_context) if include_legacy_ssh_aliases

      # A templated delegate_to: is named here, once every variable layer
      # is merged. Withheld from the alias-free loop-source snapshot for
      # the same reason as the literal seeding above: real resolves a
      # loop source before _calculate_delegate_to ever runs.
      apply_templated_delegate_vars(task, host, vars_context) if include_legacy_ssh_aliases

      # The SSH connection keys are read DIRECTLY out of this hash by
      # ConnectionSettings.resolve (controller-side dispatch, batching,
      # upload caching) - long before per-param templating ever runs - so
      # a templated value (`ansible_user: "{{ deploy_user }}"`, the
      # common real-role shape) would otherwise reach the ssh command
      # line literally. Render them HERE, once, against the fully merged
      # context, exactly where Ansible's connection plugin renders its
      # own option vars. A render failure (undefined reference) leaves
      # the raw template in place: the connection then fails loudly
      # against a garbage user/port rather than silently falling back to
      # the inventory's identity - the silent fallback is the original
      # task-level-vars bug this whole feature exists to fix.
      # NOTE (#3299 follow-up, deliberately NOT reuse-hoisted): each
      # iteration writes its rendered value back into vars_context[key]
      # before the next key renders, so a later key referencing an
      # earlier connection key must see the rendered text. A single
      # substitutor aliasing vars_context would cache its lazily-built
      # evaluator/renderer over the pre-write hash (and its magic-var
      # COW fast path could alias the caller's hash), silently serving
      # the stale raw template. Hoisting needs a set_variable-based
      # refresh (which nulls evaluator/renderer) - a restructuring,
      # not a safe mechanical reuse.
      ConnectionSettings::CONNECTION_VAR_KEYS.each do |key|
        next unless (value = vars_context[key]?) && (text = value.as_s?) && text.includes?("{{")
        begin
          # ansible post-validates a connection PASSWORD strictly, so an
          # undefined reference there has to stay the raw template for
          # the task's own keyword gate to fail on - the lenient render
          # would erase it into "undefined" and let the task connect
          # (issue #1419, jedimt.authorized_keys' role var).
          if CONNECTION_PASSWORD_VAR_KEYS.includes?(key)
            vars_context[key] = JSON::Any.new(Krikri::VarSubstitutor.new(vars: vars_context).substitute(text, strict: true))
          else
            vars_context[key] = JSON::Any.new(Krikri::VarSubstitutor.new(vars: vars_context).substitute(text))
          end
        rescue
          # Any render failure leaves the raw template: the connection then
          # fails loudly on the garbage value instead of silently falling
          # back to the inventory identity (see the render-failure rule above).
        end
      end

      # The task's `port:` keyword (task > block > play, already folded at
      # parse time) is connection state, not a variable - hand it to
      # ConnectionSettings under its own hidden name so the ssh plugin's
      # vars-before-keyword ladder stays intact (real: an ansible_port
      # variable outranks the keyword, and the keyword never becomes
      # ansible_port itself). A templated value renders here, once, per
      # host/loop item, like every other connection key above. A value
      # ansible's int conversion refuses is left out: the executor's
      # keyword post-validation fails that task with real's message before
      # any dispatch.
      if (keyword_port = keyword_port_value(task, host, vars_context))
        vars_context[ConnectionSettings::KEYWORD_PORT_VAR] = JSON::Any.new(keyword_port.to_i64)
      end
    end

    # build_vars_context's final resolved-names publish (issue
    # 3295 leftover): extracted verbatim.
    private def publish_final_resolved_var_names(host : Host, registered : Hash(String, JSON::Any), vars_context : Hash(String, JSON::Any)) : Nil
      # Publish this host's execution-resolved (unsafe) variable names for
      # the re-templating gate - see VarSubstitutor's @@resolved_var_names
      # comment. Published here, AFTER every var layer, so the
      # fact-sourced entries below can tell a genuinely fact-sourced value
      # from an author override: any name whose final context value differs
      # from the fact store's was overwritten by a higher-precedence
      # author-defined template and stays safely re-renderable (Ansible only marks what the MODULE returned). Covers:
      # - every `register:` write (@registered_vars keys)
      # - every `set_fact:` write (@set_facts keys)
      # - every gathered fact (@facts keys - ansible_os_family,
      #   ansible_local, ansible_env, ... - the whole hostile-target
      #   surface, local .fact files included)
      # - the `ansible_facts` dict spelling of the same facts
      VarSubstitutor.set_resolved_var_names(host.name, resolved_var_names_for(host, registered, vars_context))
    end

    # build_vars_context's vars_files + role-defaults tiers (issue
    # 3295): extracted verbatim; the apply order here is the
    # precedence ladder (see the retained comments).
    private def apply_vars_files_and_role_defaults(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      # vars_files: sit ABOVE play vars and below role/task vars -
      # Ansible's documented order, verified live: a name set in both
      # `vars:` and a vars_file resolves to the FILE's value, and a later
      # file beats an earlier one. Merged here, straight after the tier
      # holding play_vars, so role_vars/task.vars below still win.
      unless @vars_files.empty?
        load_vars_files(host).each { |key, value| vars_context[key] = value }
      end
    end

    # build_vars_context's registered + role-vars + task.vars tiers
    # (issue #3295): formerly inline between the role-defaults tiers
    # above and base_context_b_for below; extracted verbatim with
    # its precedence order unchanged.
    private def apply_registered_and_role_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      registered = @registered_vars[host.name]

      unless @all_role_vars.empty?
        @all_role_vars.each do |key, value|
          next if registered.has_key?(key)
          vars_context[key] = value
        end
      end
      unless @dyn_public_vars.empty?
        @dyn_public_vars.each do |key, value|
          next if registered.has_key?(key)
          vars_context[key] = value
        end
      end

      if role_vars = task.role_vars
        role_vars.each do |key, value|
          next if registered.has_key?(key)
          vars_context[key] = value
        end
      end

      task.vars.each { |key, value| vars_context[key] = value }
    end

    # The ansible.cfg real would resolve for this run, as the
    # ansible_config_file magic var reports it, or null when there is none.
    # real's search order (lib/ansible/config/manager.py's
    # find_ini_config_file): $ANSIBLE_CONFIG, ./ansible.cfg,
    # ~/.ansible.cfg, /etc/ansible/ansible.cfg. krikri parses no INI, so
    # this only pins the PATH real would print; a config that exists but
    # whose settings krikri ignores is still what real reports here.
    private def ansible_config_file_magic_var : JSON::Any
      if cached = @ansible_config_file_magic_var
        return cached
      end
      resolved = if configured = ENV["ANSIBLE_CONFIG"]?.presence
                   JSON::Any.new(File.expand_path(configured))
                 else
                   candidates = [File.join(Dir.current, "ansible.cfg")]
                   if home = ENV["HOME"]?.presence
                     candidates << File.join(home, ".ansible.cfg")
                   end
                   candidates << "/etc/ansible/ansible.cfg"
                   if found = candidates.find { |candidate| File.exists?(candidate) }
                     JSON::Any.new(File.expand_path(found))
                   else
                     JSON::Any.new(nil)
                   end
                 end
      @ansible_config_file_magic_var = resolved
    end

    # The value the ansible_connection magic var defaults to for THIS
    # (task, host): a literally-delegated task takes the DELEGATE host's
    # connection (Ansible's PlayContext.update_vars seeds it into the
    # task vars - see the injection site in #build_vars_context), with
    # the same never-inherit-the-origin rule every delegate dispatch
    # site applies: the delegate's own inventory ansible_connection
    # when it has one, the localhost spellings mean local, everything
    # else means ssh. A delegate name that resolves to no inventory
    # entry takes the same ssh fallback resolve_delegate_host uses for
    # its unresolvable delegate Host, so a `when:` on a delegated task
    # and the actual dispatch can never disagree about the connection.
    # Everything else keeps the origin default local_connection? has
    # always answered with.
    private def default_connection_for(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : String
      delegate_to = task.delegate_to
      return delegate_connection_from(delegate_to) if delegate_to && !delegate_to_templated?(delegate_to)
      # An explicit SSM alias is reported verbatim in play_context, never
      # flattened to "ssh" (play_context.remote_addr/connection drives
      # controller-side plugins).
      if raw = ConnectionTypes.ssm_name(host, vars_context)
        return raw
      end
      PluginManager.local_connection?(host, vars_context) ? "local" : "ssh"
    end

    # A delegate_to: whose value still carries template tags cannot name
    # a known host here - the name is only known after templating, on
    # the delegate-resolution sites that run per task/item afterwards.
    private def delegate_to_templated?(delegate_to : String) : Bool
      template_marker?(delegate_to)
    end

    private def delegate_connection_from(delegate_name : String) : String
      if (inventory = @inventory) && !(delegate = inventory.get_hosts(delegate_name)).empty?
        if conn = delegate.first.vars["ansible_connection"]?.try(&.as_s?)
          return conn
        end
        # An inventory-RESOLVED delegate without its own
        # ansible_connection is a plain ssh target even when its name is
        # a localhost spelling (issue #677 - real ansible-core treats an
        # inventory-defined localhost as a regular host; only the
        # implicit one is local). Note the implicit localhost carries
        # ansible_connection=local in its vars, so it is answered by the
        # branch above, never by the fallback below.
        return "ssh"
      end
      # Unresolvable delegate name: the same shape resolve_delegate_host
      # gives its fallback Host (implicit localhost is local, everything
      # else ssh), so a `when:` on the task and the dispatch agree.
      delegate_name == "localhost" || delegate_name == "127.0.0.1" ? "local" : "ssh"
    end

    # The inventory entry a LITERAL delegate_to: names, or nil when no
    # entry matches it (real hands those a bare Host, whose own delegated
    # vars carry only their name as the address).
    private def literal_delegate_host(delegate_name : String) : Host?
      inventory = @inventory
      return nil unless inventory
      resolved = inventory.get_hosts(delegate_name)
      resolved.empty? ? nil : resolved.first
    end

    # The delegate's connection details as ansible resolves them for a
    # delegated task: the delegate's own ssh/host/port/user/private-key
    # vars (legacy `ansible_ssh_*` spelling first, the order real's
    # MAGIC_VARIABLE_MAPPING checks), the delegate's name when it defines
    # no address, and its source play-context private key when it defines
    # none. port/user stay nil when nothing supplies them (real's
    # DEFAULT_REMOTE_PORT has no default and an absent remote_user stays
    # unset) - see the seeding site in #build_vars_context.
    private def delegated_connection_values(delegate : Host?, delegate_name : String) : NamedTuple(host: String, port: JSON::Any?, user: JSON::Any?, private_key: JSON::Any?)
      addr = delegate_connection_var(delegate, "ansible_ssh_host").try(&.as_s?) ||
             delegate_connection_var(delegate, "ansible_host").try(&.as_s?)
      port = delegate_connection_var(delegate, "ansible_ssh_port") || delegate_connection_var(delegate, "ansible_port")
      user = delegate_connection_var(delegate, "ansible_ssh_user") || delegate_connection_var(delegate, "ansible_user")
      key = delegate_connection_var(delegate, "ansible_ssh_private_key_file") || delegate_connection_var(delegate, "ansible_private_key_file")
      key ||= ConnectionSettings.configured_private_key_file.try { |path| JSON::Any.new(path) }
      {host: addr || delegate_name, port: port, user: user, private_key: key}
    end

    # Play vars outrank a host's inventory vars and apply to the DELEGATE
    # too - real builds the delegated vars with the play in hand
    # (get_vars(play, host=delegate, ...)), so a play-level
    # `vars: {ansible_host: ...}` names the delegate's address.
    private def delegate_connection_var(delegate : Host?, key : String) : JSON::Any?
      @play_vars[key]? || delegate.try(&.vars[key]?)
    end

    # PlayContext.update_vars' seeding for a delegated task - see the call
    # site comment in #build_vars_context. Both spellings of every
    # connection var get the delegate's value, and only where the origin
    # has not defined that exact name already (real's update_vars checks
    # each variable name separately, so a task that pins only the legacy
    # `ansible_ssh_user` keeps it while the canonical spelling still
    # takes the delegate's).
    private def seed_delegated_connection_vars(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      delegate_name = task.delegate_to
      return unless delegate_name && !delegate_name.empty? && !delegate_to_templated?(delegate_name)
      seed_delegated_connection_vars(delegate_name, vars_context) { |key| vars_context.has_key?(key) }
    end

    # The same fill, with the caller deciding what counts as the origin
    # already carrying a name. A templated delegate is resolved after
    # every variable layer merged, where this method's own magic fallbacks
    # (the inventory-name ansible_host, the synthesized legacy aliases,
    # the connection default) are already present in the context but are
    # NOT origin definitions - real's fill only skips a name the origin's
    # own task vars carry (issue #1304).
    private def seed_delegated_connection_vars(delegate_name : String, vars_context : Hash(String, JSON::Any), &origin_defines : String -> Bool) : Nil
      conn = delegated_connection_values(literal_delegate_host(delegate_name), delegate_name)
      {"ansible_ssh_host", "ansible_host"}.each do |key|
        vars_context[key] = JSON::Any.new(conn[:host]) unless origin_defines.call(key)
      end
      if port = conn[:port]
        {"ansible_ssh_port", "ansible_port"}.each do |key|
          vars_context[key] = port unless origin_defines.call(key)
        end
      end
      if user = conn[:user]
        {"ansible_ssh_user", "ansible_user"}.each do |key|
          vars_context[key] = user unless origin_defines.call(key)
        end
      end
      if key = conn[:private_key]
        {"ansible_ssh_private_key_file", "ansible_private_key_file"}.each do |name|
          vars_context[name] = key unless origin_defines.call(name)
        end
      end
      # ansible_connection is seeded by #default_connection_for (the same
      # fill-if-absent rule), and an origin's explicit value outranks the
      # delegate's exactly as update_vars leaves it.
    end

    # Whether the ORIGIN host's own variable layers define *key*. Only
    # those count: ansible's delegated fill (PlayContext.update_vars)
    # skips a name present in the origin's final task vars, while the
    # magic values #build_vars_context injects itself (ansible_host
    # defaulting to the inventory name, the synthesized legacy aliases,
    # the connection fallback) are exactly what a delegated task must see
    # replaced by the delegate's - live-verified vs 2.21.6 (issue #1304:
    # an origin ansible_host survives, its ansible_ssh_host/ansible_user/
    # ansible_port do not). A task `connection:` keyword also counts for
    # ansible_connection: it is that task's own explicit choice.
    private def origin_defines_connection_var?(task : Task, host : Host, key : String) : Bool
      return true if key == "ansible_connection" && task.connection
      var_layer_defines?(task, host, key)
    end

    # Whether a real VARIABLE layer defines *key* on *host* - the same
    # layers ansible's VariableManager.get_vars() merges, and nothing
    # else. A play/task keyword (connection:/remote_user:) and the
    # connection defaults are PlayContext state, not variables, which is
    # why they do not count here: real's `vars` snapshot is finished
    # before PlayContext.update_vars() copies them into the task vars
    # (issue #2290).
    private def var_layer_defines?(task : Task, host : Host, key : String) : Bool
      return true if @play_vars.has_key?(key)
      # -c's value lives in host.vars but is a connection DEFAULT, not a
      # variable (see Host#connection_from_cli).
      unless key == "ansible_connection" && host.connection_from_cli?
        return true if host.vars.has_key?(key)
      end
      return true if @registered_vars[host.name]?.try(&.has_key?(key)) || @facts[host.name]?.try(&.has_key?(key))
      return true if @set_facts[host.name]?.try(&.has_key?(key))
      return true if @included_vars[host.name]?.try(&.has_key?(key))
      return true if @all_role_defaults.has_key?(key) || @all_role_vars.has_key?(key) || @dyn_public_defaults.has_key?(key) || @dyn_public_vars.has_key?(key)
      return true if task.role_defaults.try(&.has_key?(key)) || task.role_vars.try(&.has_key?(key))
      return true if task.vars.has_key?(key) || @extra_vars.has_key?(key)
      return false if @vars_files.empty?
      load_vars_files(host).has_key?(key)
    end

    # The play's own `roles:`/import_role: role names, in play order - what
    # real reports as ansible_play_role_names/role_names. A task a dynamic
    # include_role pulled in is NOT one of them (role_invocation_id is set
    # only for those).
    private def play_role_names : Array(String)
      @play_role_names ||= begin
        names = [] of String
        seen = Set(String).new
        collect_play_role_names(@tasks, names, seen)
        collect_play_role_names(@handlers, names, seen)
        names
      end
    end

    # *seen* is the membership set for *names*: the old `names.includes?`
    # made role collection O(n^2) in the number of distinct role names
    # (issue #3299). Order is unchanged - first sighting wins, as before.
    private def collect_play_role_names(tasks : Array(Task), names : Array(String), seen : Set(String)) : Nil
      tasks.each do |task|
        if (role_name = task.role_name) && task.role_invocation_id.nil? &&
           task.role_parent_names.try(&.empty?) != false
          if seen.add?(role_name)
            names << role_name
          end
        end
        task.block_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
        task.rescue_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
        task.always_tasks.try { |nested| collect_play_role_names(nested, names, seen) }
      end
    end

    # Real's role_uuid magic var, formatted exactly like get_unique_id():
    # the node MAC, one random per-process hex pair and a per-role counter.
    # Only the tail can ever match (the random part differs between two real
    # runs too), but the key has to exist in a `vars` dump (issue #2290).
    private def role_uuid_for(role_name : String) : String
      uuids = (@role_uuids ||= {} of String => String)
      if cached = uuids[role_name]?
        return cached
      end
      random = (@role_uuid_random ||= Random::Secure.hex(4))
      mac = node_mac_hex
      value = "#{mac[0, 8]}-#{mac[8, 4]}-#{random[0, 4]}-#{random[4, 4]}-#{uuids.size.to_s(16).rjust(12, '0')}"
      uuids[role_name] = value
      value
    end

    # Python's uuid.getnode(): the first unicast interface MAC as 12 hex
    # characters.
    private def node_mac_hex : String
      @node_mac ||= begin
        macs = begin
          Dir.children("/sys/class/net").sort.compact_map do |iface|
            File.read("/sys/class/net/#{iface}/address").strip
          end
        rescue File::Error | ArgumentError
          [] of String
        end
        first = macs.find { |mac| mac != "00:00:00:00:00:00" } || "000000000000"
        first.delete(':')
      end
    end

    # ansible_delegated_vars plus PlayContext.update_vars' connection
    # magic for *delegate_name*, applied to a task vars context whose
    # delegate has just been named. Shared by the build-time resolution
    # of a templated delegate_to: and the per-item re-resolution of one
    # that templates from the loop variable (issue #1304).
    private def apply_delegated_task_vars(task : Task, host : Host, delegate_name : String, vars_context : Hash(String, JSON::Any)) : Nil
      return if delegate_name.empty?
      delegate = literal_delegate_host(delegate_name)
      vars_context["ansible_delegated_vars"] = JSON::Any.new({
        delegate_name => JSON::Any.new(delegated_vars_for(task, host, delegate, delegate_name)),
      })
      seed_delegated_connection_vars(delegate_name, vars_context) { |key| origin_defines_connection_var?(task, host, key) }
      unless origin_defines_connection_var?(task, host, "ansible_connection")
        vars_context["ansible_connection"] = JSON::Any.new(delegate_connection_from(delegate_name))
      end
    end

    # A templated delegate_to: names its host only once the task's whole
    # variable set exists, which is why real's _calculate_delegate_to runs
    # against the finalized task vars. Resolving it at the end of
    # build_vars_context lets exactly those vars name it, and hands the
    # delegate's ansible_delegated_vars/connection magic to every later
    # template (args, when:, failed_when:) the way a literal delegate_to:
    # already does (issue #1304).
    private def apply_templated_delegate_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Nil
      delegate_to = task.delegate_to
      return unless delegate_to && delegate_to_templated?(delegate_to)
      # A name that cannot be templated yet (a looped delegate_to:
      # referencing the not-yet-bound loop variable) keeps the origin
      # fallbacks; the per-item re-resolution applies the real one. The
      # lenient render answers that "not yet" as the unresolved sentinel
      # "undefined", which must NOT be filled in as if it named a host:
      # ansible never calculates a delegate for a name it cannot template,
      # while filling it here stamped `ansible_ssh_host: undefined` into the
      # task's own context (the origin rarely defines the legacy spelling),
      # and ConnectionSettings.resolve prefers that spelling - so a looped
      # handler delegating to "{{ item }}" dialled the literal host
      # "undefined" (alvistack.podman's "podman | systemctl restart
      # podman.service", issue #2241). A regular looped task escapes it only
      # because its own per-item re-resolution overwrites the value.
      delegate_name = begin
        VarSubstitutor.new(vars: vars_context, host_name: host.name).substitute(delegate_to)
      rescue ex
        raise ex unless render_failure?(ex)
        nil
      end
      return unless delegate_name && !delegate_name.empty? && delegate_name != LENIENT_UNDEFINED_SENTINEL
      apply_delegated_task_vars(task, host, delegate_name, vars_context)
    end

    # VariableManager.get_delegated_vars_and_hostname()'s dict for one
    # delegate: real answers with
    # get_vars(play, host=delegated_host, task, include_hostvars=True) and
    # then stamps the ORIGIN's inventory_hostname over the delegate's own -
    # the dispatched module still runs for the play host (vars/manager.py,
    # live-verified 2.21.6). Building that as "the delegate's own variables
    # plus a couple of magic keys" made every play-level magic var
    # (ansible_play_hosts/ansible_play_name/ansible_run_tags/environment/
    # ansible_version/...) and the play's own vars missing from the set,
    # which is what krikri-playbook-generator's `debug:
    # var=ansible_delegated_vars` probe reported (issue #2660). So the
    # layers are merged here and the magic set then comes from the same
    # apply_host_magic_vars/#apply_vars_snapshot assembly a normal host's
    # scope uses, run for the DELEGATE.
    #
    # PlayContext.set_task_and_variable_override() then mutates this very
    # dict in place with ansible_host/ansible_port/ansible_user (each only
    # where the delegate's own vars define no spelling of it), which is why
    # those three are filled AFTER the `vars` snapshot below: real's
    # snapshot predates the mutation too, so a nested `vars` in the printed
    # set carries no ansible_host for a delegate that never defined one.
    private def delegated_vars_for(task : Task, host : Host, delegate : Host?, delegate_name : String) : Hash(String, JSON::Any)
      # Cached per (origin, delegate, task, generation) like the base
      # contexts (issue #3299): this used to rebuild the delegate's whole
      # variable set - layers, magic assembly, snapshot - for every
      # delegated task on every host. A dup is returned (see the ivar
      # comment): real mutates this dict in place afterwards, and callers
      # embed it under `ansible_delegated_vars`.
      cache_key = "#{host.name}\u0000#{delegate_name}\u0000#{task.object_id}\u0000#{@hv_generation}"
      cache = (@delegated_vars_cache ||= Hash(String, Hash(String, JSON::Any)).new)
      if cached = cache[cache_key]?
        return cached.dup
      end
      assembled = delegated_vars_assemble(task, host, delegate, delegate_name)
      cache.clear
      cache[cache_key] = assembled
      assembled.dup
    end

    private def delegated_vars_assemble(task : Task, host : Host, delegate : Host?, delegate_name : String) : Hash(String, JSON::Any)
      # Not the cached base contexts: those index per-PLAY-host stores with
      # `[]`, and a delegate need not be a host of this play (the
      # cross-group `delegate_to: other_group_host` idiom) - the stores are
      # looked up optionally here. A name the inventory does not know gets
      # the same bare Host real constructs for it (no vars, no groups).
      delegate_host = delegate || Host.new(delegate_name)
      delegated = delegated_base_vars_for(task, delegate_host, delegate)
      apply_host_magic_vars(delegated, task, delegate_host, connection_default: false, task_job_vars: false)
      apply_vars_snapshot(delegated, task, delegate_host)
      # The dump carries the inventory-only hostvars view, exactly like the
      # `vars` snapshot (see #inventory_hostvars_view).
      if (hostvars_value = delegated["hostvars"]?)
        delegated["hostvars"] = inventory_hostvars_view(hostvars_value)
      end
      unless delegate
        # A delegate the inventory does not know: real's bare Host has no
        # groups, so its group_names magic is an empty list - the magic
        # assembly above only fills group_names when an inventory exists.
        delegated["group_names"] ||= JSON::Any.new([] of JSON::Any)
      end
      delegated["inventory_hostname"] = JSON::Any.new(host.name)
      # The same override's address rule: ansible_host falls back to the
      # delegate's NAME only where the delegate defines no address in either
      # spelling, so a legacy ansible_ssh_host alone leaves it undefined -
      # the magic assembly always fills ansible_host for the host it runs for.
      if delegated.has_key?("ansible_ssh_host") && !var_layer_defines?(task, delegate_host, "ansible_host")
        delegated.delete("ansible_host")
      end
      unless delegated.has_key?("ansible_ssh_port") || delegated.has_key?("ansible_port")
        delegated["ansible_port"] = JSON::Any.new(nil)
      end
      unless delegated.has_key?("ansible_ssh_user") || delegated.has_key?("ansible_user")
        user = task.remote_user || @remote_user
        delegated["ansible_user"] = user ? JSON::Any.new(user) : JSON::Any.new(nil)
      end
      delegated
    end

    # The variable LAYERS of real's get_vars(play, host=delegate, task) for
    # one delegate - everything below the magic set, in real's own
    # precedence order (role defaults, the delegate's inventory vars and
    # facts, play vars and vars_files, role vars, task vars, include_vars,
    # set_fact/register, extra vars). Same tiers and same order as
    # build_vars_context merges them for the play host; only where a value
    # comes from is per-host (the delegate's inventory entry, facts,
    # include_vars and registered/set_fact stores).
    private def delegated_base_vars_for(task : Task, delegate_host : Host, delegate : Host?) : Hash(String, JSON::Any)
      delegated = Hash(String, JSON::Any).new(initial_capacity: 128)
      # Role defaults are the lowest tier and fill only - this task's own
      # role ahead of the play-wide layer, the order #build_vars_context
      # uses so another role's default never beats this role's own.
      if defaults = task.role_defaults
        defaults.each { |key, value| delegated[key] ||= value }
      end
      @all_role_defaults.each { |key, value| delegated[key] ||= value } unless @all_role_defaults.empty?
      @dyn_public_defaults.each { |key, value| delegated[key] ||= value } unless @dyn_public_defaults.empty?
      if delegate
        delegate.vars.each { |key, value| delegated[key] = value }
        set_fact_keys = @set_facts[delegate.name]?
        @facts[delegate.name]?.try do |facts|
          facts.each do |key, value|
            # ansible's clean_facts -> strip_internal_keys: `_ansible_*`
            # module internals (the gather marker above all) never reach
            # the top-level delegated vars; the nested `ansible_facts`
            # dict keeps them.
            next if key.starts_with?("_ansible_")
            delegated[key] ||= value unless set_fact_keys.try(&.has_key?(key))
          end
        end
      end
      @play_vars.each { |key, value| delegated[key] = value }
      unless @vars_files.empty?
        load_vars_files(delegate_host).each { |key, value| delegated[key] = value }
      end
      registered = @registered_vars[delegate_host.name]?
      unless @all_role_vars.empty?
        @all_role_vars.each do |key, value|
          next if registered.try(&.has_key?(key))
          delegated[key] = value
        end
      end
      unless @dyn_public_vars.empty?
        @dyn_public_vars.each do |key, value|
          next if registered.try(&.has_key?(key))
          delegated[key] = value
        end
      end
      if role_vars = task.role_vars
        role_vars.each do |key, value|
          next if registered.try(&.has_key?(key))
          delegated[key] = value
        end
      end
      task.vars.each { |key, value| delegated[key] = value }
      if delegate
        @included_vars[delegate.name]?.try(&.each { |key, value| delegated[key] = value })
        registered.try(&.each { |key, value| delegated[key] = value })
        @set_facts[delegate.name]?.try(&.each { |key, value| delegated[key] = value })
      end
      @extra_vars.each { |key, value| delegated[key] = value }
      delegated
    end

    # Names whose current value came from EXECUTION (register:, set_fact:,
    # gathered facts) for *host* - see VarSubstitutor.set_resolved_var_names.
    # A fact name the author overrides with a different value in
    # *vars_context* is author data again and stays re-renderable.
    private def resolved_var_names_for(host : Host, registered : Hash(String, JSON::Any), vars_context : Hash(String, JSON::Any)) : Set(String)
      resolved_names = Set(String).new(registered.keys)
      @set_facts[host.name]?.try(&.each_key { |key| resolved_names.add(key) })
      set_fact_keys = @set_facts[host.name]?
      @facts[host.name].each do |key, value|
        next if set_fact_keys.try(&.has_key?(key))
        next if registered.has_key?(key)
        next if (ctx_val = vars_context[key]?) && ctx_val != value
        resolved_names.add(key)
      end
      resolved_names.add("ansible_facts") unless @facts[host.name].empty?
      resolved_names
    end

    # The template expression *source* is a direct data reference if it is
    # either exactly one `{{ ... }}` span with no author literal text
    # around it, or contains no template markers at all and is an
    # identifier-led expression. Anything else - a literal list element
    # like `"{{ ansible_os_family }}.yml"` (literal `.yml` around the span),
    # a multi-span string, a `{%`-block form - carries AUTHOR template text
    # and is never a taint source. Returns the expression text to scan for
    # referenced identifiers, or nil.
    private def direct_reference_expression(source : String) : String?
      stripped = source.strip
      return nil unless VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
      return nil if stripped.includes?("{%") || stripped.includes?("{#")
      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.empty? || inner.includes?("{{") || inner.includes?("}}")
      inner
    end

    # Ansible's variable manager treats `ansible_ssh_user`/
    # `ansible_ssh_host`/`ansible_ssh_port` as deprecated-but-still-
    # honored aliases of `ansible_user`/`ansible_host`/`ansible_port` -
    # but only in the FINAL task-argument templating context. Loop-source
    # resolution (and the loop items it recursively renders) sees an
    # earlier vars snapshot where the synthesis never happened, so
    # `loop: ["{{ ansible_ssh_user }}"]` - or a role default like
    # f500.bashrc's own `bashrc_users: ["{{ ansible_ssh_user }}"]`
    # (round900321) later fed to `with_items:` - hard-fails with
    # "'ansible_ssh_user' is undefined" on ansible-playbook, while
    # the same reference in a plain task arg (or a `when:`, or a role
    # default reached through task-arg templating - round168's
    # geerlingguy.phergie `phergie_user: "{{ ansible_ssh_user }}"`
    # default feeding `file: {owner: "{{ phergie_user }}"}`) resolves
    # fine. Live-verified all four shapes against ansible-playbook
    # this session. This engine used to synthesize the aliases inside the
    # cached baseA layer, making them visible to EVERYTHING - which
    # resolved f500.bashrc's defaults the way phergie's resolve, where
    # Ansible fails them. Synthesized with `||=` in both directions,
    # so an inventory line that already sets the legacy spelling
    # explicitly still wins and stays a REAL variable - visible in loop
    # sources too, exactly as Ansible treats an explicitly-set var.
    private def synthesize_legacy_ssh_aliases(vars_context : Hash(String, JSON::Any)) : Nil
      if user = vars_context["ansible_user"]?
        vars_context["ansible_ssh_user"] ||= user
      elsif ssh_user = vars_context["ansible_ssh_user"]?
        vars_context["ansible_user"] ||= ssh_user
      end
      if host_val = vars_context["ansible_host"]?
        vars_context["ansible_ssh_host"] ||= host_val
      elsif ssh_host = vars_context["ansible_ssh_host"]?
        vars_context["ansible_host"] ||= ssh_host
      end
      if port = vars_context["ansible_port"]?
        vars_context["ansible_ssh_port"] ||= port
      elsif ssh_port = vars_context["ansible_ssh_port"]?
        vars_context["ansible_port"] ||= ssh_port
      end
    end

    # The vars snapshot loop-SOURCE resolution must see: identical to the
    # task-arg context except that synthesized legacy ssh aliases are
    # absent (Ansible's own scoping - see #build_vars_context's
    # synthesis comment for the verified matrix). Cheap in the common
    # case: a full alias-free rebuild is only needed when a legacy
    # spelling is present at all - if none of the three keys is in the
    # context, neither a synthesized nor an explicit copy exists, so any
    # lookup resolves identically either way and the caller's own context
    # is returned as-is. An EXPLICITLY-set legacy spelling (inventory/
    # play vars/task vars) survives the rebuild - it's a real variable,
    # visible in loop sources exactly as Ansible treats it.
    #
    # The rebuild must stay loop-lenient (round962000, the confirm-phase
    # re-run of stackhpc.luks after the original loop_lenient_vars fix):
    # this context exists to resolve the loop SOURCE itself, so it is
    # built even earlier than the caller's pre-loop render - `item` is
    # doubly unbound here. Without the flag, a looped task's vars:
    # expression hitting a raising filter re-raised as an UNHANDLED
    # FilterFailureError (render_task_vars' UnknownFilterError branch
    # re-raises when not lenient) and crashed the whole process instead
    # of degrading to var-absent. Only this rebuild needs the flag here -
    # the early-return path hands back a context the caller already built
    # leniently.
    private def loop_source_vars_context(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      return vars_context unless {"ansible_ssh_user", "ansible_ssh_host", "ansible_ssh_port"}.any? { |key| vars_context.has_key?(key) }
      # Memoized (issue #3299): this alias-free rebuild used to run again
      # for every caller that asked within one task resolution - the loop
      # source, then each become-keyword render - at the full cost of a
      # build_vars_context each time. Keyed by task identity + host +
      # generation like the base-context caches. A dup is handed out: the
      # snapshot itself must stay pristine for the next reader, and
      # become_keyword_vars_context adds loop bindings to what it gets.
      key = "#{task.object_id}\u0000#{host.name}\u0000#{@hv_generation}"
      if cached = @alias_free_context_cache
        return cached.dup if @alias_free_context_key == key
      end
      rebuilt = build_vars_context(task, host, include_legacy_ssh_aliases: false, loop_lenient_vars: task_has_loop?(task))
      @alias_free_context_cache = rebuilt
      @alias_free_context_key = key
      rebuilt.dup
    end

    # Ansible-core 2.19.11's legacy ssh alias magic (see
    # synthesize_legacy_ssh_aliases for the task-arg half of the matrix)
    # is NOT visible when templating the become:/become_user: keywords:
    # `become_user: "{{ ansible_ssh_user }}"` hard-fails strict with
    # "'ansible_ssh_user' is undefined" even with ansible_user set in the
    # inventory, and so does a role default that merely routes to it
    # (issue #420, ansible-role.nodejs's `role_nodejs_nvm_user:
    # "{{ ansible_ssh_user }}"` feeding `become_user:` - ansible aborts
    # with exit 2 while krikri resolved the alias and RAN the task).
    # Live-verified vs ansible-playbook for both keywords, direct and
    # role-default-routed, while name:/when:/environment:/timeout: and the
    # module args all still resolve the alias on the same engine.
    #
    # So the become keyword templates render against the same alias-free
    # snapshot loop-source resolution uses, with the per-iteration loop
    # bindings carried over from the caller's context - unlike a loop
    # SOURCE, a `become_user: "{{ item }}"` is evaluated with the item
    # bound (real templates it per iteration), and dropping that binding
    # would regress it. An EXPLICITLY-set legacy spelling survives the
    # rebuild (it is a real inventory/task var, visible to become_user in
    # ansible too), exactly like the loop-source snapshot guarantees.
    private def become_keyword_vars_context(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      ctx = loop_source_vars_context(task, host, vars_context)
      return ctx if ctx.same?(vars_context)
      if item = vars_context["item"]?
        ctx["item"] ||= item
      end
      if (loop_var = task.loop_kw.var) && (value = vars_context[loop_var]?)
        ctx[loop_var] ||= value
      end
      if (index_var = task.index_var) && (value = vars_context[index_var]?)
        ctx[index_var] ||= value
      end
      if extended = vars_context["ansible_loop"]?
        ctx["ansible_loop"] ||= extended
      end
      if loop_var_name = vars_context["ansible_loop_var"]?
        ctx["ansible_loop_var"] ||= loop_var_name
      end
      if index_var_name = vars_context["ansible_index_var"]?
        ctx["ansible_index_var"] ||= index_var_name
      end
      ctx
    end

    # The substitutor the become/become_user keyword templates render
    # with: the caller's own unless its context carries a legacy ssh
    # alias (synthesized OR explicit), in which case a fresh one over the
    # alias-free snapshot - see #become_keyword_vars_context.
    private def become_keyword_substitutor(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : VarSubstitutor
      ctx = become_keyword_vars_context(task, host, vars_context)
      return substitutor if ctx.same?(vars_context)
      # Same memo key as the alias-free snapshot #become_keyword_vars_context
      # just built (or dup'd): the become/become_user/become_method renders
      # of one task resolution each allocated a fresh substitutor over an
      # identical context. A loop-carrying caller adds its bindings to the
      # dup before this point, so a ctx that is not a dup of the cached
      # snapshot (carrying item/loop bindings) must not reuse a substitutor
      # built over the bare snapshot - fall through to the fresh allocation
      # there, exactly as before. The cached substitutor is built only over
      # the pristine snapshot itself.
      if (cached_ctx = @alias_free_context_cache) && ctx.size == cached_ctx.size
        identical = true
        ctx.each_key do |k|
          unless cached_ctx.has_key?(k)
            identical = false
            break
          end
        end
        if identical
          key = @alias_free_context_key
          if key && @alias_free_substitutor_key == key && (cached_sub = @alias_free_substitutor_cache)
            return cached_sub
          end
          built = VarSubstitutor.new(vars: cached_ctx, host_name: host.name)
          @alias_free_substitutor_cache = built
          @alias_free_substitutor_key = key
          return built
        end
      end
      VarSubstitutor.new(vars: ctx, host_name: host.name)
    end

    # First of the 2 #build_vars_context base caches - see the
    # @base_context_a_cache ivar's own comment for why there are 2 and
    # what order this preserves. @play_vars is fixed for this
    # TaskExecutor's whole lifetime (assigned once, in #initialize -
    # `grep -n '@play_vars\s*='` finds no other write); host.vars never
    # mutates mid-play either (audited the same way for item #16 above -
    # every `host.vars[...]` site in this file is a READ); leaving
    # @registered_vars[host.name] as this cache's only real input,
    # already covered by @hv_generation's own invalidation contract.
    private def base_context_a_for(host : Host) : Hash(String, JSON::Any)
      if @base_context_a_generation[host.name]? == @hv_generation
        return @base_context_a_cache[host.name]
      end

      result = Hash(String, JSON::Any).new(initial_capacity: 128)
      host.vars.each { |key, value| result[key] = value }
      @play_vars.each { |key, value| result[key] = value }
      # Optional: a delegate need not be a host of this play (see
      # delegated_base_vars_for), so its stores may never have been made.
      @registered_vars[host.name]?.try(&.each { |key, value| result[key] = value })

      # Ordinary gathered facts (setup:/package_facts:/service_facts:/
      # etc, i.e. everything in @facts that ISN'T also in @set_facts)
      # fill in here LAST, via `||=` - Ansible's "host facts" tier
      # sits below play vars/inventory vars/registered vars, so any of
      # those already present in `result` must win. A key present in
      # BOTH @facts and @set_facts (the set_fact case) is skipped here
      # entirely; base_context_b_for applies it unconditionally at the
      # correct high tier instead.
      set_fact_keys = @set_facts[host.name]?
      @facts[host.name]?.try do |host_facts|
        host_facts.each do |key, value|
          next if set_fact_keys.try(&.has_key?(key))
          # `_ansible_*` entries are module-response internals - the gather
          # marker `_ansible_facts_gathered` above all. Ansible keeps them
          # in the fact cache and the `ansible_facts` dict (namespace_facts)
          # but strips them from the top-level fact vars
          # (clean_facts -> strip_internal_keys), so a `{{` `_ansible_...`
          # `}}` read is undefined there even though the nested
          # `ansible_facts` entry is true - verified against ansible-core
          # 2.21.6, and needed now that a shared pickle cache feeds
          # Ansible-written facts into this store.
          next if key.starts_with?("_ansible_")
          result[key] ||= value
        end
      end

      @base_context_a_cache[host.name] = result
      @base_context_a_generation[host.name] = @hv_generation
      result
    end

    # Second of the 2 #build_vars_context base caches - included_vars +
    # facts, applied in that exact relative order so a same-key
    # collision between them resolves identically to the pre-cache code
    # (which merged them in this same sequence). Deliberately does NOT
    # also cache the 3 host-magic keys (inventory_hostname/
    # ansible_hostname/ansible_host) the old code applied right after -
    # unlike included_vars/facts, those 2 `||=`s need to see whatever
    # `host.vars` (baseA, merged into vars_context BEFORE this cache) may
    # already have set for the SAME keys (an inventory line like `web1
    # ansible_host=192.0.2.55` must win). A `||=` evaluated only against
    # THIS method's own small hash - which has no idea what baseA already
    # put in vars_context - would set them unconditionally instead,
    # clobbering the real inventory value; caught by
    # `cli_spec.cr`'s own "does not overwrite an inventory ansible_host
    # with the inventory name" spec. Cheap enough (3 conditional
    # assignments) to just apply directly against the real vars_context
    # in #build_vars_context instead of caching. All real inputs here are
    # covered by @hv_generation's existing invalidation contract -
    # @included_vars gained a bump site at #execute_include_vars (its
    # only writer) as part of this change; @facts was already covered by
    # facts_dict_for above.
    private def base_context_b_for(host : Host) : Hash(String, JSON::Any)
      if @base_context_b_generation[host.name]? == @hv_generation
        return @base_context_b_cache[host.name]
      end

      result = Hash(String, JSON::Any).new(initial_capacity: 128)
      @included_vars[host.name]?.try(&.each { |key, value| result[key] = value })
      @failure_vars[host.name]?.try(&.each { |key, value| result[key] = value })
      # Only the set_fact subset rides at this high tier - see the
      # @set_facts ivar comment. Ordinary gathered facts (setup:/
      # package_facts:/service_facts:/etc) are filled in at the LOW
      # tier instead, inside base_context_a_for.
      @set_facts[host.name]?.try(&.each { |key, value| result[key] = value })

      @base_context_b_cache[host.name] = result
      @base_context_b_generation[host.name] = @hv_generation
      result
    end

    # A set_fact ranks ABOVE a task's own `vars:` on Ansible's precedence
    # ladder, so a name a set_fact already holds for this host can never
    # be read through a same-named task var. The loop paths restore a
    # task's raw vars: text per item to re-render values referencing
    # `item` - that restore must leave such a name alone, or every
    # iteration reads the task var instead of the fact. Found with
    # cowops.debian-php-extensions' `set_fact: php_packages: "{{
    # php_packages + [...] }}"` loop (`vars: php_packages: []`):
    # ansible accumulates across items, krikri re-seeded the empty task
    # var each iteration and ended with only the last package, which
    # then decided which missing package its apt task reported.
    private def set_fact_outranks_task_var?(host_name : String, key : String) : Bool
      @set_facts[host_name]?.try(&.has_key?(key)) || false
    end

    # Memoized "ansible_facts.*" dict for one host - see
    # build_vars_context's own comment for why this dict has to exist
    # separately from the flat `ansible_os_family`-style keys already in
    # @facts[host.name].
    #
    # Invalidation contract: @facts[host.name] has exactly 3 real
    # mutation sites in this file (audited directly, not assumed -
    # `grep -n '@facts\[.*\]\s*=\|@facts\[.*\]\.clear' executor.cr`) -
    # gather_facts's full replace, merge_ansible_facts's per-key write
    # (the path set_fact:/package_facts:/etc all go through), and meta:
    # clear_facts's #clear. Every one of the 3 deletes this host's cache
    # entry (`@facts_dict_cache.delete(host.name)`) in the same
    # statement that mutates @facts, so the next call here always sees a
    # cache miss and rebuilds from the fresh @facts contents - there is
    # no 4th mutation site to miss (unlike the general vars_context
    # caching in item #1 of SUGGESTED_PERFORMANCE_IMPROVEMENTS.md, which
    # this deliberately does NOT attempt: task.vars/role_vars/
    # role_defaults vary per TASK, not just per host, and that item's own
    # writeup flags exactly why a full-context cache needs a much more
    # exhaustive invalidation audit than this narrow one).
    private def facts_dict_for(host_name : String) : Hash(String, JSON::Any)
      @facts_dict_cache[host_name] ||= begin
        facts_dict = Hash(String, JSON::Any).new(initial_capacity: 128)
        # Optional: a delegated host need not be a host of this play, and has
        # no fact cache at all then (real answers an empty dict for it).
        (@facts[host_name]? || {} of String => JSON::Any).each do |key, value|
          # ansible_local is the ONE fact real Ansible keeps its ansible_
          # prefix inside the ansible_facts dict (`ansible_facts
          # ['ansible_local']` is defined and `ansible_facts['local']` is
          # NOT - live-verified against ansible-core 2.19.11, where a
          # key-listing debug over a fully gathered host shows ansible_local
          # as the only ansible_-prefixed survivor). Oefenweb.mydumper's
          # build-skip chain (`ansible_facts['ansible_local'] is not
          # defined or ...`, round 5460204 warm phase) short-circuited true
          # on the first clause here because this dict had stripped the
          # prefix to 'local', re-running the whole source build on hosts
          # where the role's own facts.d file already reported the built
          # version.
          facts_dict[key == "ansible_local" ? "ansible_local" : key.lchop("ansible_")] = value
        end
        facts_dict
      end
    end

    # Ansible's `groups` magic variable - a dict of every inventory
    # group name to the list of host names it contains (`groups['all']`,
    # `groups['webservers']`, ...), the standard way a task broadcasts to
    # or loops over every host in a group without hardcoding names
    # (geerlingguy.kubernetes' own "Set the kubeadm join command
    # globally.": `delegate_to: "{{ item }}", loop: "{{ groups['all'] }}"`
    # to push the join command onto every node). Previously not populated
    # at all, so ANY `groups[...]` access resolved "undefined" - a single-
    # item loop whose one item literally was the string "undefined",
    # which a templated `delegate_to: "{{ item }}"` then tried to SSH to.
    #
    # `groups['all']` is synthesized from the full inventory (not merely
    # `@inventory.groups["all"]?`, which may not even exist as an
    # explicit group) - matches Ansible, where 'all' always means
    # every host regardless of how the inventory file grouped things.
    private def build_groups : Hash(String, JSON::Any)
      if (cache = @groups_cache) && @groups_cache_generation == @hv_generation
        return cache
      end

      result = Hash(String, JSON::Any).new
      if inventory = @inventory
        inventory.groups.each do |name, _group|
          # hosts_in_group, not group.hosts: a parent group's own hosts
          # hash is empty (its members live in its children), so
          # groups['prod'] came back as [] for every such group.
          result[name] = JSON::Any.new(inventory.hosts_in_group(name).map { |host| JSON::Any.new(host.name) })
        end
        # Ansible's groups['all'] ordering once a play has add_host'ed a
        # host: add_dynamic_host adds the new host DIRECTLY to the 'all'
        # group (inventory-parsed hosts live in 'ungrouped'), and the 'all'
        # group's own host enumeration (get_descendants include_self)
        # lists its direct members BEFORE the child groups' hosts - so the
        # magic var reads [added hosts in add order, then the inventory's
        # own hosts] (live-verified vs 2.19.11: two inventory hosts plus
        # two add_host calls read all=[zeta, alpha, zhost, ahost] while
        # ungrouped stayed [zhost, ahost, zeta, alpha]). bloxberg.coro_
        # sync_pacemaker's hosts.yml loops `query('inventory_hostnames',
        # 'all')` after add_host'ing the _authkey_dummy holder, so the
        # plain inventory order here printed the loop's skipping lines in
        # the opposite item order (issue #835). Hosts never added
        # dynamically keep the plain inventory order - the flag is false
        # across the board and the two partitions concatenate to the
        # original keys list.
        added_hosts = [] of String
        static_hosts = [] of String
        inventory.hosts.each_value do |host|
          if host.from_add_host?
            added_hosts << host.name
          else
            static_hosts << host.name
          end
        end
        result["all"] = JSON::Any.new(
          (added_hosts + static_hosts).map { |hostname| JSON::Any.new(hostname) }
        )
        # ungrouped - Ansible's own groups magic var always carries
        # it (every host not in any named group), and lookup('inventory_
        # hostnames', 'ungrouped') matches against it like any other
        # group. Previously missing, so groups['ungrouped'] rendered
        # "undefined".
        # One Set of grouped names, built once (issue #3299): the old
        # form recomputed `hosts_in_group(name)` (and its name list) for
        # every hostname x group pair - O(hosts x groups x group-size).
        grouped = Set(String).new
        inventory.groups.each_key do |name|
          next if name == "all" || name == "ungrouped"
          inventory.hosts_in_group(name).each { |member| grouped.add(member.name) }
        end
        result["ungrouped"] = JSON::Any.new(
          inventory.hosts.keys.reject { |hostname| grouped.includes?(hostname) }.map { |hostname| JSON::Any.new(hostname) }
        )
      else
        result["all"] = JSON::Any.new(@hosts.map { |other_host| JSON::Any.new(other_host.name) })
        result["ungrouped"] = JSON::Any.new(@hosts.map { |other_host| JSON::Any.new(other_host.name) })
      end
      @groups_cache = result
      @groups_cache_generation = @hv_generation
      result
    end

    # The directory of the file the task lives in - Ansible's
    # `dirname(task.get_path())`, the last entry of the search stack.
    # Role-file tasks have no source_file stamp (role_loader passes
    # none), so fall back to the including task file's directory and
    # then the role's own tasks/ directory - Ansible's task dir for a
    # role's main.yml tasks.
    private def needle_task_file_dir(task : Task) : String?
      if file = task.source_file
        return File.dirname(file)
      end
      if dir = task.include_file_dir
        return dir
      end
      if role = task.role_path
        return File.join(role, "tasks")
      end
      nil
    end

    # playbook_dir / inventory_dir / inventory_file - Ansible's path
    # magic vars. playbook_dir and a file/directory-backed inventory's two
    # paths are ABSOLUTE regardless of how they were spelled on the
    # command line (verified against ansible-core 2.19.4 with a relative
    # playbook and a relative inventory run from a third directory). A
    # `-i web1,web2,` host-list keeps its string verbatim as
    # inventory_file and has no inventory_dir (live-verified vs 2.21.6).
    # Roles use `playbook_dir` to reach files relative to the playbook
    # rather than the working directory; without it, `{{ playbook_dir }}`
    # failed outright here ("'playbook_dir' is undefined") under strict
    # module-arg templating.
    #
    # With no inventory, `inventory_dir`/`inventory_file` are left
    # UNDEFINED rather than set to empty strings - also verified against
    # Ansible - so a role's `inventory_file is defined` guard reads
    # the same here.
    #
    # Which values a host gets is PER HOST, not per run: real's
    # InventoryData.add_host writes inventory_file/inventory_dir onto the
    # host as ordinary vars when it is first added, from the source being
    # parsed at that moment (inventory/data.py, "set to 'first source' in
    # which host was encountered"). Two hosts from different `-i` sources
    # therefore report their own source (issue #2792). Host#inventory_source
    # carries that declaring source through the parse and merge; the
    # `-i` path is only the fallback for a host that has none (an
    # `add_host:` creation, a synthesized delegate, the ad-hoc CLI's
    # synthetic host). This engine's inventory loader still defaults to
    # `inventory.ini` instead of Ansible's implicit localhost when `-i`
    # is omitted, a separate pre-existing loader gap.
    private def apply_path_magic_vars(vars_context : Hash(String, JSON::Any), host : Host) : Nil
      vars_context["playbook_dir"] = JSON::Any.new(File.expand_path(@playbook_dir))

      # A value an inventory layer defines itself (a host_vars file
      # setting inventory_file, say) wins over the declaring source here
      # exactly as it wins in real, where add_host's value is an ordinary
      # var the later vars-plugin layers overwrite.
      file_set = vars_context.has_key?("inventory_file")
      dir_set = vars_context.has_key?("inventory_dir")

      if source = host.inventory_source
        vars_context["inventory_file"] = JSON::Any.new(source) unless file_set
        # ansible's basedir(): a directory source is its own dir, a file
        # source yields its parent, and a host-list string has no file to
        # derive one from - to_text(None) turns that into the literal
        # string "None" (live-verified vs 2.21.6).
        inventory_dir = if File.directory?(source)
                          source
                        elsif File.file?(source)
                          File.dirname(source)
                        else
                          "None"
                        end
        vars_context["inventory_dir"] = JSON::Any.new(inventory_dir) unless dir_set
        return
      end

      # No per-host source: fall back to the run's `-i` path. That
      # fallback is host-independent, so its stat/dir answers are
      # computed once per run (issue #3299) instead of re-statting -
      # and, for a directory inventory, re-listing - the path per host
      # per task.
      fallback = @inventory_path_magic ||= begin
        resolved = Hash(String, JSON::Any).new
        if path = @inventory_path
          absolute = File.expand_path(path)
          if File.directory?(absolute)
            resolved["inventory_dir"] = JSON::Any.new(absolute)
            sources = Dir.children(absolute).map { |child| File.join(absolute, child) }.select { |child| File.file?(child) }
            resolved["inventory_file"] = JSON::Any.new(sources.first) if sources.size == 1
          else
            resolved["inventory_dir"] = JSON::Any.new(File.dirname(absolute))
            resolved["inventory_file"] = JSON::Any.new(absolute)
          end
        end
        resolved
      end
      vars_context["inventory_dir"] = fallback["inventory_dir"] if fallback.has_key?("inventory_dir") && !dir_set
      vars_context["inventory_file"] = fallback["inventory_file"] if fallback.has_key?("inventory_file") && !file_set
    end

    # The run-option-backed magic variables shared by the task scope and a
    # hostvars entry (see #apply_host_magic_vars / #enrich_hostvars_entry).
    private def run_option_magic_vars : Hash(String, JSON::Any)
      run_tags = Krikri::RunOptions.run_tags
      {
        "ansible_version"           => ANSIBLE_VERSION_MAGIC_VAR,
        "ansible_check_mode"        => JSON::Any.new(@check_mode),
        "ansible_diff_mode"         => JSON::Any.new(@diff_mode),
        "ansible_verbosity"         => JSON::Any.new(@verbosity.to_i64),
        "ansible_inventory_sources" => JSON::Any.new(Krikri::RunOptions.inventory_sources.map { |source| JSON::Any.new(source) }),
        "ansible_run_tags"          => JSON::Any.new((run_tags.empty? ? ["all"] : run_tags).map { |tag| JSON::Any.new(tag) }),
        "ansible_skip_tags"         => JSON::Any.new(Krikri::RunOptions.skip_tags.map { |tag| JSON::Any.new(tag) }),
        "ansible_forks"             => JSON::Any.new((Krikri::RunOptions.forks || DEFAULT_FORKS).to_i64),
      }
    end

    # The magic variables of one task's variable scope for *host*: real's
    # VariableManager._get_magic_variables() plus the `environment` /
    # `vars` special cases get_vars() layers on top. One assembly because a
    # delegated task's ansible_delegated_vars is the SAME set built for
    # another host - real calls
    # get_vars(play, host=delegate, task, include_hostvars=True) there
    # (vars/manager.py get_delegated_vars_and_hostname) - so hand-listing a
    # subset of these keys diverged on every play-level magic var and the
    # play's vars (issue #2660).
    #
    # `connection_default` and `task_job_vars` are false only for that
    # delegate assembly, because real contributes neither from get_vars():
    # ansible_search_path is a TaskExecutor job var and
    # ansible_parent_role_names comes from role_include.py, both merged into
    # the ORIGIN's task vars after its delegate's set exists, and
    # ansible_connection's play/`smart` default is PlayContext.update_vars -
    # also later - so a delegate's set carries ansible_connection only where
    # a variable layer defines it.
    private def apply_host_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, connection_default : Bool = true, task_job_vars : Bool = true) : Nil
      # Magic variables belong in vars_context itself, not only in the
      # copy VarSubstitutor makes. Bare conditions - `when:`,
      # `until:`, `changed_when:`, `failed_when:`, and `assert:`'s
      # `that:` (which is evaluated inside the plugin, against the "vars"
      # this context is serialized into) - are evaluated directly against
      # vars_context and never saw them, so `when: inventory_hostname ==
      # "web1"` silently skipped every task while
      # `when: "{{ inventory_hostname }} == web1"` worked.
      #
      # Applied after facts (build_vars_context merges base_context_b_for -
      # included_vars + facts - immediately before calling this), with the
      # same precedence rules VarSubstitutor#add_magic_variables uses - see
      # there for why only inventory_hostname is unconditional. These 3 magic

      # keys stay uncached and are applied directly - see base_context_b_for's
      # own comment for why.
      apply_identity_magic_vars(vars_context, task, host, connection_default, task_job_vars)

      apply_run_option_magic_vars(vars_context, task, host, connection_default, task_job_vars)

      # The play `connection:` keyword and the smart->ssh default below are
      # PlayContext state, which a delegate's set predates - see this
      # method's own header for connection_default.
      return unless connection_default

      # ansible_connection - Ansible always resolves this magic var
      # (defaults "smart", which itself resolves to "ssh" for a remote
      # host, "local" for the controller) even when nothing sets it
      # explicitly (verified against ansible-playbook: `{{
      # ansible_connection }}` renders "ssh" on a bare inventory entry
      # with no ansible_connection= at all). Previously left entirely
      # undefined unless inventory/task explicitly set it, so a role's
      # own `when: ansible_connection not in [...]` (buluma.selinux's
      # block-level guard against running inside a container) hard-
      # failed with "'ansible_connection' is undefined" instead of
      # evaluating true, on every plain SSH host. `||=` so an explicit
      # inventory-set value (already merged into vars_context via
      # base_context_b_for above) or a prior magic-var write is never
      # clobbered; the task's own `connection:` keyword in
      # build_vars_context still overrides unconditionally since that's
      # this ONE task's own explicit override.
      #
      # DELEGATED: a delegated task's TaskExecutor seeds these same
      # connection magic vars from the DELEGATE's connection instead
      # (PlayContext.update_vars, still only-if-absent), so `when:
      # ansible_connection ...` on a delegate_to: localhost task sees
      # "local" where the origin host itself would ssh - guidugli.
      # firewall's import guard `when: ansible_connection | default(
      # 'ssh') in ['ssh','paramiko']` (issue #352) hence SKIPS its
      # wait_for/delegate_to: localhost prologue on every plain SSH
      # host, yet keeps running where the origin's inventory entry
      # explicitly carries ansible_connection=ssh (the explicit value
      # is already in the task vars, so update_vars fills nothing).
      # A templated delegate_to: is answered at the end of
      # build_vars_context instead (#apply_templated_delegate_vars), where
      # the name is finally knowable; the origin fallback here is
      # overwritten there.
      # play-level `connection:` keyword - Ansible's vars-vs-keyword rule
      # puts any ansible_connection var ABOVE the play keyword (live-
      # verified vs 2.19: an inventory ansible_connection=ssh entry keeps
      # ssh'ing - and gathering facts over ssh - under a play
      # `connection: local`), so it only fills where no var already did,
      # yet still beats the smart->ssh fallback below. The task-level
      # keyword keeps its unconditional override - a task's own
      # connection: is that ONE task's explicit choice either way.
      # delegate_to: tasks are skipped: their connection magic vars are
      # seeded from the DELEGATE's connection below/default, and a play
      # keyword must not preempt that resolution (a delegate never
      # inherits the origin's connection).
      if play_connection = @connection
        unless task.delegate_to
          vars_context["ansible_connection"] ||= JSON::Any.new(play_connection)
        end
      end
      vars_context["ansible_connection"] ||= JSON::Any.new(default_connection_for(task, host, vars_context))
    end

    # apply_host_magic_vars' run-option/hostvars/groups tiers (issue
    # 3295 leftover): extracted verbatim; order and fill-only shapes
    # retained relative to the identity tier before and the connection
    # tier after.
    private def apply_run_option_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, connection_default : Bool, task_job_vars : Bool) : Nil
      # `ansible_facts` - the same facts again, under their unprefixed
      # names, as one dict. Ansible exposes every fact both ways
      # (`ansible_os_family` *and* `ansible_facts.os_family`), and the
      # dict form is what modern roles use: dev-sec's os_hardening
      # references `ansible_facts.os_family` 16 times and never uses the
      # flat spelling, so without this every one of its conditions
      # silently evaluated false and the role skipped almost entirely.
      #
      # Derived from the same store rather than gathered separately, so
      # the two spellings can never disagree, and memoized per host
      # (facts_dict_for) rather than rebuilt on every single task - see
      # that method's own comment for the invalidation contract.
      #
      # Always present, even before any fact exists (gather_facts: false):
      # ansible pre-seeds an empty dict, so `ansible_facts is defined` is
      # true and `ansible_facts['os_family']` fails with "no attribute",
      # not "'ansible_facts' is undefined".
      # A play/role/inventory var named ansible_facts shadows the magic
      # dict in Ansible (variable precedence beats the gatherer's magic
      # value - live-verified vs 2.21.6: play vars ansible_facts with
      # gather_facts: true still leaves only the play's keys), so only
      # install the derived dict when the variable merge did not supply
      # one.
      unless vars_context.has_key?("ansible_facts")
        vars_context["ansible_facts"] = JSON::Any.new(facts_dict_for(host.name))
      end

      vars_context["hostvars"] = JSON::Any.new(build_hostvars)
      vars_context["groups"] = JSON::Any.new(build_groups)

      # ansible_play_hosts_all/ansible_play_hosts - Ansible magic vars: the
      # former is every host still active in the CURRENT play (not
      # inventory-wide like groups['all']), the latter the subset not yet
      # run in the current serial: batch (this engine models only the
      # no-serial: case, so both equal the play host list).
      play_host_names = @hosts.map { |hval| JSON::Any.new(hval.name) }
      vars_context["ansible_play_hosts_all"] = JSON::Any.new(play_host_names)
      vars_context["ansible_play_hosts"] = JSON::Any.new(play_host_names)
      # ansible_play_batch - the CURRENT serial: batch's host subset; same
      # as the play host list without serial: (issue #807).
      vars_context["ansible_play_batch"] = JSON::Any.new(play_host_names)
      # play_hosts - deprecated-but-supported alias for ansible_play_hosts
      # (removal slated for ansible-core 2.23).
      vars_context["play_hosts"] = JSON::Any.new(play_host_names)
      magic_vars = run_option_magic_vars
      vars_context["ansible_version"] = magic_vars["ansible_version"]
      # ansible_failed_hosts / ansible_module_compression - Ansible magic
      # vars that were simply never bound, so `| default('UNDEF')` rendered
      # UNDEF and lookup('varnames', ...) could not see them (issue #2864).
      # Real keeps ansible_failed_hosts as an empty list (live-verified vs
      # 2.21.6 both outside and inside a single-host block's rescue: this
      # engine does not track a rescue's failed-host list, and real showed
      # [] for the same play), and ansible_module_compression is the
      # constant PlayContext stores from DEFAULT_MODULE_COMPRESSION.
      #
      # Neither reaches a delegate's ansible_delegated_vars: real adds
      # failed_hosts at the TQM (strategy add_tqm_variables, a task-job var
      # merged after the delegate's set exists) and module_compression in
      # PlayContext.update_vars, so the flags that already keep
      # ansible_search_path and the connection defaults out of that set keep
      # these out too (the #2660 key list is pinned by its own case).
      vars_context["ansible_failed_hosts"] = JSON::Any.new([] of JSON::Any) if task_job_vars
      vars_context["ansible_module_compression"] = JSON::Any.new(MODULE_COMPRESSION_DEFAULT) if connection_default
      # ansible_check_mode - Ansible magic var (true under --check,
      # false on a real run), entirely unimplemented before.
      # ansible-role idioms reference it directly (`when: not ansible_
      # check_mode`, `changed_when: not ansible_check_mode` for a task
      # whose action can't run at all in check mode) - a bare dotted-
      # free lookup, same "undefined" gap class as ansible_version.
      # Found live benchmarking geerlingguy.apache-php-fpm (round 164):
      # `ansible.builtin.file`'s own module-arg handling (via the
      # apache role's "Remove default vhost" task) references it and
      # hard-failed ("'ansible_check_mode' is undefined") under 0.9.517's
      # strict module-arg templating.
      vars_context["ansible_check_mode"] = magic_vars["ansible_check_mode"]
      # ansible_diff_mode - Ansible magic var (true under --diff),
      # the same gap class as ansible_check_mode right above (bound
      # there but not here, so an idiom pairing the two in one
      # conditional half-worked). Found benchmarking
      # linux-system-roles.firewall round 970345: its "Show diffs" task
      # guards with `when: ansible_check_mode or ansible_diff_mode or
      # ...`, which hard-failed ("'ansible_diff_mode' is undefined")
      # where ansible-playbook just skips.
      vars_context["ansible_diff_mode"] = magic_vars["ansible_diff_mode"]
      vars_context["ansible_verbosity"] = magic_vars["ansible_verbosity"]
      vars_context["ansible_play_name"] = JSON::Any.new(Krikri::RunOptions.play_name)
      vars_context["ansible_inventory_sources"] = magic_vars["ansible_inventory_sources"]
      vars_context["ansible_run_tags"] = magic_vars["ansible_run_tags"]
      vars_context["ansible_skip_tags"] = magic_vars["ansible_skip_tags"]
      vars_context["ansible_forks"] = magic_vars["ansible_forks"]
      # environment - ansible-core 2.19.11 resolves the play/task
      # `environment:` keyword as an ordinary variable inside task
      # templating, defaulting to an empty list when nothing sets it
      # (live-verified: `debug: msg: "Command = {{ environment }} x"` on
      # a task with no environment: renders "Command = [] x"). Left
      # unbound, `{{ environment }}` hard-failed with "'environment' is
      # undefined". Every user layer already merged above (play vars,
      # vars_files, role/task vars, included_vars/facts) still wins via
      # the has_key? check; the block-tag renderer's os.environ mapping
      # (JinjaRenderer#render_measured!) is an explicit render scope,
      # which the engine consults BEFORE this resolver-backed value, so
      # the GROG.debug-variable idiom keeps seeing the controller's ENV.
      vars_context["environment"] = JSON::Any.new([] of JSON::Any) unless vars_context.has_key?("environment")
      apply_path_magic_vars(vars_context, host)
    end

    # apply_host_magic_vars' identity/role magic vars (issue #3295):
    # extracted verbatim - these assignments keep their exact order
    # and fill-only/precedence shapes relative to the facts/hostvars
    # tiers that follow in the caller.
    private def apply_identity_magic_vars(vars_context : Hash(String, JSON::Any), task : Task, host : Host, connection_default : Bool, task_job_vars : Bool) : Nil
      vars_context["inventory_hostname"] = JSON::Any.new(host.name)
      # inventory_hostname_short - everything before the first dot. Was
      # entirely missing, so `{{ inventory_hostname_short }}` raised.
      vars_context["inventory_hostname_short"] = JSON::Any.new(host.name.split('.').first)
      # group_names - the groups this host belongs to, parents included,
      # sorted. Was missing too (rendered empty).
      if inv = @inventory
        vars_context["group_names"] = JSON::Any.new(inv.groups_for(host.name).map { |name| JSON::Any.new(name) })
      end
      # ansible_host is inventory-derived (defaults to the inventory name);
      # ansible_hostname is a fact, undefined until real fact-gathering
      # populates it (facts land in this context via base_context_b_for) -
      # fabricating it made `ansible_hostname | default(...)` guards
      # silently wrong before facts were gathered.
      vars_context["ansible_host"] ||= JSON::Any.new(host.name)

      if role_name = task.role_name
        vars_context["ansible_role_name"] = JSON::Any.new(role_name)
        # role_name (unprefixed) is Ansible's own magic var - the
        # sibling role_path below has always been set unprefixed, this
        # one was only ever set under its ansible_ alias, so `{{
        # role_name }}` inside a role's own templates/tasks raised
        # "undefined" (akkerman.docker round 90029: `pin docker
        # version`'s template references it directly).
        vars_context["role_name"] = JSON::Any.new(role_name)
      end
      if task_job_vars && (parent_names = task.role_parent_names)
        # real defines this only for a role reached through include_role:
        # role_include.py's setdefault+insert seeds it. A role listed under
        # the play's own `roles:` has no such variable at all, so an empty
        # list there is one more extra line in a `debug: var: vars`
        # transcript (buluma.debug, issue #2290).
        unless parent_names.empty? && task.role_invocation_id.nil?
          vars_context["ansible_parent_role_names"] = JSON::Any.new(parent_names.map { |nval| JSON::Any.new(nval) })
        end
      end
      # ansible_play_role_names / role_names / ansible_role_names - the
      # play's own `roles:` (and import_role:) names. Real builds them from
      # the play's Role objects in _get_magic_variables, so a transcript of a
      # play that lists one role carries all three keys (issue #2290).
      play_roles = play_role_names
      vars_context["ansible_play_role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      vars_context["role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      vars_context["ansible_role_names"] = JSON::Any.new(play_roles.map { |rname| JSON::Any.new(rname) })
      if (role_name = task.role_name)
        vars_context["role_uuid"] = JSON::Any.new(role_uuid_for(role_name))
      end
      # ansible_playbook_python - real's sys.executable, i.e. the interpreter
      # its own ansible-playbook runs under (issue #2290).
      if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
        vars_context["ansible_playbook_python"] = JSON::Any.new(playbook_python)
      end
      if collection_name = task.ansible_collection_name
        vars_context["ansible_collection_name"] = JSON::Any.new(collection_name)
      elsif task.role_name
        # real defines the var (as null) for EVERY task inside a role that
        # does not come from a collection, and leaves it undefined outside
        # a role (live-verified vs ansible-core 2.21.6: `debug: var=` it
        # inside a plain role prints null, at play level it reports
        # "'ansible_collection_name' is undefined"). buluma.debug's
        # `debug: var=vars` (#2284) showed the null entry.
        vars_context["ansible_collection_name"] = JSON::Any.new(nil)
      end
      # ansible_dependent_role_names - an empty list for every task real
      # runs; it stays empty even through a plain include_role chain
      # (live-verified vs 2.21.6), so nothing here carries the ancestor
      # names that ansible_parent_role_names keeps.
      vars_context["ansible_dependent_role_names"] = JSON::Any.new([] of JSON::Any)
      # ansible_config_file - real defines it on every task, null when no
      # ansible.cfg was found (live-verified vs 2.21.6 at both play and
      # role scope). Same key buluma.debug's `debug: var=vars` printed.
      vars_context["ansible_config_file"] = ansible_config_file_magic_var
      if role_path = task.role_path
        vars_context["role_path"] = JSON::Any.new(role_path)
      end

      if task_job_vars
        # ansible_search_path - Ansible's own job var
        # (task_executor.py sets it to Task#get_search_path() plus the
        # loader basedir when not already present): the role dependency
        # chain, current role first, then the directory of the file the
        # task lives in. The template action plugin's controller-side src
        # lookup and its "Searched in:" list are built from this.
        search_path = Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task))
        basedir = File.expand_path(@playbook_dir)
        search_path << basedir unless search_path.includes?(basedir)
        vars_context["ansible_search_path"] = JSON::Any.new(search_path.map { |path| JSON::Any.new(path) })
      end
    end

    # The `vars` magic variable for one task/host scope - see the comment
    # below for its shape, and #apply_host_magic_vars for why the delegate's
    # set is built through the same code.
    private def apply_vars_snapshot(vars_context : Hash(String, JSON::Any), task : Task, host : Host) : Nil
      # Ansible's `vars` magic variable: a dict of every variable in
      # scope, most often used for a membership test rather than to read
      # a value - `prometheus.prometheus`'s own preflight does
      # `__common_parent_role_short_name ~ '_skip_install' not in vars`,
      # which is what surfaced its absence (round 198: crystal failed
      # that task with "'vars' is undefined" while ansible-playbook
      # completed all 33 tasks, blocking the whole collection).
      #
      # Built LAST so it sees every other magic var. Ansible exposes the
      # dict inside itself exactly one level deep: on ansible-core 2.21.6
      # both `'vars' in vars` and `vars['vars'] is defined` are true while
      # `vars['vars']['vars']` is undefined, and the nested snapshot holds
      # one key fewer than the outer dict (30 vs 31 in a single-role play).
      # That nested copy is a second rendering of the whole scope, which is
      # why buluma.debug's `debug: var=vars` diverged in #2284 as "bytes
      # differ (922629 B ansible, 414238 B krikri)": krikri printed roughly
      # half the transcript. (The note this replaced recorded ansible-core
      # 2.19.4 answering `'vars' not in vars`; 2.21.6, the version this repo
      # pins, nests it one level.)
      #
      # Cheap despite appearances: JSON::Any wraps a reference, so this
      # is a hash of N pointer copies, not a deep copy of the context.
      # The nested snapshot is its own dup rather than self_view itself:
      # pointing it at self_view would make the structure cyclic and the
      # renderer would never terminate, and vars_context is layered on
      # cached base contexts (see base_context_a/b), so an earlier task's
      # `vars` key is genuinely present here and reusing it would nest one
      # snapshot per task.
      self_view = Hash(String, JSON::Any).new(initial_capacity: vars_context.size + 1)
      vars_context.each do |key, value|
        next if key == "vars"
        self_view[key] = value
      end
      # The connection magic vars a keyword or a connection DEFAULT filled
      # (see SNAPSHOT_HIDDEN_TASK_VARS) stay in the task's own scope
      # - they are what `{{ ansible_connection }}` must keep answering -
      # but real's snapshot predates them, so they are left out of this
      # copy unless a variable layer defined that spelling itself.
      SNAPSHOT_HIDDEN_TASK_VARS.each do |key|
        next unless self_view.has_key?(key)
        self_view.delete(key) unless var_layer_defines?(task, host, key)
      end
      # real's hostvars magic lists ONLY inventory hosts: its implicit
      # localhost is resolved lazily, so `hostvars['localhost']` answers
      # while a dump of the dict shows no such entry. krikri's synthesized
      # entry is what those lookups need (issue #1005), so the snapshot -
      # the dump - carries the inventory-only view instead (issue #2290).
      if (hostvars_value = self_view["hostvars"]?)
        self_view["hostvars"] = inventory_hostvars_view(hostvars_value)
      end
      self_view["vars"] = JSON::Any.new(self_view.dup)
      vars_context["vars"] = JSON::Any.new(self_view)
    end

    # The dump-time view of the hostvars magic variable: inventory hosts only,
    # because real resolves its implicit localhost lazily - `hostvars
    # ['localhost']` answers while a dump of the dict shows no such entry when
    # the inventory defines no localhost. krikri synthesizes that entry (issue
    # 1005), so every dump - the `vars` snapshot (issue #2290) and a
    # delegated host's set (#delegated_vars_for) - shows the inventory-only
    # view instead; the live top-level context keeps the synthesized entry so
    # lookups keep working.
    private def inventory_hostvars_view(value : JSON::Any) : JSON::Any
      return value unless (hostvars_map = value.as_h?)
      return value if @inventory.try(&.hosts.has_key?("localhost"))
      view = hostvars_map.dup
      view.delete("localhost")
      JSON::Any.new(view)
    end

    # Ansible's `hostvars[<name>]` magic variable - a dict of every
    # host in the *whole inventory's* own vars (inventory-defined vars
    # like ansible_host, any facts already gathered for it, and any
    # vars it has registered so far), letting a task on one host look
    # up another's connection details or state
    # (`hostvars['node2'].ansible_host`) - the standard hand-written
    # task shape every real multi-node Ansible playbook uses for
    # cross-host orchestration (peer-probing a GlusterFS/etcd/Consul
    # cluster's other members, templating a load balancer config from
    # every backend's own facts, ...). Previously not populated at all,
    # so `hostvars[...]` always resolved "undefined" - found
    # benchmarking a real geerlingguy.glusterfs 3-node cluster: `gluster
    # peer probe {{ hostvars['node2'].ansible_host }}` ran as `gluster
    # peer probe undefined`, silently probing a bogus hostname instead
    # of the real peer's IP.
    #
    # Deliberately sourced from @inventory.hosts (the FULL inventory),
    # not @hosts (only this play's own `hosts:` pattern target list) -
    # real hostvars is available for any inventory host, including ones
    # a given play never targets itself (the glusterfs cluster playbook
    # above: only node1 runs the peer-probe play, but needs node2/
    # node3's hostvars too). Falls back to @hosts when there's no
    # inventory reference at all (the async-job replay path constructs
    # TaskExecutor without one) - covering only the current play's
    # hosts there is still strictly better than not populating hostvars
    # at all.
    #
    # Memoized in @hostvars_cache keyed by @hostvars_cache_generation
    # (invalidated via @hv_generation whenever facts/registered/set_fact
    # stores change), because Ansible's own hostvars reflects a
    # set_fact:/register: made by ANY host earlier in the same play.
    # Deliberately narrower than a full recursive #build_vars_context call
    # per other host (which would also need its own "hostvars" key
    # excluded to avoid infinite recursion) - inventory vars + facts +
    # registered vars + set_facts covers every real-world hostvars[...]
    # use seen so far.
    private def build_hostvars : Hash(String, JSON::Any)
      if (cache = @hostvars_cache) && @hostvars_cache_generation == @hv_generation
        return cache
      end

      result = Hash(String, JSON::Any).new
      all_hosts = @inventory.try(&.hosts.values) || @hosts
      all_hosts.each do |other_host|
        entry = Hash(String, JSON::Any).new
        other_host.vars.each do |key, value|
          # -c's default is not one of the host's own variables - real's
          # hostvars view is get_vars() for that host, which predates
          # PlayContext.update_vars() (issue #2290). See
          # Host#connection_from_cli.
          next if key == "ansible_connection" && other_host.connection_from_cli?
          entry[key] = value
        end
        @facts[other_host.name]?.try do |facts|
          facts.each do |key, value|
            # Same clean_facts -> strip_internal_keys rule as
            # base_context_a_for: a hostvars entry's top level is the
            # cleaned view, so `{{ hostvars[h]['_ansible_...'] }}` is
            # undefined in ansible even though the nested
            # `ansible_facts` dict carries the key (live-verified vs
            # ansible-core 2.21.6 for `_ansible_facts_gathered`).
            next if key.starts_with?("_ansible_")
            entry[key] = value
          end
        end
        @registered_vars[other_host.name]?.try(&.each { |key, value| entry[key] = value })
        # set_facts rank ABOVE both (Ansible's "set_facts / registered
        # vars" tier sits near the very top of the precedence ladder), so
        # they merge last. They also land in @facts via
        # merge_ansible_facts, but the run-scoped store's re-gather merges
        # rather than the entry staying hand-synced with @set_facts - a
        # host whose play-2 re-gather ran while a play-1 set_fact exists
        # must still show the set_fact value here (verified against
        # ansible-core 2.19.11).
        @set_facts[other_host.name]?.try(&.each { |key, value| entry[key] = value })
        # Extra vars are the top tier of every host's get_vars(), so they
        # land on every entry (issue #2680) - ranked below a delegating
        # host's own registered/set_fact same-name write is impossible
        # here because extra vars outrank that tier in real too.
        @extra_vars.each { |key, value| entry[key] = value }
        entry["inventory_hostname"] = JSON::Any.new(other_host.name)
        # Ansible's hostvars view carries the play magic variables on
        # EVERY host's entry (verified live against ansible-core 2.19.11:
        # an add_host-created host's entry holds inventory_hostname_short,
        # group_names, groups, playbook_dir, inventory_dir, inventory_file,
        # ansible_version, ansible_check_mode/diff_mode, ansible_forks,
        # ansible_play_name, ansible_inventory_sources, ansible_run_tags,
        # ansible_skip_tags, ansible_verbosity, ansible_play_hosts_all/
        # ansible_play_hosts/play_hosts/ansible_play_batch alongside its
        # own vars). This
        # engine's entries historically carried only inventory_hostname +
        # the host's own vars - reads through hostvars fell back to the
        # READING host's scope for everything else (HostvarsContext), so a
        # cross-host read of a PER-HOST magic var (group_names most
        # prominently) silently returned the reading host's value. The
        # add_host path diverged hardest (the new host's groups are
        # invisible to every other host's hostvars read) and was enriched
        # first; ordinary inventory hosts kept the fallback - but the
        # fallback only exists for the hand-rolled evaluators. The JINJA
        # template path turns each hostvars entry into a plain dict
        # (prepare_hostvars), so `hostvars[inventory_hostname].
        # group_names[0]` on an ordinary inventory host died with
        # "object of type 'dict' has no attribute 'group_names'"
        # (bilalcaliskan.redis's redis.conf.j2, round 5210000). Every
        # host's entry now carries the full play-magic set, exactly like
        # real's hostvars view.
        enrich_hostvars_entry(entry, other_host)
        # No synthesized ansible_host here: Ansible's hostvars magic
        # view carries ONLY actually-defined vars (inventory + facts +
        # registered), and `{{ ansible_host }}` falls back to the
        # inventory hostname through the CONNECTION-var path
        # (vars_context["ansible_host"] ||= host.name further down), not
        # through hostvars. Verified live against ansible-core 2.19.11:
        # a host whose inventory defines no ansible_host has NO
        # ansible_host key in hostvars[h] (and
        # `map('extract', hostvars, 'ansible_host')` hard-fails with
        # "object of type 'HostVarsVars' has no attribute 'ansible_host'"),
        # while `{{ ansible_host }}` on the current host still renders the
        # hostname. The synthesis used to feed exactly that extract shape
        # a fabricated value, letting a bad-inventory playbook
        # Ansible aborts on task 1 run on with hostname garbage in place
        # of the IP list.
        result[other_host.name] = JSON::Any.new(entry)
      end
      # ansible-core's InventoryManager ALWAYS synthesizes an implicit
      # "localhost" pseudo-host when no inventory defines one, and exposes it
      # via hostvars['localhost'] from ANY play - even one targeting entirely
      # different machines (verified live against ansible-core 2.19.11: the
      # implicit entry carries inventory_hostname/inventory_hostname_short,
      # group_names: [], ansible_host, ansible_connection: local, and no
      # inventory_file). round900712 gzm55.require_implicity_localhost asserts
      # exactly that absence from a play targeting a remote host and failed
      # here with "object of type 'dict' has no attribute 'localhost'" - this
      # is the hostvars-visibility slice of implicit localhost only, not the
      # inventory-loader-level gap noted above apply_path_magic_vars (the
      # loader still defaults to inventory.ini instead of implicit localhost
      # when -i is omitted). An explicitly inventory-defined localhost keeps
      # its real entry untouched, matching Ansible's explicit-over-
      # implicit precedence, and no facts are gathered for the implicit one -
      # nothing runs against it unless a task explicitly targets localhost.
      unless result.has_key?("localhost")
        implicit = Hash(String, JSON::Any).new
        implicit["inventory_hostname"] = JSON::Any.new("localhost")
        implicit["inventory_hostname_short"] = JSON::Any.new("localhost")
        implicit["group_names"] = JSON::Any.new(Array(JSON::Any).new)
        implicit["ansible_host"] = JSON::Any.new("localhost")
        implicit["ansible_connection"] = JSON::Any.new("local")
        implicit["ansible_config_file"] = ansible_config_file_magic_var
        if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
          implicit["ansible_playbook_python"] = JSON::Any.new(playbook_python)
        end
        # Real sets it as a host var on the implicit host, so it shows up
        # in hostvars too (inventory/data.py `_create_implicit_localhost`
        # does `set_variable("ansible_python_interpreter",
        # sys.executable)`) - issue #1005.
        ControllerPython.apply_implicit_localhost_interpreter(implicit)
        # The implicit entry is not one of the loop's inventory hosts, so it
        # missed the facts/registered/set_facts merge those entries get - but
        # `delegate_to: localhost` + `delegate_facts: true` (Ansible's
        # run_once stash idiom, issue #755) writes exactly those stores under
        # "localhost", and real Ansible serves them straight back through
        # hostvars['localhost'] (verified live vs 2.20.1). Same precedence
        # order as the inventory-host entries above: set_facts last.
        @facts["localhost"]?.try do |facts|
          facts.each do |key, value|
            next if key.starts_with?("_ansible_")
            implicit[key] = value
          end
        end
        @registered_vars["localhost"]?.try(&.each { |key, value| implicit[key] = value })
        @set_facts["localhost"]?.try(&.each { |key, value| implicit[key] = value })
        @extra_vars.each { |key, value| implicit[key] = value }
        result["localhost"] = JSON::Any.new(implicit)
      end
      @hostvars_cache = result
      @hostvars_cache_generation = @hv_generation
      result
    end

    # Adds the magic variables to a hostvars entry, mirroring what
    # build_vars_context lays on the CURRENT host (the same sources, so the
    # two can never disagree): the per-host ones from the entry host itself
    # (inventory_hostname_short, group_names) plus the play-INDEPENDENT ones
    # from this executor's state and RunOptions. ansible_facts only ever
    # appears when facts were actually gathered for the host, matching the
    # entry conventions above. ansible_config_file/ansible_playbook_python
    # ride along because real's hostvars entry is that host's own get_vars(),
    # whose magic vars carry them (buluma.debug's transcript had them in the
    # target's entry, issue #2290).
    #
    # The PLAY-scoped half of the magic set (ansible_play_name,
    # ansible_play_hosts_all/ansible_play_hosts/ansible_play_batch,
    # play_hosts, ansible_role_names, ansible_play_role_names,
    # ansible_dependent_role_names, role_names) is deliberately absent:
    # ansible-core 2.21.6's HostVars.raw_get() calls
    # get_vars(host=host, include_hostvars=False) with no play, so
    # _get_magic_variables never enters its `if play:` blocks -
    # buluma.debug's `debug: var: vars` printed real's hostvars entries
    # without any of them while krikri's carried five (issue #2290). They
    # are still in the running host's own scope (build_vars_context).
    private def enrich_hostvars_entry(entry : Hash(String, JSON::Any), host : Host) : Nil
      entry["inventory_hostname_short"] = JSON::Any.new(host.name.split('.').first)
      if inv = @inventory
        # Real's reconcile_inventory puts a host that belongs to no other
        # group in 'ungrouped', so its group_names reads ["ungrouped"] -
        # an add_host-created host included (live-verified vs 2.21.6,
        # issue #2630: a dynamically added host with no groups printed
        # group_names ["ungrouped"], the same as an inventory host).
        group_names = inv.groups_for(host.name)
        group_names = ["ungrouped"] if group_names.empty?
        entry["group_names"] = JSON::Any.new(group_names.map { |name| JSON::Any.new(name) })
      end
      entry["groups"] = JSON::Any.new(build_groups)
      # Ansible's entry carries the ansible_facts dict form too - an empty
      # dict when no facts were ever gathered for the host (live-verified
      # vs 2.19.11), the gathered dict otherwise.
      entry["ansible_facts"] = JSON::Any.new(@facts[host.name]? ? facts_dict_for(host.name) : Hash(String, JSON::Any).new)
      apply_path_magic_vars(entry, host)
      if host.from_add_host?
        # Real's InventoryData.add_host writes inventory_file/inventory_dir
        # as None when there is no current inventory source - which is
        # exactly the case for a host add_host created, so its hostvars
        # entry reads null for both however it was added (live-verified vs
        # 2.21.6, issue #2630). An inventory host that add_host merely
        # re-adds keeps the values its source gave it.
        entry["inventory_dir"] = JSON::Any.new(nil)
        entry["inventory_file"] = JSON::Any.new(nil)
      end
      magic_vars = run_option_magic_vars
      entry["ansible_version"] = magic_vars["ansible_version"]
      entry["ansible_config_file"] = ansible_config_file_magic_var
      if playbook_python = ControllerPython.ansible_python || ControllerPython.executable
        entry["ansible_playbook_python"] = JSON::Any.new(playbook_python)
      end
      entry["ansible_check_mode"] = magic_vars["ansible_check_mode"]
      entry["ansible_diff_mode"] = magic_vars["ansible_diff_mode"]
      entry["ansible_verbosity"] = magic_vars["ansible_verbosity"]
      entry["ansible_inventory_sources"] = magic_vars["ansible_inventory_sources"]
      entry["ansible_run_tags"] = magic_vars["ansible_run_tags"]
      entry["ansible_skip_tags"] = magic_vars["ansible_skip_tags"]
      entry["ansible_forks"] = magic_vars["ansible_forks"]
    end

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

    # Merge a task result's `ansible_facts` (if any) into the host's fact
    # store, the same generic mechanism gather_facts_for_all_hosts already
    # uses for the "facts" plugin's result - set_fact (and anything else
    # that returns ansible_facts) rides this without any special-casing.
    # `high_precedence` (true only for set_fact - see the @set_facts
    # ivar comment) additionally mirrors the write into @set_facts, the
    # subset build_vars_context applies at the very top of the ladder;
    # everything else in @facts is filled in at the low "host facts"
    # tier instead, below play vars - matching Ansible's own
    # precedence for the two cases instead of treating every
    # ansible_facts-returning module like set_fact.
    private def resolve_first_found(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Array(JSON::Any)?
      candidates = task.loop_kw.first_found
      return nil unless candidates

      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)

      # Every candidate renders BEFORE any is looked for on disk, so a
      # deprecated fact in a later candidate still prints its block when an
      # earlier candidate matches (issue #2002).
      rendered = candidates.compact_map do |raw|
        # SCALAR string form (`with_first_found: "{{ undefined_var }}"`)
        # templates strictly; LIST/dict form is lenient (undefined
        # references render empty and never match), matching first_found's
        # own term templating. Only a bare `{{ }}` span raises (see
        # VarSubstitutor#raise_if_strict_undefined).
        candidate = substitutor.substitute(raw, strict: task.loop_kw.first_found_string_form?).strip
        next if candidate.empty?
        # A leftover {{ }} means the fact it depends on is missing;
        # treating that as a filename would only produce a confusing
        # "no such file", so skip the candidate instead.
        next if candidate.includes?("{{")
        candidate
      end

      rendered.each do |candidate|
        if found = resolve_first_found_path(task, candidate, substitutor)
          return [JSON::Any.new(found)]
        end
      end

      # No candidate matched: `skip: true` returns [] so callers skip;
      # otherwise raise LoopLookupError (the with_<lookup>: keyword's own
      # lookup failure - bodyless [ERROR] block with Origin: <unknown>,
      # issue #12 - not the arg-finalization wrapper).
      raise LoopLookupError.new(
        "The lookup plugin 'first_found' failed: No file was found when using first_found."
      ) unless task.loop_kw.first_found_skip?
      [] of JSON::Any
    end

    # with_first_found: resolves relative paths context-aware: real
    # first_found picks its subdir from the task's action name (include_vars
    # -> vars/, others -> files/, then the role root and search-stack
    # entries; see #first_found_context_dirs). The role root is also searched
    # because roles bake the `vars/` prefix into candidates
    # (geerlingguy.mysql).
    private def resolve_first_found_path(task : Task, candidate : String, substitutor : VarSubstitutor) : String?
      # Ansible normpath/unfrackpaths the found path before it becomes the
      # loop item, so `{{ playbook_dir }}/vars/../vars/Debian.yml` is
      # reported (and handed to include_vars:) as `.../vars/Debian.yml`.
      return File.exists?(candidate) ? Path.new(candidate).normalize.to_s : nil if candidate.starts_with?("/")

      # An explicit paths: sub-key names the ONLY directories Ansible
      # searches; a relative entry anchors per task context (below), an
      # absolute one passes through. Each custom path is templated first
      # (`paths: ['{{ role_path }}/vars']` is common).
      if custom_paths = task.loop_kw.first_found_paths
        # A relative custom path anchors against first_found_context_dirs
        # plus the role root; include_tasks: keeps the
        # [including-file-dir, role-root] pair (real resolves its paths:
        # relative to tasks/ there, verified vs 2.19.x).
        including_file_dir = task.include_file_dir || task.role_path.try { |role_dir| File.join(role_dir, "tasks") }

        roots = custom_paths.flat_map do |path|
          rendered = substitutor.substitute(path).strip
          if rendered.starts_with?("/")
            [rendered]
          elsif task.include_tasks?
            [including_file_dir, task.role_path].compact.uniq!.map { |anchor| File.join(anchor, rendered) }
          else
            anchors = first_found_context_dirs(task)
            task.role_path.try { |role_dir| anchors << role_dir }
            anchors.uniq.map { |anchor| File.join(anchor, rendered) }
          end
        end
        return first_existing(roots, candidate)
      end

      roots = [] of String
      if task.include_tasks?
        task.include_file_dir.try { |dir| roots << dir }
        task.role_path.try { |role_dir| roots << File.join(role_dir, "tasks") }
      else
        first_found_context_dirs(task).each { |dir| roots << dir }
      end
      # vars//files//templates/ are NOT searched for an include_tasks:'
      # with_first_found: at all - include_tasks: consumes task-list YAML
      # only, and Ansible (verified live against ansible-core 2.19.x
      # with ccdc.ntp_configuration's "Set up NTP time synchronisation"
      # repro) skips straight past an "Debian.yml" candidate even when
      # vars/Debian.yml exists, resolving instead to tasks/Linux.yml.
      # Searching vars/ here matched the candidate against a vars MAPPING
      # and failed the task with "Included tasks file must be a YAML
      # list" - a vars file can never be a valid include target, so
      # including these subdirs for include_tasks: can only ever find a
      # file Ansible would never pick.
      task.role_path.try { |dir| roots << dir }
      roots << Dir.current

      first_existing(roots, candidate)
    end

    # The context-aware ROLE-relative directory order for with_first_found:
    # candidate resolution - used both by the no-paths: default stack above
    # and as the anchor stack for each relative custom paths: entry.
    #
    # include_vars: tasks search the role's vars/ first, then files/, then
    # tasks/: vars/-first is verified live twice (dochang.lsbrelease,
    # round 5410000, and mircomasa.filebeat round 812001 - both resolve the
    # vars/ copy when tasks/ holds the same basename; in the filebeat shape
    # the tasks/ copy is a task LIST, so picking it merged zero variables
    # and every later default that referenced one of them - fb_home:
    # '{{ default["fb_home"] }}' - failed with "'default[...]' is
    # undefined" even though the include_vars: task itself had reported
    # ok). The tasks/ fallback stays because so5.ssh_hostbased_auth and
    # so5.pbspro (both verified live against ansible-core 2.19.x)
    # include_vars: with_first_found: a "setup-<OS>.yml" idiom whose only
    # matching file lives under tasks/ (never vars/ or files/) - Ansible
    # resolved to tasks/setup-Debian.yml there.
    #
    # Every other context searches files/ first, then tasks/, then vars/
    # (the round-5410000 probe role: files/ won with all four subdirs
    # populated, tasks/ won over vars/ once files/ was removed).
    # templates/ keeps its historical slot between tasks/ and vars/. The
    # include_tasks: carve-out (no role subdirs at all - a vars file can
    # never be a valid include target) does NOT go through this helper.
    #
    # A role reached through another role's meta/main.yml dependencies (or
    # an include_role:) keeps searching its CALLING roles' directories,
    # nearest parent first, right after its own root and before its own
    # tasks/ dir: real's ansible_search_path for such a task is
    # [own role, parent, grandparent, own role/tasks, playbook] (probed
    # live against 2.21.6 with a 3-level dependency chain), and each entry
    # is probed with the same <entry>/<subdir>/<file> then <entry>/<file>
    # pair. sbaerlocher.qemu-guest-agent's arillso.repositories dependency
    # (issue #2068) is what surfaced this: its "add OS specific variables"
    # include_vars: + with_first_found: paths: ['vars'] had no RedHat.yml
    # in the dependency's own vars/, and real resolved the PARENT role's
    # vars/RedHat.yml while krikri fell through to vars/defaults.yml.
    private def first_found_context_dirs(task : Task) : Array(String)
      dirs = [] of String
      if task.include_vars?
        # vars/ > tasks/ ONLY - the delegate's own cascade probe (vars/
        # removed, candidate in both files/ and tasks/) watched real pick
        # tasks/: real's include_vars context never searches files/.
        task.role_vars_dir.try { |dir| dirs << dir }
      else
        task.role_files_dir.try { |dir| dirs << dir }
      end
      task.role_path.try { |role_dir| dirs << role_dir }
      parent_role_context_dirs(task).each { |dir| dirs << dir }
      task.include_file_dir.try { |dir| dirs << dir }
      task.role_path.try { |role_dir| dirs << File.join(role_dir, "tasks") }
      unless task.include_vars?
        task.role_templates_dir.try { |dir| dirs << dir }
        task.role_vars_dir.try { |dir| dirs << dir }
      end
      dirs.uniq
    end

    # The calling roles' own candidate directories, nearest parent first -
    # each contributing its context subdir (vars/ for an include_vars:,
    # files/ for every other action, the subdir real's first_found picks
    # from the task's action name) and its role root. Ancestors are
    # root-first in role_parent_paths, so they walk in reverse.
    private def parent_role_context_dirs(task : Task) : Array(String)
      parents = task.role_parent_paths
      return [] of String unless parents
      subdir = task.include_vars? ? "vars" : "files"
      dirs = [] of String
      parents.reverse_each do |parent|
        dirs << File.join(parent, subdir)
        dirs << parent
      end
      dirs
    end

    private def resolve_fileglob(task : Task, host : Host, vars_context : Hash(String, JSON::Any), shared : VarSubstitutor? = nil) : Array(JSON::Any)?
      patterns = task.loop_kw.fileglob
      return nil unless patterns

      substitutor = shared || VarSubstitutor.new(vars: vars_context, host_name: host.name)
      matches = [] of String

      patterns.each do |pattern|
        # strict: true - round174 matrix scenario 5a: `with_fileglob:
        # "{{ undefined_var }}"` must fail the task ("'undefined_var' is
        # undefined"), not silently glob nothing and skip. Only a BARE/
        # dotted `{{ }}` span raises (see VarSubstitutor#
        # raise_if_strict_undefined) - a literal pattern (no templating,
        # the common case) or a filter-chain pattern is unaffected.
        substituted = substitutor.substitute(pattern, strict: true)

        # `with_fileglob: "{{ some_list_var }}"` (a single templated
        # value that evaluates to a LIST of patterns, Ansible's own
        # idiom for e.g. cloudalchemy.prometheus's own
        # `prometheus_alert_rules_files: [prometheus/rules/*.rules]`) -
        # substitute has no notion of the underlying value being a real
        # array, so it rendered the whole thing as the JSON-array TEXT
        # (`["prometheus/rules/*.rules"]`, literal brackets and quotes
        # included) and handed that straight to Dir.glob as one pattern -
        # its own bracket syntax means "character class", so an
        # unbalanced/malformed one (as this always was) raised
        # Regex::Error ("unterminated character set") instead of
        # matching real files. A real single-file glob pattern never
        # starts with "[" this way (that would mean "match one char from
        # this set" as the pattern's very first token, not a realistic
        # glob), so parsing it back as JSON here is safe.
        if substituted.starts_with?('[')
          parsed = begin
            JSON.parse(substituted).as_a?
          rescue JSON::ParseException | ArgumentError
            nil
          end
          if parsed
            parsed.each { |item| matches.concat(fileglob_matches(task, item.to_s)) }
            next
          end
        end

        matches.concat(fileglob_matches(task, substituted))
      end

      # Ansible does not sort fileglob results - glob.glob() hands back
      # readdir order, which differs per filesystem (reverse-alphabetical
      # on tmpfs, hash order on ext4), so krikri must not sort either or
      # item order diverges from real ansible-playbook output.
      matches.map { |path| JSON::Any.new(path) }
    end

    # Ansible's fileglob lookup plugin (2.19.11), per term:
    # - a pattern carrying a directory part dwims that dirname through
    #   find_file_in_search_path(variables, 'files', dirname) - the first
    #   EXISTING candidate from the task's search stack in
    #   path_dwim_relative_stack's candidate order (NeedleLookup's, whose
    #   message list was live-verified against 2.19.11) - and globs the
    #   basename under that one dir. clouddrove.ansible_role_docker_nginx
    #   (round 5210000) is the shape this covers: `with_fileglob:
    #   ../templates/config/site.d/*.*` inside the role's tasks/ dir
    #   matched the role's own templates as `<tasks>/../templates/...`
    #   in real, while krikri left the pattern cwd-relative, globbed
    #   nothing and skipped every config-transfer task - so nginx ran
    #   without its config and the role's wait_for timed out at 305s
    #   where real had already failed the role on an undefined var.
    # - a bare pattern (no "/" in it) tries `<p>/files` then `<p>` for
    #   each search-stack path p, and the FIRST path whose glob yields an
    #   isfile match wins (the plugin breaks out of its found_paths loop
    #   on the first hit) - the role's files/ dir still wins what it has,
    #   but a role without one now falls through to the role root and
    #   the task file's own dir like real, not to the process cwd.
    # An absolute pattern keeps passing through untouched. Non-file glob
    # results are filtered (the plugin's os.path.isfile check).
    private def fileglob_matches(task : Task, pattern : String) : Array(String)
      if pattern.starts_with?('/')
        # find_file_in_search_path warns for a missing dirname even
        # when the term is absolute (criecm.openldap, #349).
        warn_fileglob_dir_missing(File.dirname(pattern)) unless Dir.exists?(File.dirname(pattern))
        return Dir.glob(pattern).select { |path| File.file?(path) }
      end

      term_file = File.basename(pattern)
      found_paths = [] of String
      dirname = File.dirname(pattern)
      if dirname != "."
        stack = Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task))
        basedir = if source_file = task.source_file
                    File.dirname(File.expand_path(source_file))
                  else
                    Dir.current
                  end
        candidates = Krikri::NeedleLookup.candidates(stack, basedir, "files", dirname)
        # find_file_in_search_path returns the first existing candidate,
        # or nil (with only a stderr warning) when none exists - the
        # loop then yields no items, exactly like real's `if dwimmed_path`
        # guard.
        if found = candidates.find { |candidate| Dir.exists?(candidate) }
          found_paths << found
        else
          warn_fileglob_dir_missing(dirname)
        end
      else
        Krikri::NeedleLookup.search_stack(task.role_path, task.role_parent_paths, needle_task_file_dir(task)).each do |path|
          found_paths << File.join(path, "files")
          found_paths << path
        end
      end

      found_paths.each do |dir|
        matches = Dir.glob(File.join(dir, term_file)).select { |path| File.file?(path) }
        return matches unless matches.empty?
      end
      [] of String
    end

    private def warn_fileglob_dir_missing(dirname : String) : Nil
      ResultDisplay.emit_display_warning(
        "Unable to find '#{dirname}' in expected paths (use -vvvvv to see paths)"
      )
    end

    # Resolve a bare `{{ var }}` / `{{ var.field }}` template against
    # *vars_context* directly, preserving the stored value's native type.
    # Returns nil when *template* is not exactly one bare reference (the
    # caller then evaluates it as an expression); raises
    # UndefinedVariableError when the name (or a dotted segment) is
    # absent. A stored value that is itself unrendered template text is
    # re-rendered (see the re-render below), except an `!unsafe`-tagged
    # or verbatim value, which stays literal.
    private def resolve_template_value(template : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      match = template.strip.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\s*\}\}\z/)
      return nil unless match

      parts = match[1].split(".")
      current = vars_context[parts[0]]?
      # ansible renders a loop source's own value through the templar, so a
      # bare `{{ play_hosts }}` source is a READ of the deprecated magic
      # variable and deprecates at the source element (live-verified vs
      # 2.21.6: `with_items: - "{{ play_hosts }}"` reports the list item's
      # scalar before the task's output). Every other templated value
      # reaches the variable resolver that emits this; this fast path reads
      # the vars hash itself.
      if current && parts[0] == "play_hosts"
        ResultDisplay.emit_play_hosts_deprecation(VarSubstitutor.play_hosts_read_origin)
      elsif current && VarSubstitutor.top_level_fact_name?(parts[0], vars_context)
        # Resolving this loop-source template IS ansible's template read of
        # the name, so a top-level fact named here warns at the loop source's
        # own token (the list element for `loop: ["{{ ansible_user_id }}"]`,
        # the keyword's value for `loop: "{{ ansible_interfaces }}"`) - the
        # read used to go straight to the variable context, printing nothing
        # (issue #1221).
        VarSubstitutor.emit_fact_deprecation(VarSubstitutor.fact_read_origin(parts[0]))
      end
      # A STORED value keeps the deprecation tag ansible put on the object a
      # fact read produced (`register:`'s echoed loop items - issue #2296,
      # diodonfrost.p10k's `loop: "{{ p10k_users_register.results }}"` - and
      # `set_fact:`'s stored value), and a loop source reading that value
      # renders it, so real warns - at the keyword's value token for `loop:`
      # and through the positionless lookup invocation for a
      # `with_<lookup>:` source, whose block loses that Origin (issue #2376:
      # galaxyproject.pulsar's `with_items: "{{ __pulsar_passwd_result
      # .results }}"`; issue #2451's pure_ftpd `with_dict: "{{ ... }}"`,
      # both live-verified vs 2.21.6). The shape is decided by the shared
      # emitter, see VarSubstitutor#emit_stored_tagged_value_read_deprecation.
      if current && (site = VarSubstitutor.current_loop_source_site)
        case site.key
        when "loop", "with_list"
          VarSubstitutor.emit_stored_tagged_value_read_deprecation(parts[0], vars_context, parts[1..])
        when .starts_with?("with_")
          VarSubstitutor.emit_stored_tagged_value_read_deprecation(parts[0], vars_context, parts[1..], lookup_invocation: true)
        end
      end
      parts[1..].each do |part|
        break unless current
        current = current.as_h?.try(&.[part]?)
      end

      # A stored value that is itself unrendered template text is
      # re-rendered structurally below, so a loop source naming it
      # resolves to the value's own result, not its literal text.
      if current && (raw = current.raw).is_a?(String) && (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
         !VarSubstitutor.unsafe_root?(vars_context, template) && !VarSubstitutor.verbatim_value?(vars_context, template, raw)
        # real tags every stored value with its DEFINING position and
        # templating that value is what reads the fact, so this re-render
        # of the referenced value's own text makes the fact read deprecate
        # at the value's declaration (azmodude.pycharm's
        # defaults/main.yml:4:31, issue #1391) - the loop keyword's element
        # names only the variable, which leaves the read unplaceable and
        # its block missing. Only a plain name is registered: a
        # dotted/indexed reference renders a nested LEAF, whose own
        # declaration this record cannot name (the same registration
        # issue #1219's loop-item render needed).
        ref = parts.size == 1 ? parts[0] : nil
        begin
          VarSubstitutor.push_preparing_var(VarSubstitutor.host_from_vars(vars_context), ref, raw, current) if ref
          current = retemplated_loop_source_value(raw, vars_context)
        ensure
          VarSubstitutor.pop_preparing_var if ref
        end
      end

      # ansible renders a dotted reference segment by segment, each step
      # templated when it is READ, so a reference into a var whose own value
      # is still-unrendered template text (`time_backend: "{{
      # time_backends[time_backend_name] }}"`, gwerlas.system's own
      # vars/main.yml) walked to nil above - and the re-render just above
      # only ever sees it for a plain single-name source. Read it the way
      # ansible does instead, as the loop keyword's own template expression,
      # rather than reporting it undefined: that false undefined made
      # resolve_loop_items_or_raise's when:-False leniency print one bare
      # `skipping:` where real iterates the item and prints its
      # `skipping: [host] => (item=...)` line (issue #2333). The flat path
      # above stays first - it preserves the source's NATIVE types.
      if current.nil?
        resolved = structured_loop_source_value(match[1], vars_context)
        current = resolved unless resolved.nil? || resolved.raw.nil?
      end

      # current can be `nil` two ways: the top-level var (parts[0]) is
      # missing from vars_context entirely, OR it IS present but a later
      # dotted segment (`some_dict.missing_key`) isn't. Both are
      # "undefined" for strictness purposes. An explicitly-set `null`
      # (`vars_context[parts[0]]?` returns a JSON::Any wrapping Nil) does
      # NOT hit this branch - see the list-type check in
      # resolve_loop_template (executor_loops.cr) for what Ansible does
      # with a defined-but-null loop source instead.
      raise Krikri.strict_undefined_error(match[1], vars_context) if current.nil?

      current
    end

    # The re-render of a loop source whose bare `{{ name }}` reference
    # resolved to *raw* - that value's OWN still-unrendered template text
    # (see #resolve_template_value).
    private def retemplated_loop_source_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      # ansible compiles the variable's value when the loop source reads
      # it, and a `{% do %}` tag there is a hard syntax error (issue #322).
      if (do_error = Krikri::TemplateDoTagScanner.do_tag_error(raw))
        raise VariableSubstitutor::TemplateSyntaxError.new(TemplateSyntaxErrorText.wrap(do_error))
      end
      # A raw value that's a PURE block-tag expression (`{%- if ... -%}
      # ruby {%- else -%} ruby2.0 {%- endif -%}`, no `{{` at all) needs
      # the full Jinja engine renderer, same as every other "{{ OR {% OR {#"
      # re-render check in this codebase (see retemplated_lookup_
      # value's identical branch) - the plain ExpressionEvaluator only
      # understands `{{ }}` expressions. Found via diodonfrost.
      # amazon_codedeploy's own `package_requirements: '{%- if ... -%}
      # ruby {%- else -%} ruby2.0 {%- endif -%}'` fed to `with_items:
      # "{{ package_requirements }}"` - the old `raw.includes?("{{")`
      # check was false (no literal "{{" anywhere in the block-tag
      # text), so this whole re-render branch was skipped and the RAW
      # unrendered block-tag string was returned as the loop source,
      # failing downstream with "The `loop` value must resolve to a
      # 'list', not 'str'" instead of the single-item list
      # Ansible produces from with_items:'s own scalar-wrapping.
      if raw.includes?("{%") || raw.includes?("{#")
        retemplated_loop_block_tag_value(raw, vars_context)
      else
        evaluate_bare_mustache_preserving_type(raw, vars_context) || retemplated_loop_single_span_value(raw, vars_context)
      end
    end

    # retemplated_loop_source_value's pure block-tag branch (issue
    # 3295 leftover): extracted verbatim; the renderer construction,
    # whole-template render and single-chunk typed-value scan are
    # unchanged, only relocated.
    private def retemplated_loop_block_tag_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any
      # Ansible's native templating types a rendered template by
      # RUNTIME output chunks, not by static AST: when the taken
      # branch contributes exactly ONE `{{ }}` expression chunk and
      # no text of its own, that chunk keeps its native type (a
      # `{% if %}{{ a_real_list }}{% else %}['dummy']{% endif %}`
      # over a present fact iterates as a list - HanXHX.debian_
      # bootstrap's warm phase); literal text - including the
      # `['dummy']` else-branch of that same template - finalizes
      # as a plain STRING however list-looking it reads (the cold
      # phase then hard-fails "The `loop` value must resolve to a
      # 'list', not 'str'."; live-verified vs 2.19.11, issue #379).
      # Re-parsing the rendered text unconditionally (the old
      # behavior) silently iterated the cold case.
      renderer = VariableSubstitutor::JinjaRenderer.new(vars_context)
      rendered = renderer.render(raw)
      value = VariableSubstitutor::Rerender.rendered_value(raw, rendered)
      raw.scan(/\{\{(.*?)\}\}/m) do |span_match|
        span = span_match[1].strip
        next if span.empty?
        # The span's alone-rendered display equals the whole
        # template's render iff that expression was the only output
        # chunk the taken path emitted (literal text or untrimmed
        # whitespace around it would make the two differ - exactly
        # ansible's multi-chunk finalization staying a string).
        next unless renderer.render("{{ #{span} }}") == rendered
        typed = begin
          VariableSubstitutor::JinjaRenderer.evaluate_structured(span, vars_context)
        rescue ex
          raise ex unless structured_evaluate_failure?(ex)
          nil
        end
        if typed
          value = typed
          break
        end
      end
      value
    end

    # retemplated_loop_source_value's non-block-tag fallback (issue
    # 3295 leftover): extracted verbatim; the bare-mustache probe has
    # already returned nil at the sole call site, so the strict
    # whole-span / mixed-text substitute below runs exactly as before.
    private def retemplated_loop_single_span_value(raw : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      inner = raw.strip
      if VariableSubstitutor::Rerender.whole_span_top_level?(inner)
        # Strict, like ansible's own loop-source templating: an undefined
        # name inside the expression (`[user_name] + extra_list`) fails the
        # task with "'user_name' is undefined" - the lenient evaluator
        # turned it into a None item and the task ran (issue #210).
        rendered = VarSubstitutor.new(vars: vars_context).substitute(raw.strip, strict: true)
        Krikri.parse_json_or_python_literal(rendered)
      else
        retemplated_loop_mixed_value(inner, vars_context)
      end
    end

    # retemplated_loop_source_value's mixed literal-plus-expression
    # branch (issue 3295 leftover): extracted verbatim; renders
    # through the full substitute path so literal text is kept. The
    # long rationale comment lives in the body below.
    private def retemplated_loop_mixed_value(inner : String, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      # MIXED literal-plus-expression text (`mixed: "a-{{
      # lookup('env', 'HOME') }}-b"`, relayed via
      # `with_items: "{{ mixed }}"`): stripping the outer braces
      # of such a value's FIRST and LAST span and evaluating the
      # leftovers as ONE expression turned "a-{{ x }}-b" into the
      # garbage fragment "a- x -b" (live-verified against
      # ansible-playbook 2.19.11, which iterates the RENDERED
      # string `a-/home/labros-b` as the single item - this
      # engine produced the literal "undefined" sentinel instead)
      # - a two-span value like "a-{{ x }}-b-{{ y }}" mangles the
      # same way even though a single {{ }} wrapper "protects" a
      # one-span value. Render through the full substitute path
      # (the same templating task params get) so literal text is
      # kept and every embedded span evaluates.
      rendered = VarSubstitutor.new(vars: vars_context).substitute(inner, strict: true)
      Krikri.parse_json_or_python_literal(rendered)
    end

    # Raised by `when_passes?` when evaluating a `when:` condition itself
    # raises (e.g. a filter on an empty sequence). Callers turn it into a
    # clean failed task/handler result; the no-result-pipeline fallback is
    # swallow_when_error.
    class WhenEvaluationError < Exception
      # Set when the failure came from a filter/test PLUGIN whose own error
      # summary carries a separate cause (Krikri::FilterPluginError /
      # TestPluginError's cause_text): ansible's event chain then renders
      # the plugin wrapper as the middle link and that cause as its own
      # record (live-verified vs 2.21.6).
      property cause_text : String?

      # The rendered "Origin:" stanza a failure chain's cause link points
      # at, when it is not a playbook source position: a
      # lookup('template') render that read an undefined variable reports
      # the template FILE itself (see TemplateRenderUndefinedError).
      property cause_origin : String?

      # The ordinal of the literal loop item whose own render raised (see
      # render_loop_items_strict_or_raise): ansible templates each list
      # element through its own Templar call, so its cause stanza points at
      # THAT element's value token, never at the loop keyword's first one
      # (igor_nikiforov.etcd, issue #2001).
      property failing_item_index : Int32?

      # The wording class of the failure detail, carried structurally so
      # deferred emitters (emit_deferred_loop_when_error_block) branch on
      # the kind instead of sniffing the rendered message. Other is the
      # classified catch-all (dispatch sites that know the failure is a
      # conditional failure but no special shape applies); nil only for
      # errors built for other consumers outside that dispatch.
      enum DetailKind
        NonBooleanResult
        UntrustedExpression
        UndefinedName
        Other
      end

      property detail_kind : DetailKind?

      # The undefined variable's name, when detail_kind is UndefinedName,
      # recovered at the classified raise site from the source exception
      # rather than by matching the rendered detail text.
      property undefined_name : String?

      def initialize(message : String? = nil, @cause_text : String? = nil, @detail_kind : DetailKind? = nil, @undefined_name : String? = nil)
        super(message)
      end

      # Classify a source exception into a DetailKind, mirroring
      # ConditionalEvaluator.conditional_failure_detail's wording classes:
      # ConditionalBooleanError -> NonBooleanResult, UntrustedExpressionError
      # -> UntrustedExpression, an undefined-name failure -> UndefinedName.
      # Everything else has no special block shape. Callers that classify
      # every failure still pass Other explicitly; this helper stays nil
      # for unrecognised classes so existing kind-nil callers are unchanged.
      def self.detail_kind_for(ex : Exception) : DetailKind?
        case ex
        when ConditionalEvaluator::ConditionalBooleanError
          DetailKind::NonBooleanResult
        when ConditionalEvaluator::UntrustedExpressionError
          DetailKind::UntrustedExpression
        when ConditionalEvaluator::UndefinedVariableError, Krikri::UndefinedVariableError
          DetailKind::UndefinedName
        end
      end

      # The undefined name a source exception reports, carried structurally
      # on the exception class (see blamed_name) instead of re-parsed from
      # the rendered message (#3471).
      def self.undefined_name_for(ex : Exception) : String?
        case ex
        when Krikri::UndefinedVariableError, ConditionalEvaluator::UndefinedVariableError
          ex.blamed_name
        end
      end
    end

    # A meta: task's `when:` that raised while being evaluated. Ansible's
    # STRATEGY evaluates those conditions itself (strategy/__init__.py's
    # _execute_meta -> task._resolve_conditional), outside the task
    # executor's conditional wrapper, so the exception is not a task
    # failure at all: it propagates as a plain AnsibleError and takes the
    # whole run down - the [ERROR] + Origin block on stderr and rc=1, with
    # no "Task failed." chain, no fatal: line, no PLAY RECAP, and no
    # rescue even under ignore_errors: true (live-verified vs
    # ansible-core 2.21.6, issue #1007).
    #
    # `render` is the finished `[ERROR]: ...` block, built at the raise
    # site where the task's source position lives; krikri-playbook prints
    # it and exits 1.
    class MetaWhenFatalError < Exception
      getter render : String

      def initialize(message : String?, @render : String)
        super(message)
      end
    end

    # A `loop:` source that IS defined but resolves to a non-list (a
    # null, a scalar string, a dict, ...). Unlike the UNDEFINED case
    # (whose verdict consults the task's own when:, see
    # resolve_loop_items_or_raise), real 2.19.11 fails the task at
    # task-keyword finalization - BEFORE any when: ever evaluates - so
    # no when: shields it (live-verified vs 2.19.11: `when: false` plus
    # a defined-null `loop: "{{ nullv }}"` prints the [ERROR] type-error
    # block + one failed task, where the same when: skips an undefined
    # source; round 5410000 badsectorlabs.ludus_vulhub). Carries no
    # "Task failed: " prefix of its own - real's registered fatal msg is
    # the bare wording ("The `loop` value must resolve to a 'list', not
    # 'NoneType'.") - and gets its own [ERROR] block (
    # emit_loop_source_error_block) whose Origin points at the loop
    # keyword's VALUE token plus a help-text tail line (see #help_text),
    # not at the task name like the conditional-evaluation chain.
    class LoopTypeError < WhenEvaluationError
      # The tail line real appends after the [ERROR] block's excerpt - the
      # raised AnsibleError subclass's own help_text. A subclass whose raise
      # carries different help text overrides this.
      def help_text : String
        "Provide a list of items/templates, or a template resolving to a list."
      end
    end

    # A loop source whose WHOLE template resolved to Ansible's `omit`
    # singleton - a role param or var written as `"{{ x | default(omit) }}"`
    # and then fed straight to `with_items:` (issue #2402,
    # orachide.springboot_service's dependency param `groups_to_create: "{{
    # sb_user_groups_definitions | default(omit) }}"`). Ansible strips omit
    # only during module-arg finalization, so everywhere else the value stays
    # the Omit singleton, and its task executor refuses that while resolving
    # the loop source: the same task-keyword finalization failure as
    # LoopTypeError (no when: shields it - live-verified vs 2.21.6: a
    # `when: false` beside the omit source still fails), the same Origin at
    # the loop keyword's value token, but with AnsibleValueOmittedError's own
    # help text instead of "Provide a list...".
    class LoopOmitError < LoopTypeError
      def help_text : String
        "Callers must be prepared to handle this value. This is most likely a bug in the code requesting templating."
      end
    end

    # A `delegate_to:` that renders to an empty string. Ansible raises this
    # from the task executor before any connection is attempted ("Empty
    # hostname produced from delegate_to"), so the task fails with
    # failed=1 rather than being sent to ssh as an unresolvable host.
    class EmptyDelegateError < WhenEvaluationError
    end

    # A `with_<lookup>:` source whose resolved TERM is of the wrong type
    # for the lookup (a `with_dict:` over a null/scalar). Real fails the
    # task with the lookup plugin's own type refusal ("The lookup plugin
    # 'dict' failed: ... expects a dictionary, got 'None' of type <class
    # 'NoneType'>)"), a BARE registered msg (no "Task failed:" prefix -
    # live-verified vs 2.19.11) and a bodyless [ERROR] block whose Origin
    # is `<unknown>` plus a fixed "invoke_lookup()" line - the
    # lookup-invocation site never carries source positions. See
    # emit_loop_source_error_block for the block.
    class LoopLookupError < WhenEvaluationError
      # true when the failing lookup ran INSIDE the loop source's own
      # template (`loop: "{{ query('first_found', ...) }}"`) - ansible-core
      # pins those errors' Origin at the loop keyword's VALUE token
      # (live-verified vs 2.19.11, issue #12). false keeps the with_<lookup>:
      # keyword machinery's bodyless shape - that invocation site carries
      # no source position, so real prints `Origin: <unknown>` plus the
      # bare `invoke_lookup()` frame line. See
      # emit_loop_source_error_block for both blocks.
      getter? origin_known : Bool
      # A failure ansible wraps around a non-Ansible exception prints as a
      # two-record block: the wrapper's own message as the body, then the
      # wrapped exception under `<<< caused by >>>`. sequence.py's tagged
      # -int TypeError is that shape (issue #2804); nil keeps the
      # single-record block every other lookup failure prints.
      getter body_message : String?
      getter cause_message : String?

      def initialize(message : String, @origin_known = false, @body_message : String? = nil, @cause_message : String? = nil)
        super(message)
      end
    end

    # Resolves a task's effective check_mode: a templated check_mode:
    # expression renders with real's strict bool conversion (issue #735),
    # falling back to the inherited/default value or @check_mode.
    private def resolve_task_check_mode(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      resolve_task_bool_mode(task, "check_mode", task.check_mode_kw.expr, task.check_mode_kw.value?, @check_mode, vars_context) do |vars|
        resolve_inherited_bool_mode(task, "check_mode", task.check_mode_kw.inherited_expr, task.check_mode_kw.inherited_value, @check_mode, vars)
      end
    end

    private def resolve_inherited_check_mode(task : Task, vars : Hash(String, JSON::Any)) : Bool
      resolve_inherited_bool_mode(task, "check_mode", task.check_mode_kw.inherited_expr, task.check_mode_kw.inherited_value, @check_mode, vars)
    end

    # The deferred-evaluation shape check_mode:/diff: share: a templated
    # keyword resolves against live vars, a rendered omit resets to the
    # inherited value, and a strict boolean() conversion decides (issue
    # 735). A render failure or unconvertible value degrades to the CLI
    # flag.
    private def resolve_task_bool_mode(task : Task, keyword : String, expr : String?, literal : Bool?,
                                       default : Bool, vars_context : Hash(String, JSON::Any)?,
                                       &inherited : Hash(String, JSON::Any) -> Bool) : Bool
      if expr && (vars = vars_context)
        rendered = begin
          render_keyword_template(task, keyword, expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          return default
        end
        return inherited.call(vars) if rendered == Krikri::OMIT_SENTINEL
        decided = ansible_become_string_boolean(rendered)
        return decided unless decided.nil?
        return default
      end

      literal.nil? ? default : literal
    end

    # A templated check_mode:/diff: that resolved to omit resets to its
    # inherited value/default (Base.post_validate_attribute's
    # AnsibleValueOmittedError path, issue #3292).
    private def resolve_inherited_bool_mode(task : Task, keyword : String, expr : String?, literal : Bool?,
                                            default : Bool, vars : Hash(String, JSON::Any)) : Bool
      if expr
        rendered = begin
          render_keyword_template(task, keyword, expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
        if rendered && rendered != Krikri::OMIT_SENTINEL
          decided = ansible_become_string_boolean(rendered)
          return decided unless decided.nil?
        end
      end
      literal.nil? ? default : literal
    end

    # Runtime resolution of a task's effective diff mode, the same
    # deferred-evaluation shape resolve_task_check_mode uses: a templated
    # `diff:` keyword (`diff: "{{ haproxy_show_template_diffs }}"`,
    # martin-micimo.haproxy) re-renders against live vars instead of
    # falling back to the CLI --diff flag, which the parse-time nil
    # otherwise kept - and ansible prints the task's diff block with the
    # flag off. A render that fails falls back to the CLI flag, the same
    # neutral degradation resolve_task_check_mode applies.
    #
    # A render resolving to omit resets to the inherited value/default
    # exactly like check_mode: ansible's Base.post_validate_attribute
    # catches AnsibleValueOmittedError and calls set_to_context, which
    # walks the parent chain (block/play) for diff just as it does for
    # check_mode (live-verified vs 2.21.6, issue #3292).
    private def resolve_task_diff_mode(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      resolve_task_bool_mode(task, "diff", task.diff_mode_kw.expr, task.diff_mode_kw.value?, @diff_mode, vars_context) do |vars|
        resolve_inherited_diff_mode(task, vars)
      end
    end

    # Real's Base.post_validate_attribute resets a diff: attribute whose
    # template resolved to omit back to its inherited/default value, the
    # same path resolve_inherited_check_mode mirrors.
    private def resolve_inherited_diff_mode(task : Task, vars : Hash(String, JSON::Any)) : Bool
      resolve_inherited_bool_mode(task, "diff", task.diff_mode_kw.inherited_expr, task.diff_mode_kw.inherited_value, @diff_mode, vars)
    end

    # Issue #735: ansible post-validates the diff:/check_mode: keywords
    # with the same strict boolean() every bool keyword goes through, so
    # a task whose keyword value is not a boolean - a literal
    # (`diff: banana`, `diff: 2`, recorded at parse time in
    # Task#diff_mode_invalid/Task#check_mode_invalid) or a template that
    # RENDERS to a non-bool (`diff: "{{ x }}"` with x=banana) - fails the
    # task with its own "Error processing keyword 'diff'" conversion
    # error instead of running. nil when both keywords are valid; a
    # template whose render itself fails keeps the lenient CLI-flag
    # fallback the deferred resolvers above apply, rather than turning an
    # evaluator limitation into a conversion error real reports
    # differently.
    private def pre_environment_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      # A task with several unconvertible keywords reports the FIRST one
      # real validates: check_mode:/diff: run in PlayContext.post_validate
      # (check_mode before diff - its fattribute order), ahead of the
      # task's own post_validate, where run_once: sits before both
      # (live-verified vs 2.21.6: `check_mode: banana` plus
      # `run_once: kpg-maybe` reports check_mode, and `check_mode` beats
      # `diff` for literal and templated values alike, issue #1467).
      #
      # no_log: is the first Base attribute with a populated PlayContext
      # value (`update_result_no_log` also masks and warns for it), so an
      # unconvertible literal there beats check_mode/diff/become/port and
      # every Task attribute (live-verified vs 2.21.6, issue #2922).
      inherited = task.inherited_invalid
      if raw = task.no_log_invalid || inherited["no_log"]?.try(&.value)
        return NoLogKeywordError.new(raw)
      end
      if raw = task.check_mode_kw.invalid || inherited["check_mode"]?.try(&.value)
        return KeywordBooleanError.new("check_mode", raw)
      end
      if raw = task.diff_mode_kw.invalid || inherited["diff"]?.try(&.value)
        return KeywordBooleanError.new("diff", raw)
      end
      # Templated check_mode:/diff: failures are PlayContext post-validation
      # too, so they keep that slot ahead of the Task attributes below.
      if (expr = task.check_mode_kw.expr) && (error = templated_bool_keyword_error(task, "check_mode", expr, vars_context))
        return error
      end
      if (expr = task.diff_mode_kw.expr) && (error = templated_bool_keyword_error(task, "diff", expr, vars_context))
        return error
      end
      # become: is post-validated on the PlayContext, which real finalizes
      # before the task's own post_validate: it therefore loses to
      # check_mode:/diff: but beats run_once:/any_errors_fatal:
      # (live-verified vs 2.21.6). Whether the task wrote the value or
      # inherited it from the play, an enclosing block or an import line
      # (issue #1497), an unconvertible one fails the task it reaches.
      if raw = task.become_kw.invalid
        return KeywordBooleanError.new("become", raw)
      end
      # port: is a Base FieldAttribute, so the task's own post_validate
      # converts it after PlayContext's become: and before run_once:/
      # any_errors_fatal: (live-verified vs 2.21.6: port loses to
      # check_mode/diff/become, beats run_once/any_errors_fatal). The
      # value can come from the task, an enclosing block or the play.
      # The ansible_port/ansible_timeout VARIABLES land in the same
      # PlayContext attributes, so they are validated in the same slot -
      # before the port: keyword the variables then override (issue
      # 2877).
      if error = connection_play_context_invalid_error(task, host, vars_context)
        return error
      end
      if error = port_keyword_invalid_error(task, host, vars_context)
        return error
      end
      nil
    end

    # Task keywords real post-validates AFTER environment: - Task's
    # fattributes put environment ahead of no_log, run_once, ignore_errors,
    # ignore_unreachable, check_mode, diff, any_errors_fatal, throttle,
    # timeout and debugger. The PlayContext/early probes stay in
    # pre_environment_keyword_invalid_error so the executor validates
    # environment: between the two, matching ansible's precedence
    # (live-verified vs 2.21.6: an undefined environment beats an undefined
    # ignore_errors:/timeout:/run_once: and an undefined module arg).
    private def post_environment_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      inherited = task.inherited_invalid
      # The rest ride Task's OWN fattributes, which post_validate walks in
      # declaration order after the PlayContext ones above: run_once,
      # ignore_errors, any_errors_fatal, throttle, timeout, debugger
      # (issue #2922).
      # run_once: is post-validated the same way, whether the task wrote
      # the value or inherited it from the play (issue #1444).
      if raw = task.run_once_invalid || inherited["run_once"]?.try(&.value)
        return KeywordBooleanError.new("run_once", raw)
      end
      if raw = task.ignore_errors_kw.invalid || inherited["ignore_errors"]?.try(&.value)
        return KeywordBoolReprError.new("ignore_errors", raw)
      end
      if raw = inherited["ignore_unreachable"]?.try(&.value)
        return KeywordBoolReprError.new("ignore_unreachable", raw)
      end
      # any_errors_fatal: too - play-level values reach every task AND
      # handler, and each one fails as it runs (issue #1465). It sits after
      # run_once: in real's fattribute order (live-verified vs 2.21.6:
      # `any_errors_fatal: kpg-maybe` beside an inherited invalid
      # `run_once:` reports run_once).
      if raw = task.any_errors_fatal_invalid || inherited["any_errors_fatal"]?.try(&.value)
        return KeywordBooleanError.new("any_errors_fatal", raw)
      end
      # timeout: is an int() conversion (issue #2922) and debugger: a
      # fixed choice list (its innermost chain link points at the task,
      # not the value - see KeywordChoicesError).
      if raw = task.timeout_kw.invalid
        return KeywordIntReprError.new("timeout", raw)
      end
      if raw = task.debugger_invalid || inherited["debugger"]?.try(&.value)
        return KeywordChoicesError.new("debugger", raw, PlaybookParser::DEBUGGER_CHOICES_TEXT)
      end
      # Everything above rides PlayContext/Task post_validate, which real
      # runs before it loads the connection and become plugins. These two
      # settings are only read when those plugins load, so they lose to
      # every keyword conversion and to a connection plugin that does not
      # resolve at all (issues #2877, #2878).
      connection_plugin_option_invalid_error(task, host, vars_context)
    end

    # The pre/post pair above for callers whose task has no environment:
    # keyword (a synthetic validate_argument_spec task).
    private def boolean_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      if error = pre_environment_keyword_invalid_error(task, host, vars_context)
        return error
      end
      post_environment_keyword_invalid_error(task, host, vars_context)
    end

    # The ansible_port/ansible_ssh_port and ansible_timeout/ansible_ssh_timeout
    # MAGIC variables land in PlayContext's `port`/`timeout` attributes
    # (MAGIC_VARIABLE_MAPPING: the legacy spelling is the first entry the walk
    # tries, so it wins when both are set), and post_validate converts them
    # to int through Base._get_validated_value - BEFORE the module runs and
    # whatever the connection type is, `connection: local` included
    # (live-verified vs 2.21.6, issue #2877). The conversion message and the
    # chain's two lower links point at the variable's own definition site,
    # which ConnectionKeywordError already renders as real's two-link chain
    # (the same shape issue #1419's password gate uses).
    private def connection_play_context_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      {"port"    => {"ansible_ssh_port", "ansible_port"},
       "timeout" => {"ansible_ssh_timeout", "ansible_timeout"}}.each do |keyword, names|
        key = names.find { |name| vars_context.has_key?(name) }
        next unless key
        next if vars_context[key].raw.nil?
        # A template this engine could not render stays literal here; real
        # would report the render failure itself, so never turn it into a
        # conversion error it does not print.
        next if templated_setting?(vars_context[key])
        _number, invalid = PortKeyword.from_json(vars_context[key])
        next unless invalid
        # The winning key may be the alias #synthesize_legacy_ssh_aliases
        # filled from the canonical one; real reports the ORIGINAL variable's
        # definition site (its tagged origin survives the alias fill), so
        # fall back to the synonym carrying the same value.
        origin_key = names.find do |name|
          vars_context[name]? == vars_context[key] && !var_origin_for(task, host, name).nil?
        end || key
        return ConnectionKeywordError.new(keyword,
          "The value #{invalid} could not be converted to 'int'.",
          var_origin_error_context(var_origin_for(task, host, origin_key)))
      end
      nil
    end

    # The ssh plugin's transfer_method `choices` check and the become
    # plugin loader's own lookup. Both run only when the respective plugin
    # loads: the ssh one after the connection resolved (a name that resolves
    # nowhere fails first, and a local/SSM connection never reads it), the
    # become one only when become is enabled (live-verified vs 2.21.6,
    # issue #2877).
    private def connection_plugin_option_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : UndefinedVariableError?
      conn_type = vars_context["ansible_connection"]?.try(&.as_s?)
      playbook_dir = PluginManager.playbook_dir_from(vars_context)
      if conn_type && (PluginManager.connection_plugin_not_found?(conn_type, playbook_dir) ||
         PluginManager.connection_plugin_unsupported?(conn_type, playbook_dir))
        return nil
      end
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      if ansible_become_enabled?(task, vars_context, substitutor)
        if (method = become_method_setting(task, vars_context, substitutor)) &&
           !valid_become_method?(method)
          return ConnectionPluginOptionError.new(
            "Invalid become method specified, could not find matching plugin: '#{method}'. " \
            "Use `ansible-doc -t become -l` to list available plugins.")
        end
      end
      transport = conn_type ? ConnectionTypes.transport(conn_type, playbook_dir) : (PluginManager.local_connection?(host, vars_context) ? "local" : "ssh")
      if transport == "ssh" && (raw = vars_context["ansible_ssh_transfer_method"]?)
        if (method = raw.as_s?) && !templated_setting?(raw) && !SSH_TRANSFER_METHODS.includes?(method)
          return ConnectionPluginOptionError.new(
            "Invalid value '#{method}' for config 'ssh_transfer_method' for 'ssh' connection plugin.",
            "Valid values are: #{SSH_TRANSFER_METHODS.join(", ")}")
        end
      end
      nil
    end

    # ssh.py's transfer_method choices, in the plugin option's own order -
    # the help_text real appends under the caused-by segment.
    SSH_TRANSFER_METHODS = %w[sftp scp piped smart]

    # ansible-core 2.21's ansible.builtin become plugins. A dotted name is
    # taken as a collection plugin: this engine has no become-plugin loader
    # to prove the collection exists, so refusing one could fail a task real
    # runs (a missing collection is its own error path).
    BECOME_METHOD_NAMES = %w[sudo su runas doas dzdo ksu machinectl pfexec pmrun sesu]

    private def valid_become_method?(method : String) : Bool
      method.includes?('.') || BECOME_METHOD_NAMES.includes?(method)
    end

    # TaskExecutor._set_become_plugin's gate: the ansible_become VARIABLE
    # when it is set, otherwise the task's (play/block-inherited) become:
    # keyword. A templated become: that cannot render here is not this
    # check's failure - its own keyword gate reports it.
    private def ansible_become_enabled?(task : Task, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      if raw = vars_context["ansible_become"]?
        decided = ansible_become_var_boolean(raw, substitutor)
        return decided unless decided.nil?
      end
      task.become_kw.value?
    end

    # One predicate for "does this text carry Jinja delimiters": a value a
    # render loop could leave raw because it could not render. Every
    # keyword/setting gate below shares it so `{#`-only values are
    # templates everywhere instead of literals in some paths.
    private def template_marker?(text : String) : Bool
      text.includes?("{{") || text.includes?("{%") || text.includes?("{#")
    end

    # A setting still carrying template markers could not be rendered here
    # (the render loop leaves a failing template raw): real reports that
    # render failure, so a value this engine cannot read must not be
    # validated as if it were a literal.
    private def templated_setting?(value : JSON::Any) : Bool
      text = value.as_s?
      !text.nil? && template_marker?(text)
    end

    # Loop bindings change per iteration without bumping @hv_generation
    # (no fact/register write need occur), so fold the bound values into
    # the keyword memo key: a keyword that reads `item` re-renders per
    # distinct item instead of reusing an entry rendered for another item.
    private def keyword_loop_fingerprint(task : Task, vars_context : Hash(String, JSON::Any)) : String
      loop_name = vars_context["ansible_loop_var"]?.try(&.as_s?) || task.loop_kw.var || "item"
      parts = [
        "#{loop_name}=#{vars_context[loop_name]?.try(&.to_json) || "-"}",
        "ansible_loop=#{vars_context["ansible_loop"]?.try(&.to_json) || "-"}",
      ]
      if index_name = vars_context["ansible_index_var"]?.try(&.as_s?) || task.index_var
        parts << "#{index_name}=#{vars_context[index_name]?.try(&.to_json) || "-"}"
      end
      parts.join('|')
    end

    # The one keyword-template renderer every deferred keyword resolver
    # below goes through. Renders strictly once per (task, keyword,
    # expression, host vars generation, host, loop binding) and memoizes
    # the outcome, so the several consumers of one keyword in a task -
    # lenient resolver, strict undefined probe, warning path, inherited
    # fallback - no longer run a side-effecting template again and again.
    # The key deliberately uses @hv_generation rather than the vars
    # hash's object_id: build_vars_context fabricates a fresh hash per
    # call, so an object_id key misses exactly where duplicate renders
    # happen (the handler display's fresh context after execution's own).
    # Strict rendering is the superset: on success it produces the
    # lenient path's same text, and an UndefinedVariableError maps back
    # to lenient substitute()'s "undefined" sentinel through
    # #lenient_value.
    private def render_keyword_template(task : Task, keyword : String, expr : String,
                                        vars_context : Hash(String, JSON::Any),
                                        site : Bool = true,
                                        origin_override : {String, Int32, Int32}? = nil,
                                        alias_free : Bool = false,
                                        host : Host? = nil,
                                        substitutor : VarSubstitutor? = nil) : KeywordRenderResult
      host_name = substitutor.try(&.host_name) || host.try(&.name) ||
                  vars_context["inventory_hostname"]?.try(&.as_s?)
      key = KeywordRenderKey.new(task, keyword, expr, @hv_generation.to_u64,
        host_name, alias_free, site, origin_override,
        keyword_loop_fingerprint(task, vars_context))
      if cached = @keyword_render_cache[key]?
        return cached.result
      end
      sub = if alias_free && (h = host)
              become_keyword_substitutor(task, h, vars_context,
                substitutor || VarSubstitutor.new(vars: vars_context, host_name: h.name))
            elsif provided = substitutor
              provided
            else
              VarSubstitutor.new(vars: vars_context)
            end
      result = begin
        rendered = if site
                     with_keyword_template_site(task, keyword, expr, origin_override) do
                       sub.substitute(expr, strict: true)
                     end
                   else
                     sub.substitute(expr, strict: true)
                   end
        KeywordRenderResult.new(rendered: rendered)
      rescue ex
        KeywordRenderResult.new(error: ex)
      end
      @keyword_render_cache.clear if @keyword_render_cache.size >= 256
      @keyword_render_cache[key] = KeywordRenderEntry.new(result, vars_context)
      result
    end

    # The method _set_become_plugin would load: the ansible_become_method
    # variable first, then the become_method: keyword. A templated value is
    # left to the keyword-templating gate (see templated_setting?).
    private def become_method_setting(task : Task, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      if raw = vars_context["ansible_become_method"]?
        return nil if templated_setting?(raw)
        return ansible_become_var_string(raw, substitutor)
      end
      if written = task.become_kw.method
        return nil if template_marker?(written)
        return substitutor.substitute(written)
      end
      nil
    end

    # The task's effective `port:` as an integer, rendered per host/loop
    # item when the value is templated. nil when unset, when the template
    # cannot be evaluated (the post-validation error path decides), or
    # when ansible's int conversion refuses it (that same path fails the
    # task before dispatch).
    private def keyword_port_value(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : Int32?
      resolve_keyword_port(task, host, vars_context)[:number]
    end

    # Real's port post-validation: the inherited FieldAttribute value is
    # templated, then Base._get_validated_value's int conversion runs. A
    # value it refuses fails the task with its Python repr; an undefined
    # reference in the template is the usual keyword-templating failure.
    private def port_keyword_invalid_error(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      resolved = resolve_keyword_port(task, host, vars_context)
      return resolved[:error] if resolved[:error]
      if invalid = resolved[:invalid]
        return KeywordIntReprError.new("port", invalid)
      end
      nil
    end

    private def resolve_keyword_port(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : NamedTuple(number: Int32?, invalid: String?, error: TaskKeywordError?)
      # A literal the parser already refused (the value real's int
      # conversion rejects, with its repr).
      if raw = task.port_kw.invalid
        return {number: nil, invalid: raw, error: nil}
      end
      if number = task.port_kw.value
        return {number: number, invalid: nil, error: nil}
      end
      return {number: nil, invalid: nil, error: nil} unless expr = task.port_kw.expr
      outcome = render_keyword_port_expr(task, host, expr, vars_context)
      if failure = outcome.error
        return {number: nil, invalid: nil, error: TaskKeywordError.new("port", failure.message, blamed_name: failure.blamed_name)} if failure.is_a?(UndefinedVariableError)
        raise failure unless render_failure?(failure)
        # An evaluator gap (unknown filter, syntax) degrades to "unset"
        # rather than inventing a conversion error real words differently.
        return {number: nil, invalid: nil, error: nil}
      end
      typed = outcome.typed
      return resolve_inherited_keyword_port(task, host, vars_context) if typed.try(&.as_s?) == Krikri::OMIT_SENTINEL
      number, invalid = PortKeyword.from_json(typed)
      {number: number, invalid: invalid, error: nil}
    end

    # A templated port: resolving to omit resets the FieldAttribute to its
    # inherited/default value instead of failing int conversion.
    private def resolve_inherited_keyword_port(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : NamedTuple(number: Int32?, invalid: String?, error: TaskKeywordError?)
      if expr = task.port_kw.inherited_expr
        outcome = render_keyword_port_expr(task, host, expr, vars_context)
        if (failure = outcome.error) && !render_failure?(failure)
          raise failure
        end
        typed = outcome.error ? nil : outcome.typed
        if typed && typed.as_s? != Krikri::OMIT_SENTINEL
          number, invalid = PortKeyword.from_json(typed)
          return {number: number, invalid: invalid, error: nil}
        end
      end
      if raw = task.port_kw.inherited_invalid
        return {number: nil, invalid: raw, error: nil}
      end
      {number: task.port_kw.inherited_value, invalid: nil, error: nil}
    end

    # A whole `{{ ... }}` expression is evaluated for its TYPED value so a
    # rendered number prints unquoted in the conversion error, exactly
    # like real; mixed text (`port: "2{{ x }}"`) is a string by then.
    # Memoized per (task, keyword, expression, host vars generation,
    # host, loop binding) like every other deferred keyword (issue #3296):
    # build_vars_context asks for the value and the post-validation probe
    # asks for the error, and a side-effecting template must run once,
    # not once per consumer. The key uses @hv_generation instead of the
    # vars hash's object_id because build_vars_context fabricates a fresh
    # hash per call (the probe build and the execute build are different
    # objects with identical contents), so an object_id key misses
    # exactly where the duplicate renders happen. @hv_generation is the
    # executor's host-vars generation - it bumps on every fact/register/
    # set_fact/add_host write - so a cached entry is reused only while
    # the host's vars are unchanged, and a loop item or a later task that
    # writes a var this template reads re-renders under the new
    # generation. The implicit Gathering Facts task passes its host the
    # same way (its context is the per-host gather layer from
    # gather_connection_var_layers).
    private def render_keyword_port_expr(task : Task, host : Host?, expr : String, vars_context : Hash(String, JSON::Any)) : KeywordPortRenderEntry
      cache_key = KeywordRenderKey.new(task, "port", expr,
        @hv_generation.to_u64,
        host.try(&.name) || vars_context["inventory_hostname"]?.try(&.as_s?),
        false, false, nil, keyword_loop_fingerprint(task, vars_context))
      if cached = @keyword_port_memo[cache_key]?
        return cached
      end
      entry = begin
        typed = if whole = PortKeyword::WHOLE_EXPRESSION.match(expr)
                  VarSubstitutor.new(vars: vars_context).evaluate_structured_strict(whole[1])
                else
                  JSON::Any.new(VarSubstitutor.new(vars: vars_context).substitute(expr, strict: true))
                end
        KeywordPortRenderEntry.new(typed, nil, vars_context)
      rescue ex
        KeywordPortRenderEntry.new(nil, ex, vars_context)
      end
      @keyword_port_memo.clear if @keyword_port_memo.size >= 256
      @keyword_port_memo[cache_key] = entry
      entry
    end

    private def templated_bool_keyword_error(task : Task, keyword : String, expr : String, vars_context : Hash(String, JSON::Any)) : KeywordBooleanError?
      result = render_keyword_template(task, keyword, expr, vars_context, site: false)
      if ex = result.error
        raise ex unless render_failure?(ex)
        return nil
      end
      rendered = result.value
      # The lenient "undefined" sentinel (a non-bare reference to an
      # unresolvable name) is not a real rendered value - degrading to the
      # CLI flag beats failing on a string the task never actually had.
      return nil if rendered == LENIENT_UNDEFINED_SENTINEL
      return nil if rendered == Krikri::OMIT_SENTINEL
      decided = ansible_become_string_boolean(rendered)
      return nil unless decided.nil?
      KeywordBooleanError.new(keyword, rendered)
    end

    # Runtime resolution of a task's effective become: value. Mirrors
    # ansible-core's TaskExecutor._set_become_plugin: an `ansible_become`
    # var present in the task's vars context (inventory host vars
    # included) decides become OUTRIGHT - the keyword ladder is only the
    # fallback when the var is absent, so inventory
    # `ansible_become: true` escalates a `file:` task even without any
    # become: keyword (issue #3: the touched file came out owned by the
    # login user instead of root). The var's value goes through the same
    # boolean coercion ansible's boolean() applies; a value it can't
    # interpret falls back to the keyword path instead of erroring (the
    # lenient-degradation rule this codebase already applies to templated
    # connection vars).
    private def resolve_task_become(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      become = resolve_task_become_flag(task, host, vars_context, substitutor)
      check_task_become_method(vars_context, host, substitutor) if become
      become
    end

    # PlayContext templates the remote_user: keyword as its own templating
    # operation, ahead of become:/become_user: - so its block leads theirs
    # for a task naming a fact in both, and a top-level fact read inside it
    # prints Origin'd at that keyword's value token (live-verified vs
    # 2.21.6, issue #2376). Every place that resolves a become keyword
    # resolves this one first, because the keyword ladder starts with it;
    # krikri instead copied the raw text into the connection vars and
    # rendered it there with no templating site at all, which left the read
    # with no placeable Origin and dropped the block (galaxyproject.pulsar's
    # block-level `remote_user: "{{ pulsar_remote_users.root | default(
    # __pulsar_remote_user) }}"`, whose default() argument is a
    # set_fact-copied fact value - real warns there even though the value
    # was already rendered once at the write). The repeated render per
    # keyword resolution is harmless: ansible's own de-duplication keys on
    # the Origin, so a second read of the same keyword prints nothing. The
    # render itself stays lenient - only its deprecation side effect is
    # observable here, the value reaches the connection through the
    # `ansible_user` variable exactly as before.
    #
    # *late* is the OTHER position real renders this keyword in, for a host
    # whose connection user comes from a magic variable: PlayContext's
    # magic-variable pass then sets remote_user to that variable's value,
    # overwriting the keyword's raw template, so the template is only
    # rendered by the task's own post-validate - after become:/become_user:
    # (PlayContext's pass) and immediately before the args (issue #2376,
    # live-verified vs 2.21.6: with `ansible_user` in the inventory,
    # galaxyproject.pulsar's block-level keyword printed its block after
    # become_user:'s and directly ahead of the getent key's, while the same
    # playbook under `-i localhost,` prints it ahead of become_user:'s).
    private def render_task_remote_user(task : Task, host : Host, substitutor : VarSubstitutor, late : Bool = false) : Nil
      raw = task.remote_user
      return unless raw
      return unless template_marker?(raw)
      return if late != remote_user_from_connection_var?(host)
      result = render_keyword_template(task, "remote_user", raw, substitutor.vars,
        site: true, substitutor: substitutor)
      if ex = result.error
        raise ex unless render_failure?(ex)
      end
    end

    # Whether the host's own VARIABLES - ansible's MAGIC_VARIABLE_MAPPING
    # source for remote_user - supply the connection user, which is what
    # moves the keyword's own template from PlayContext's pass to the task
    # post-validate (see #render_task_remote_user's late paragraph). The
    # task's rendered context cannot answer this: build_vars_context
    # surfaces the keyword itself (and the config/env setting) under
    # `ansible_user` so `{{ ansible_user }}` renders inside the task, and
    # that seed would read as a variable real never had. So the layers are
    # read directly - the host's (inventory, group_vars/host_vars, add_host)
    # plus the play's and extra-vars'.
    private def remote_user_from_connection_var?(host : Host) : Bool
      CONNECTION_USER_VAR_KEYS.any? do |key|
        host.vars.has_key?(key) || @play_vars.has_key?(key) || @extra_vars.has_key?(key)
      end
    end

    # ansible's MAGIC_VARIABLE_MAPPING entry for remote_user, in its own
    # order (the deprecated alias first).
    CONNECTION_USER_VAR_KEYS = ["ansible_ssh_user", "ansible_user"]

    # Real resolves the become PLUGIN for every task whose become is on
    # (TaskExecutor._set_become_plugin), reading `ansible_become_method`
    # out of the task's vars - and a role's vars/main.yml is EXPORTED to
    # every task in the play at very high precedence (VariableManager's
    # "exported vars from all roles" layer), so a role var like
    # `ansible_become_method: '{{ check.something if check is defined else
    # None }}'` is visible (and truthy raw) on tasks that run before the
    # register it references exists - the play's implicit Gathering Facts
    # task included. Templating it there yields None, and
    # become_loader.get(None) raises ValueError("A non-empty plugin name
    # is required.") which the task books as a fatal before any module
    # runs (adarnimrod.openbsd-bootstrap on ubuntu, issue #395: ansible's
    # Gathering Facts fatal vs krikri's ok). Krikri escalates through sudo
    # only, so a method that renders to a real name changes nothing here;
    # only the None/empty result needs reproducing. The raw-truthiness
    # gate mirrors ansible's `if cvars.get('ansible_become_method')`: a
    # null/false/empty/zero raw var skips the check and keeps the sudo
    # default.
    private def check_task_become_method(vars_context : Hash(String, JSON::Any), host : Host, substitutor : VarSubstitutor) : Nil
      raw = vars_context["ansible_become_method"]?
      return unless ansible_var_truthy?(raw)
      return unless (method_raw = raw)

      rendered = render_task_var_value(method_raw, vars_context, host.name)
      value = rendered.raw
      return unless value.nil? || (value.is_a?(String) && value.empty?)

      raise BecomeMethodError.new("Task failed: #{PluginManager::BECOME_METHOD_EMPTY}")
    end

    # `ansible_password`'s spellings, in ansible's own resolution order: the
    # `password` entry of MAGIC_VARIABLE_MAPPING, which keeps the first name
    # PRESENT in the task vars (even when the other spelling has a better
    # value). The ssh plugin's extra `ansible_ssh_password` option is
    # deliberately NOT here - PlayContext never reads it, so a broken
    # template there fails no task (live-verified vs 2.21.6).
    CONNECTION_PASSWORD_VAR_KEYS = ["ansible_ssh_pass", "ansible_password"]

    # ansible post-validates PlayContext for every task that gets past its
    # `when:` - the implicit Gathering Facts task included - strictly
    # templating the magic connection keywords. A connection password
    # whose own value is Jinja referencing a missing variable therefore
    # fails that task with "Error processing keyword 'password': '<var>'
    # is undefined" instead of connecting (issue #1419,
    # jedimt.authorized_keys' `ansible_password: "{{ vault_ansible_password }}"`
    # exported from vars/main.yml): krikri read the var raw and connected,
    # then died on the role's own later `with_items: "{{ vault_pubkeys }}"`.
    # The chain's inner Origin is the variable's defining site, which is
    # what var_origin_for resolves (play vars, role vars, -e, inventory).
    # Only `password` is checked here: it is the keyword the role
    # surfaced, and each further PlayContext keyword needs its own magic
    # var mapping and error name (see CONNECTION_PASSWORD_VAR_KEYS).
    private def check_task_connection_password(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Nil
      # ansible DELIBERATELY swallows a PlayContext undefined-variable
      # failure for a delegated task (TaskExecutor._execute_internal's
      # `context_validation_error` delegate_to carve-out: the delegate's
      # own cvars decide the connection later, so the origin host's
      # connection vars are irrelevant) - live-verified vs 2.21.6, a
      # delegated task with a broken ansible_password runs ok.
      return if task.delegate_to
      key = connection_password_var_key(vars_context)
      return unless key
      text = vars_context[key]?.try(&.as_s?)
      return unless text && connection_password_template?(text)
      begin
        substitutor.substitute(text, strict: true)
      rescue e : UndefinedVariableError
        raise ConnectionKeywordError.new("password", e.message || "", var_origin_error_context(var_origin_for(task, host, key)), e.blamed_name)
      end
    end

    private def connection_password_var_key(vars_context : Hash(String, JSON::Any)) : String?
      CONNECTION_PASSWORD_VAR_KEYS.each do |key|
        return key if vars_context.has_key?(key)
      end
      nil
    end

    # ansible's templar treats a value as a template only when it carries
    # a Jinja delimiter; a literal password must never be rendered (or
    # echoed) through the evaluator.
    private def connection_password_template?(text : String) : Bool
      template_marker?(text)
    end

    # The `Origin:` block for a variable's defining site, in the shape an
    # ErrorBlock source_context wants (no trailing newline). A layer with
    # no file position (an inventory line without a column, a runtime
    # value) yields nil rather than a mislabeled origin.
    private def var_origin_error_context(origin : VarOrigin?) : String?
      return nil unless origin.is_a?(FileVarOrigin)
      return nil unless File.file?(origin.path)
      # A column-0 origin is an inventory line, which real labels
      # line-only (`Origin: <file>:<line>`) with a full-line caret run.
      return line_origin_block(origin.path, origin.line).chomp if origin.column <= 0
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    # Python truthiness over a raw JSON var value - the gate ansible's
    # `if cvars.get(...)` applies before templating a connection/become
    # var: None, false, "", 0 and empty containers all skip the check.
    private def ansible_var_truthy?(raw : JSON::Any?) : Bool
      return false unless raw
      case value = raw.raw
      when Bool   then value
      when String then !value.empty?
      when Int    then value != 0
      when Float  then value != 0.0
      when Array  then !value.empty?
      when Hash   then !value.empty?
      else             true
      end
    end

    private def resolve_task_become_flag(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      render_task_remote_user(task, host, substitutor)
      if raw = substitutor.vars["ansible_become"]?
        decided = ansible_become_var_boolean(raw, substitutor)
        return decided unless decided.nil?
      end

      expr = task.become_kw.expr
      return task.become_kw.value? unless expr

      # Ansible converts the rendered keyword with the same strict boolean()
      # it applies to any bool keyword, so a templated name such as
      # `become: "{{ ansible_user_id }}"` fails the task instead of being
      # read as a condition (issue #143). The TEMPLATE itself is strict
      # too: ansible-core 2.19 fails the task on an undefined reference
      # inside a keyword before any boolean conversion happens ("Task
      # failed: Error processing keyword 'become': 'ansible_user_id' is
      # undefined", with gather_facts: false the var never becomes a
      # gathered fact) - the lenient render used to produce the
      # "undefined" sentinel and fail later with the wrong
      # could-not-convert wording (issue #159). The keyword template also
      # renders against the alias-free snapshot (see
      # become_keyword_vars_context): ansible fails
      # `become: "{{ ansible_ssh_user }}"` as undefined even with
      # ansible_user set (issue #420's matrix probe, live-verified vs
      # 2.19.11), while the old full-context render converted 'labros'
      # and reported the wrong could-not-convert wording.
      #
      # The render is registered as the fiber's templated param so a
      # top-level fact read inside an INLINE expression prints its
      # INJECT_FACTS_AS_VARS block Origin'd at that value token - real tags
      # the keyword's scalar and audits every read of its template, which
      # geerlingguy.homebrew's block-level
      # `become: "{{ (homebrew_user != ansible_user_id) | bool }}"` relies
      # on (issue #1845). Without the registration the read has no
      # placeable Origin here and the block vanishes.
      rendered = begin
        result = render_keyword_template(task, "become", expr, vars_context,
          site: true, alias_free: true, host: host, substitutor: substitutor)
        if ex = result.error
          raise TaskKeywordError.new("become", ex.message, blamed_name: ex.blamed_name) if ex.is_a?(UndefinedVariableError)
          raise ex
        end
        result.value
      end
      return resolve_inherited_become_flag(task, host, vars_context, substitutor) if rendered == Krikri::OMIT_SENTINEL
      decided = ansible_become_string_boolean(rendered)
      return decided unless decided.nil?
      # KeywordBooleanError (not a plain message) so the failure result
      # can render Ansible's own three-link chain with each link Origin'd
      # at its own source position - see become_conversion_failure_json.
      raise KeywordBooleanError.new("become", rendered)
    end

    # Real resets a become: template that resolved to omit back to the
    # inherited play/block/role value or the false default.
    private def resolve_inherited_become_flag(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : Bool
      if expr = task.become_kw.inherited_expr
        result = render_keyword_template(task, "become", expr, vars_context,
          site: false, alias_free: true, host: host, substitutor: substitutor)
        if ex = result.error
          raise ex unless render_failure?(ex)
        elsif rendered = result.rendered
          if rendered != Krikri::OMIT_SENTINEL
            decided = ansible_become_string_boolean(rendered)
            return decided unless decided.nil?
          end
        end
      end
      task.become_kw.inherited_value?
    end

    # The effective become_user, with the same var-over-keyword origin
    # order the become plugin's options resolve under (ansible's config
    # manager: direct > vars > keyword): an `ansible_become_user` var in
    # the task's vars context outranks a task-level `become_user:`
    # keyword, which falls back to nil (the caller defaults to "root").
    private def resolve_task_become_user(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      render_task_remote_user(task, host, substitutor)
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_user", "ansible_become_user", task.become_kw.user, task.become_kw.inherited_user, site: true)
    end

    # The effective become_flags, with the same var-over-keyword origin
    # order resolve_task_become_user applies: an `ansible_become_flags`
    # var outranks a `become_flags:` keyword, nil when neither is set.
    # Ansible hands the resolved flags to the become plugin verbatim
    # (the sudo plugin appends them to its fixed `-H -S -n` set), so
    # only the resolution precedence is mirrored here - the flags text
    # is interpreted by the sudo wrappers that build the command.
    private def resolve_task_become_flags(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_flags", "ansible_become_flags", task.become_kw.flags, task.become_kw.inherited_flags, site: false)
    end

    # The effective become_method, with the same var-over-keyword origin
    # order resolve_task_become_flags applies: an `ansible_become_method`
    # var outranks a `become_method:` keyword, nil when neither is set
    # (ansible then uses its own `sudo` default). The name picks the
    # become PLUGIN whose command line krikri builds, so a role that asks
    # for `su` must not be escalated with sudo's flag grammar (issue
    # 2509: aalaesar.backup_nextcloud's `become_flags: -s /bin/sh`, valid
    # for su only, ran as `sudo -s /bin/sh -u www-data -- ...`).
    private def resolve_task_become_method(task : Task, host : Host, vars_context : Hash(String, JSON::Any), substitutor : VarSubstitutor) : String?
      resolve_become_string_keyword(task, host, vars_context, substitutor,
        "become_method", "ansible_become_method", task.become_kw.method, task.become_kw.inherited_method, site: false)
    end

    # The become_user/flags/method var-over-keyword ladder: the magic var
    # wins when it renders non-empty, otherwise the keyword is templated
    # strictly against the alias-free become context and an omit resets to
    # the inherited play/block/role value.
    private def resolve_become_string_keyword(task : Task, host : Host, vars_context : Hash(String, JSON::Any),
                                              substitutor : VarSubstitutor, keyword : String, var_name : String,
                                              raw : String?, inherited : String?, site : Bool) : String?
      if var_raw = vars_context[var_name]?
        if value = ansible_become_var_string(var_raw, substitutor)
          return value
        end
      end
      return nil unless raw
      # The become_user KEYWORD strict-fails on an undefined variable like
      # any other templated task keyword in ansible-core 2.19 ("Task
      # failed: Error processing keyword 'become_user': 'x' is undefined") - the
      # lenient substitution here used to render "undefined" and run
      # `sudo -u undefined` instead of failing the task (issue #31). The
      # ansible_become_user var path above stays lenient: that is a plain
      # variable, not keyword templating. The keyword template itself
      # renders against the alias-free snapshot (see
      # become_keyword_vars_context) - ansible-core 2.19 does not see the
      # `ansible_ssh_user` legacy alias here, direct or routed through a
      # role default (issue #420).
      result = render_keyword_template(task, keyword, raw, vars_context,
        site: site, alias_free: true, host: host, substitutor: substitutor)
      if ex = result.error
        raise TaskKeywordError.new(keyword, ex.message, blamed_name: ex.blamed_name) if ex.is_a?(UndefinedVariableError)
        raise ex
      end
      rendered = result.value
      rendered == Krikri::OMIT_SENTINEL ? render_inherited_become_string(task, host, vars_context, substitutor, keyword, inherited) : rendered
    end

    private def render_inherited_become_string(task : Task, host : Host, vars_context : Hash(String, JSON::Any),
                                               substitutor : VarSubstitutor, keyword : String, fallback : String?) : String?
      return nil unless fallback
      result = render_keyword_template(task, keyword, fallback, vars_context,
        site: false, alias_free: true, host: host, substitutor: substitutor)
      if ex = result.error
        raise ex unless render_failure?(ex)
        return fallback
      end
      rendered = result.value
      rendered == Krikri::OMIT_SENTINEL ? nil : rendered
    end

    # ansible boolean()'s accepted forms (convert_bool.BOOLEANS_TRUE /
    # BOOLEANS_FALSE), case-insensitive; nil for anything else so the
    # caller falls back to the keyword ladder instead of guessing.
    private def ansible_become_var_boolean(raw : JSON::Any, substitutor : VarSubstitutor) : Bool?
      value = raw.raw
      value = substitutor.substitute(value) if value.is_a?(String) && template_marker?(value)
      return value if value.is_a?(Bool)
      return value != 0 if value.is_a?(Int)
      return nil unless value.is_a?(String)
      ansible_become_string_boolean(value)
    end

    # The string forms of ansible's boolean() (case-insensitive, surrounding
    # whitespace ignored); nil for anything else, which callers turn into
    # their own failure rather than a guessed value.
    private def ansible_become_string_boolean(value : String) : Bool?
      case value.strip.downcase
      when "y", "yes", "on", "1", "true"  then true
      when "n", "no", "off", "0", "false" then false
      end
    end

    private def ansible_become_var_string(raw : JSON::Any, substitutor : VarSubstitutor) : String?
      value = raw.raw
      return nil unless value.is_a?(String)
      return nil if value.empty?
      rendered = substitutor.substitute(value)
      return nil if rendered.empty?
      rendered
    end

    # Runtime resolution of a templated `ignore_errors:` (Task#
    # ignore_errors_expr, parsed alongside the eager fallback guess in
    # PlaybookParser.parse_ignore_errors). Mirrors resolve_task_check_mode
    # above: the parse-time guess defaults templated values to TRUE,
    # which is exactly backwards for the idiom's dominant real-world form
    # `ignore_errors: "{{ ansible_check_mode }}"` (= ignore only in check
    # mode) - on a normal run every failure on such a task was silently
    # ignored, the host never halted, and the play kept running where
    # Ansible had already stopped it (dj-wasabi.telegraf, round
    # 76017: the correctly-failed telegraf=1.18.2-1 apt install got
    # "...ignoring"-ed and the divergence only surfaced two tasks later).
    #
    # *vars_context* is the same live context every execution path
    # already carries (ansible_check_mode is bound in it - see
    # build_vars_context); callers without one in scope (controller-side
    # failure helpers, batch-step construction, display-only paths) pass
    # nil and get a minimal context carrying just ansible_check_mode,
    # which is all the dominant idiom needs - an arbitrary-var template
    # that can't resolve falls back to the parse-time guess, no worse
    # than before this existed.
    private def resolve_task_ignore_errors(task : Task, vars_context : Hash(String, JSON::Any)? = nil, host : Host? = nil) : Bool
      expr = task.ignore_errors_kw.expr
      return task.ignore_errors_kw.value? unless expr

      # A caller with no vars_context in hand but a host (halt_if_failed,
      # swallow_when_error, the include/validate failure bookers) must
      # still evaluate against the TASK'S REAL scope: the old
      # ansible_check_mode-only fallback rendered any expression touching
      # a real variable to the "undefined" sentinel and fell back to
      # parse_ignore_errors' default-to-true guess - so
      # `ignore_errors: "{{ ignore_erros|default(False) }}"` (a
      # parse-time-true guess, real value False) silently IGNORED the
      # block's failure and kept executing tasks on a host Ansible had
      # already halted (exphost.create_user's block, round 5250000).
      vars = vars_context || (host ? build_vars_context(task, host) : {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any)
      rendered = render_keyword_template(task, "ignore_errors", expr, vars, site: true).lenient_value
      # A reference the given *vars* can't resolve (an expression
      # touching more than the minimal ansible_check_mode-only fallback
      # some call sites pass) renders as the lenient-substitution
      # sentinel "undefined" - a bare identifier ConditionalEvaluator
      # itself does NOT raise on, it evaluates falsy, so the `rescue`
      # below is NOT the safety net a first read suggests: it only
      # catches a genuine parse error, never this shape. Caught
      # explicitly instead, falling back to the parse-time guess rather
      # than trusting an evaluation that was never really about the
      # task's own expression at all.
      return resolve_inherited_ignore_errors(task, vars) if rendered == Krikri::OMIT_SENTINEL
      return task.ignore_errors_kw.value? if rendered == LENIENT_UNDEFINED_SENTINEL
      begin
        ConditionalEvaluator.evaluate(rendered, vars)
      rescue ex
        raise ex unless conditional_failure?(ex)
        task.ignore_errors_kw.value?
      end
    end

    # A templated ignore_errors: resolving to omit resets to the inherited
    # block/play value (or false) rather than the parse-time template guess.
    private def resolve_inherited_ignore_errors(task : Task, vars : Hash(String, JSON::Any)) : Bool
      if expr = task.ignore_errors_kw.inherited_expr
        rendered = begin
          render_keyword_template(task, "ignore_errors", expr, vars, site: false).lenient_value
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
        if rendered && rendered != Krikri::OMIT_SENTINEL && rendered != LENIENT_UNDEFINED_SENTINEL
          begin
            return ConditionalEvaluator.evaluate(rendered, vars)
          rescue ex
            raise ex unless conditional_failure?(ex)
            return task.ignore_errors_kw.inherited_value?
          end
        end
      end
      task.ignore_errors_kw.inherited_value?
    end

    # Runtime resolution of a templated `no_log:` (Task#no_log_expr).
    # Same shape as resolve_task_ignore_errors above: the parse-time
    # guess (parse_become_value) defaults ANY templated value to true -
    # the safe direction for this SECURITY control (never under-hides a
    # real secret if resolution fails), but it means a task like
    # newrelic.newrelic-infra's own `no_log: "{{
    # nrinfragent_hide_config_values }}"` (defaulting false) has its
    # failure message suppressed on EVERY run regardless of the actual
    # value - masking Ansible errors from anyone debugging a failure.
    #
    # SECURITY-CRITICAL: an unresolvable reference must fall back to the
    # safe (hide-it) guess, not to whatever a stray evaluation of the
    # literal sentinel "undefined" happens to produce - verified live
    # that ConditionalEvaluator.evaluate("undefined", ...) returns
    # `false` (would SHOW a secret) without raising at all, so the
    # `rescue` alone does not protect this the way it looks like it
    # does; the sentinel is checked for explicitly before ever reaching
    # the evaluator.
    private def resolve_task_no_log(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      expr = task.no_log_expr
      return task.no_log? unless expr

      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      rendered = render_keyword_template(task, "no_log", expr, vars, site: true).lenient_value
      return resolve_inherited_no_log(task, vars) if rendered == Krikri::OMIT_SENTINEL
      return task.no_log? if rendered == LENIENT_UNDEFINED_SENTINEL
      begin
        ConditionalEvaluator.evaluate(rendered, vars)
      rescue ex
        raise ex unless conditional_failure?(ex)
        task.no_log?
      end
    end

    # no_log: templating to omit resets to what the parent chain wrote (or
    # the false default) - keeping a play/block no_log: true masked.
    private def resolve_inherited_no_log(task : Task, vars : Hash(String, JSON::Any)) : Bool
      if scope = task.no_log_parent_scope
        if expr = scope.expr
          rendered = begin
            render_keyword_template(task, "no_log", expr, vars,
              site: true, origin_override: scope.origin).lenient_value
          rescue ex
            raise ex unless render_failure?(ex)
            nil
          end
          if rendered && rendered != Krikri::OMIT_SENTINEL && rendered != LENIENT_UNDEFINED_SENTINEL
            begin
              return ConditionalEvaluator.evaluate(rendered, vars)
            rescue ex
              raise ex unless conditional_failure?(ex)
              return scope.value?
            end
          end
        end
        return scope.value?
      end
      false
    end

    # ansible post-validates no_log while a skipped result is recorded too,
    # so an unusable value still warns there (issue #2970).
    private def warn_skipped_no_log(task : Task, vars_context : Hash(String, JSON::Any)) : Nil
      if error = no_log_keyword_error(task, vars_context)
        Krikri::ResultDisplay.emit_no_log_keyword_warning(error, keyword_value_origin(task, "no_log"))
      end
    end

    # A when:-skipped result is recorded before ansible post-validates
    # no_log:, so its callback-visible payload is censored on the RAW
    # value: a quoted "false" or any templated string still hides the dump
    # even when it resolves false (live-verified vs 2.21.6, issue #1088's
    # raw-truthy rule).
    private def skipped_no_log?(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      # Resolve first, unconditionally: rendering the template is what emits
      # the `| bool` deprecation, which must fire even for a raw-truthy string.
      resolved = resolve_task_no_log(task, vars_context)
      warn_skipped_no_log(task, vars_context) if vars_context
      task.no_log_raw_truthy? || resolved
    end

    # The `(item=...)` label real's default callback prints for a skipped
    # loop item, when that label is NOT the item's own rendering - nil when
    # the caller must render it normally. A when:-false skip is recorded
    # BEFORE the task's no_log is post-validated, and ansible-core censors
    # that item result on the RAW no_log value - so `no_log: "{{ a_flag }}"`
    # with a_flag false censors too, stripping both `item` and
    # `_ansible_item_label` from the result; the callback's label lookup
    # then finds nothing and prints `(item=None)`. A no_log that really
    # resolves true keeps its `_ansible_no_log` marker and shows
    # `(censored due to no_log)` instead. Neither case renders a
    # loop_control.label at all, so callers must skip that work too
    # (live-verified vs 2.21.6, issue #1088: geerlingguy.mysql's
    # `no_log: "{{ mysql_hide_passwords }}"`, false by default, printed
    # `(item=None)` where krikri printed the item).
    private def skipped_loop_item_censored_label(task : Task, vars_context : Hash(String, JSON::Any)? = nil) : String?
      return "(censored due to no_log)" if resolve_task_no_log(task, vars_context)
      return "None" if task.no_log_raw_truthy?
      nil
    end

    # Whether real's callback dies exporting this task's skipped result, so
    # that its result line (and the deprecations riding it) never reach the
    # console. This is the one spelling of the rule (issue #3296 retired
    # the unmemoized ResultDisplay copy), adding the check-mode fallback
    # for the callers that reach a skip without a live vars context. The
    # RAW `no_log:` expression is re-rendered against live vars through
    # #render_keyword_template's per-task memo, so
    # `{{ item.no_log | default(omit) }}` reaches `omit` through the undefined
    # item it is given on a when:-false skip.
    private def no_log_renders_omit?(task : Task?, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      expr = task.try(&.no_log_expr)
      return false unless expr && task
      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      render_keyword_template(task, "no_log", expr, vars, site: true).lenient_value == Krikri::OMIT_SENTINEL
    end

    private def skipped_result_displayed?(task : Task?, item_level : Bool, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      return true unless no_log_renders_omit?(task, vars_context)
      Krikri::ResultDisplay.emit_callback_dispatch_failure(item_level ? "v2_runner_item_on_skipped" : "v2_runner_on_skipped")
      false
    end

    private def skipped_result_callback_dropped?(task : Task, item_level : Bool, vars_context : Hash(String, JSON::Any)? = nil) : Bool
      vars = vars_context || {"ansible_check_mode" => JSON::Any.new(@check_mode)} of String => JSON::Any
      !skipped_result_displayed?(task, item_level, vars)
    end

    # ── issue #317: a templated no_log: whose variable is UNDEFINED ──
    #
    # ansible-core 2.19 strictly templates every task keyword before the
    # task itself runs; a `no_log: "{{ debug_hide }}"` whose variable is
    # undefined FAILS the task at that point ("Task failed: Error
    # processing keyword 'no_log': 'debug_hide' is undefined", rc 2)
    # after printing the "Invalid no_log value for task, output will be
    # masked" warning, with the result still shown censored. This probe
    # runs ONLY at the pre-execution keyword sites (execute_task_once,
    # prepare_batch_step, the handler funnel) where the task's real vars
    # context exists; resolve_task_no_log above deliberately keeps the
    # lenient safe-hide fallback everywhere else - its callers run after
    # a result already exists (too late to mirror Ansible's pre-module
    # failure), its minimal-fallback contexts cannot distinguish a
    # genuinely undefined name from a mere unresolved one, and every
    # other unresolvable shape must keep silently hiding rather than
    # inventing task failures.
    #
    # A LITERAL no_log: value boolean() refuses is the same post-validation
    # failure with the same warning/masking, so it rides this probe too
    # (issue #2922).
    private def no_log_keyword_error(task : Task, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      # A LITERAL value boolean() refuses fails the same post-validation
      # (issue #2922); real's update_result_no_log masks the result and
      # warns about it first.
      if raw = task.no_log_invalid || task.inherited_invalid["no_log"]?.try(&.value)
        return NoLogKeywordError.new(raw)
      end
      expr = task.no_log_expr
      return nil unless expr
      keyword_template_undefined_error(task, "no_log", expr, vars_context)
    end

    # ── issue #2471: a templated ignore_errors: whose variable is
    # UNDEFINED ──
    #
    # The same post-validation no_log above goes through: real fails the
    # task with "Task failed: Error processing keyword 'ignore_errors':
    # 'kubernetes_apt_ignore_key_error' is undefined" (tcharl.kubernetes'
    # setup-Debian.yml, live-verified vs 2.21.6) BEFORE the module runs,
    # so the task's own apt failure never happens and the host is
    # counted failed, never ignored. This probe runs at the same
    # pre-execution sites no_log's does; resolve_task_ignore_errors above
    # keeps its lenient parse-time fallback for the display-only callers
    # that run after a result already exists.
    private def ignore_errors_keyword_undefined_error(task : Task, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      expr = task.ignore_errors_kw.expr
      return nil unless expr
      keyword_template_undefined_error(task, "ignore_errors", expr, vars_context)
    end

    # An include/import statement is a real task to ansible: every keyword
    # is post-validated after its when: and before the file or role loads,
    # so it needs the same three probes a module task runs, not only the
    # literal-value one (issue #2962). Returns the statement's failed result.
    private def include_keyword_failure(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : JSON::Any?
      if error = pre_environment_keyword_invalid_error(task, host, vars_context)
        return keyword_failure_json(error, task)
      end
      if error = no_log_keyword_error(task, vars_context)
        return no_log_keyword_failure_json(task, error)
      end
      if error = post_environment_keyword_invalid_error(task, host, vars_context)
        return keyword_failure_json(error, task)
      end
      if error = ignore_errors_keyword_undefined_error(task, vars_context)
        keyword_failure_json(error, task)
      end
    end

    # Ansible's keyword post-validation, shared by every templated task
    # keyword whose undefined name must FAIL the task (no_log, issue
    # 317; ignore_errors, issue #2471; become/become_user/become_flags
    # render through their own substitutor for the fact-deprecation
    # tracking but word the failure through TaskKeywordError the same
    # way). *strict* is the become: keyword probe's own strictness
    # boundary - only a whole-value bare/chain reference raises, so a
    # `| default()` guard (and every operator/filter spelling) stays
    # lenient. nil means "no undefined keyword"; every OTHER failure
    # shape (a mandatory filter's FilterPluginError, an expression-runtime
    # RenderExpressionError, a block-tag TemplateSyntaxError) keeps the
    # pre-existing lenient continuation - real's wording for those was
    # never replicated here.
    private def keyword_template_undefined_error(task : Task, keyword : String, expr : String, vars_context : Hash(String, JSON::Any)) : TaskKeywordError?
      result = render_keyword_template(task, keyword, expr, vars_context, site: true)
      if ex = result.error
        return TaskKeywordError.new(keyword, ex.message, blamed_name: ex.blamed_name) if ex.is_a?(UndefinedVariableError)
        raise ex unless render_failure?(ex)
      end
      nil
    end

    # The failed result for a no_log: keyword real's post-validation
    # refuses: the same collapsed brief as become's undefined keyword
    # (issue #159), plus the marker its display side needs for the
    # warning/keyword-error blocks and the changed-LESS censored fatal -
    # the keyword failure stops the task before any module ran, so unlike
    # a masked module failure there is no "changed" key to keep (seen
    # live, issue #317).
    #
    # A templated value whose variable is undefined (issue #317) collapses
    # to real's two-link warning chain. A LITERAL value boolean() refuses
    # (issue #2922) keeps the three-link one and rides the generic keyword
    # chain marker too, so the display path can reuse
    # emit_task_error_block's keyword branch for its [ERROR] block.
    private def no_log_keyword_failure_json(task : Task, error : TaskKeywordError) : JSON::Any
      result = JSON::Any.new({
        "changed" => JSON::Any.new(false),
        "failed"  => JSON::Any.new(true),
        "msg"     => JSON::Any.new(error.message),
      } of String => JSON::Any)
      origin = keyword_value_origin(task, "no_log")
      if error.is_a?(NoLogKeywordError)
        result.as_h["_ansible_no_log_keyword_failure"] = JSON::Any.new({
          "conversion" => JSON::Any.new(error.conversion),
          "origin"     => JSON::Any.new(origin),
        } of String => JSON::Any)
        result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
          "keyword"           => JSON::Any.new("no_log"),
          "conversion"        => JSON::Any.new(error.conversion),
          "origin"            => JSON::Any.new(origin),
          "conversion_origin" => JSON::Any.new(nil),
        } of String => JSON::Any)
      else
        result.as_h["_ansible_no_log_keyword_failure"] = JSON::Any.new({
          "undefined" => JSON::Any.new(error.conversion),
          "origin"    => JSON::Any.new(origin),
        } of String => JSON::Any)
      end
      result
    end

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
    # evaluation (including a None result, which keeps the
    # NONE_SENTINEL flow in substitute_task_params) and the omit sentinel
    # fall back to the plain substitution; multi-span/mixed text and
    # block-tag values never enter this branch (whole_single_span),
    # matching Ansible's one-output-node rule.
    #
    # An omit result normally returns nil so the caller falls back to the
    # plain substitution, which owns the whole-param drop. A CONTAINER
    # leaf is different: ansible drops just that member and keeps the
    # container, so the container walkers ask for omit_as_sentinel and
    # get the sentinel back to elide the leaf with.
    private def native_typed_value(substitutor : VarSubstitutor, stripped_value : String,
                                   omit_as_sentinel : Bool = false) : String?
      # An `!unsafe`-tagged literal is verbatim content, never an
      # expression: evaluating it here would render it AND run any side
      # effect it carries, exactly what the tag forbids. nil hands the
      # value to the plain substitution, which returns the registered
      # text untouched (issue #2908).
      return nil if UnsafeValues.verbatim?(stripped_value)
      expr = VarSubstitutor.whole_span_expression(stripped_value)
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
      native_value = begin
        # Strict-undefined-aware structured evaluation (see
        # VarSubstitutor#evaluate_structured_strict): a whole-span bool/
        # scalar result computed from a CONSUMED missing attribute
        # (`{{ d.missing == 'x' }}`, `{{ not d.missing }}`,
        # `{{ d.missing is none }}`, a ternary over one) must fail the
        # task like ansible-core 2.19, not finalize natively.
        substitutor.evaluate_structured_strict(expr)
      rescue e : KrikriJinja::TemplateError
        # A filter plugin that RAN and failed is real's own task failure, so
        # the plain-substitution fallback below would run where real stops
        # and hand the param the engine's demoted value (the yaml dumpers'
        # Markup refusal, issue #2890). Every other engine failure keeps
        # this path's pre-existing "not applicable" verdict.
        if detail = PluginFailure.executed_filter_detail(e.raw_message)
          # Derive the typed cause from PluginFailure.split_chain's wrapper
          # (the one owner of the "The filter plugin '...' failed:" shape,
          # issue #3301A) instead of a second local regex: for an unchained
          # failure split_chain returns the full detail as the wrapper and
          # the cause is the text after its "failed:" boundary; for a
          # chained cause it returns that cause directly.
          wrapper, chained = PluginFailure.split_chain(detail)
          cause_text = chained || begin
            idx = wrapper.rindex(": ")
            idx ? wrapper[(idx + 2)..] : detail
          end
          raise Krikri::FilterPluginError.new(detail, cause_text)
        end
        nil
      rescue ex
        raise ex unless render_failure?(ex)
        nil
      end
      return nil unless native_value
      raw = native_value.raw
      # A None result (`{{ none }}`, or a var holding YAML `~`) IS kept
      # natively for set_fact: ansible-core sets the fact to Python
      # None (`is none` -> True), not to the empty string. Falling back to
      # the plain substitution here used to collapse the None into "" and
      # then into substitute_task_params's whole-span-None NONE_SENTINEL
      # marking, whose sentinel text leaked into the fact itself (the fact
      # became the literal string "__crystal_ansible_none__"). The wire
      # form is just JSON null - the set_fact plugin's prefix decode turns
      # it into a null fact value. (native_typed_value is only reached for
      # set_fact params - native_containers - so module params keep their
      # own explicit-None NONE_SENTINEL argspec flow untouched.)
      return Krikri::NATIVE_TYPED_PREFIX + "null" if raw.nil?
      if raw.is_a?(String) && raw == OMIT_SENTINEL
        return omit_as_sentinel ? OMIT_SENTINEL : nil
      end
      Krikri::NATIVE_TYPED_PREFIX + Krikri.encode_native_wire_json(native_value)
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
        stripped == "True" || stripped == "False"
    end

    # Re-evaluating a whole-span expression to recover its structural
    # type (None vs empty text, a list vs its text) must never run a
    # side-effecting or changing call a second time: the caller already
    # evaluated it once, and real templates a param exactly once
    # (issue #3293). The guard covers lookups/queries and the changing
    # filters/globals named below; an indirect call hidden behind a
    # variable cannot be seen syntactically. Returns nil for a guarded
    # expression and for any evaluation failure, like the old probes.
    private def whole_span_probe_structured(substitutor : VarSubstitutor,
                                            stripped_value : String) : JSON::Any?
      expr = VarSubstitutor.whole_span_expression(stripped_value)
      return nil if probe_re_evaluation_unsafe?(stripped_value, expr)
      begin
        VariableSubstitutor::ExpressionEvaluator.new(substitutor.vars)
          .evaluate_structured(expr)
      rescue ex
        raise ex unless structured_evaluate_failure?(ex)
        nil
      end
    end

    private def probe_re_evaluation_unsafe?(value : String, expr : String) : Bool
      return true if Krikri.probe_has_side_effecting_call?(value) ||
                     Krikri.probe_has_side_effecting_call?(expr)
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
    # A string result is already exactly what the substitution would
    # render, a None keeps the explicit-null NONE_SENTINEL flow, and omit
    # stays the OMIT_SENTINEL that drops the param - all three return nil
    # here. So does an integer too wide for JSON::Any (its sentinel would
    # be re-quoted inside the payload) and a side-effecting expression,
    # which the caller has already excluded.
    private def whole_span_native_param_wire(substitutor : VarSubstitutor, stripped_value : String,
                                             module_name : String?, key : String) : String?
      typed = native_typed_value(substitutor, stripped_value) || return
      return nil unless typed.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
      payload = typed[Krikri::NATIVE_TYPED_PREFIX.size..]
      return nil if payload.includes?(Krikri::BIGINT_SENTINEL_PREFIX)
      native = begin
        JSON.parse(payload)
      rescue JSON::ParseException
        return nil
      end
      if native.raw.is_a?(String)
        # A whole-span template rendering to a JSON-looking string (e.g.
        # '{"a":1}') is still a Python str; mark it so the argspec
        # validator's JSON-shape heuristics do not reclassify it as a
        # container (issue #3137/#3138).
        return nil unless plain_string_marker_module?(module_name) || apt_name_string_option?(module_name, key)
        return Krikri::NON_STRING_PARAM_PREFIX + payload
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
      if str_coercing_option?(module_name, key) && (native.raw.is_a?(Array) || native.raw.is_a?(Hash))
        return Krikri::ResultDisplay.python_repr(native)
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
    private def native_typed_container_value(substitutor : VarSubstitutor, stripped_value : String) : String?
      return nil unless stripped_value.starts_with?('{') || stripped_value.starts_with?('[')
      parsed = begin
        JSON.parse(stripped_value)
      rescue JSON::ParseException
        return nil
      end
      typed = rewrite_native_json_leaves(substitutor, parsed)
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
      typed = native_typed_container_value(substitutor, body)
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

    private def rewrite_native_json_leaves(substitutor : VarSubstitutor, node : JSON::Any) : JSON::Any?
      case raw = node.raw
      when String
        # A container leaf the author tagged `!unsafe` stays verbatim, and
        # bailing the whole param out to the flat substitution would render
        # it anyway (the JSON text around it is not itself registered) -
        # so the leaf comes back untouched and the container keeps its
        # native type (issue #2908).
        return JSON::Any.new(raw) if UnsafeValues.verbatim?(raw)
        stripped = raw.strip
        if VariableSubstitutor::Rerender.whole_span_top_level?(stripped)
          typed = native_typed_value(substitutor, stripped, omit_as_sentinel: true)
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
          typed = rewrite_native_json_leaves(substitutor, item)
          return nil unless typed
          items << typed
        end
        VariableSubstitutor::JinjaRenderer.elide_omitted(JSON::Any.new(items))
      when Hash
        result = JSON::Any.new(Hash(String, JSON::Any).new)
        hash = result.as_h
        raw.each do |key, value|
          typed = rewrite_native_json_leaves(substitutor, value)
          return nil unless typed
          hash[key.to_s] = typed
        end
        VariableSubstitutor::JinjaRenderer.elide_omitted(result)
      else
        node
      end
    end

    # See the parse-time mode_octal_rescue_applies? in PlaybookParser for
    # the rationale; the module name here may still be as-written or nil,
    # so it resolves through the same loader the raw-command check above
    # uses before consulting the argspec table.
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

    # The param-level wrapper for a substitution failure, carrying the
    # failing span when (and only when) ansible's own finalization chain
    # descends an extra level for it: a failure with a template origin
    # (undefined name, attribute miss, unknown filter/test, template
    # syntax, operator/rendering TypeError - issues #265/#323/#803). A
    # lookup or filter-plugin RUNTIME failure keeps the three-stanza
    # block in real 2.19.11 (live-captured), and FilterFailureError
    # subclasses UnknownFilterError despite that, so it is excluded here;
    # the span record is what a block container's fourth stanza points
    # its Origin at.
    private def resolving_value_error(key : String, detail : String, cause : Exception) : UndefinedVariableError
      message = "Error while resolving value for '#{key}': #{detail}"
      # A filter plugin whose own exception carried the offending value as
      # its `obj` chains one record deeper than every other plugin failure -
      # see FilterPluginCauseError and finalization_error_block_text.
      err = if cause.is_a?(Krikri::FilterPluginError) && (record = cause.cause_record)
              FilterPluginCauseError.new(message, record)
            elsif (lookup = cause.as?(Krikri::PythonLookupRunner::LookupError)) && (record = lookup.cause_record)
              # An ini `type` rejection chains the option error; see
              # LookupPluginCauseError.
              LookupPluginCauseError.new(message, record)
            elsif (lookup = cause.as?(Krikri::LookupPluginError)) && (record = lookup.cause_record)
              # merge_variables' invalid `override` choice is the same
              # config-manager rejection on the hand-rolled engine path.
              LookupPluginCauseError.new(message, record)
            else
              UndefinedVariableError.new(message)
            end
      blamed = case cause
               when ConditionalEvaluator::UndefinedVariableError then cause.blamed_name
               when Krikri::UndefinedVariableError               then cause.blamed_name
               end
      err.blamed_name = blamed || Krikri.undefined_message_blamed_name(detail) if err.blamed_name.nil?
      err.value_resolution_wrapped = true
      split = !cause.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError) &&
              (cause.is_a?(TemplatedOriginSpan) || cause.is_a?(KrikriJinja::TemplateError))
      if split
        err.span = (cause.is_a?(TemplatedOriginSpan) ? cause.span : nil) || VarSubstitutor.failing_span
      end
      # A lookup('template') miss belongs to the template FILE, which the
      # innermost stanza Origins at (see finalization_error_block_text).
      if cause.is_a?(TemplateRenderUndefinedError)
        err.template_origin = cause.template_path
      end
      # The variable-storage refusal's repr rides the wrapper so the
      # chain's innermost record can print it (issues #2806 and #2815).
      if (storage = cause.as?(UndefinedVariableError)) && (repr = storage.storage_refusal_repr)
        err.storage_refusal_repr = repr
      end
      # A failed lookup plugin LOAD only splits its reason into an
      # Origin-less innermost stanza when the plugin's own load error
      # carried a cause ansible's Display can walk: a plugin file whose
      # module-level `import pandas` fails stays inline on the params
      # stanza, community.hashi_vault's wrapped hvac import splits
      # (issue #2496).
      if cause.is_a?(Krikri::PythonLookupRunner::LookupUnavailableError) && cause.kind == "load"
        err.lookup_load_chained = cause.chained?
      end
      err
    end

    # The parse-time member texts of a flat scalar list argument (see
    # LiteralParam#members), or nil when this param is not one - a string
    # argument carrying the same comma-joined text included. The wire
    # comparison rejects a param the executor replaced after parsing
    # (module_defaults), exactly like the typed-plugin copy's own guard.
    private def literal_list_members(task : Task?, key : String,
                                     params : Hash(String, String)) : Array(String)?
      return nil unless task
      literal = task.literal_params.try(&.[key]?)
      return nil unless literal && literal.wire == params[key]?
      literal.members
    end

    private def substitute_task_params(
      params : Hash(String, String),
      substitutor : VarSubstitutor,
      native_containers : Bool = false,
      module_name : String? = nil,
      task : Task? = nil,
    ) : Hash(String, String)
      result = Hash(String, String).new

      # ansible-core finalizes task args in alphabetical key order, so with
      # several undefined args the one named in the error is the first by
      # name (live-verified: get_url `checksum` before `url`, copy `dest`
      # before `src`). `result` is reordered to the original order below.
      # The free string of a command:/shell:-style task lives in Ansible's
      # args dict under `_raw_params` (ModuleArgsParser stores it there),
      # so its alphabetical position is the `_` prefix, BEFORE named args
      # like `chdir` (issue #409, amritsingh.eye, live-captured 2.19.11:
      # with both the free string and `chdir:` undefined, Ansible reports
      # `_raw_params` first). krikri stores that string under `cmd`, which
      # sorts after `chdir` and flipped the reported key; sort it under
      # Ansible's own name without touching the storage key the plugins
      # read.
      raw_command_module = module_name.is_a?(String) &&
                           PlaybookParser::RAW_COMMAND_MODULES.includes?(PlaybookParser.resolve_module_name(module_name) || module_name)
      # uri receives `body:` as the native Python object the playbook
      # wrote, and uri.py's json.dumps owns body_format: json's wire bytes
      # - a mapping/list must stay distinguishable from a user-authored
      # JSON STRING, which is the same text on this strings-only wire
      # (issue #1489; see parse_module_params' uri branch and
      # plugins/uri.cr's json serialization).
      uri_body_module = module_name.try(&.split('.').last) == "uri"
      # copy's `content:` gets the same treatment: copy.py json.dumps'es a
      # dict/list content before it writes the file, so the container has
      # to stay distinguishable from a user-authored JSON STRING while
      # its templated leaves are rendered (issue #1959; see
      # parse_module_params' copy branch and plugins/copy.cr's
      # serialization).
      copy_content_module = module_name.try(&.split('.').last) == "copy"
      # The sort key rename is hoisted into a Schwartzian transform
      # (issue #3299): a comparator recomputed it on every comparison.
      # Keys that are not "cmd" sort as themselves, so the renamed key
      # list is just `cmd` mapped once; a short-circuit for the common
      # no-cmd shape keeps the sort itself untouched.
      sorted_keys = if raw_command_module && params.has_key?("cmd")
                      entries = params.keys.map { |k| {k == "cmd" ? "_raw_params" : k, k} }
                      entries.sort! { |x, y| x[0] <=> y[0] }
                      entries.map { |entry| entry[1] }
                    else
                      params.keys.sort!
                    end
      sorted_keys.each do |key|
        value = params[key]
        if pair = substitute_one_task_param(key, value, substitutor, native_containers, module_name, task, params, raw_command_module, uri_body_module, copy_content_module)
          result[pair[0]] = pair[1]
        end
      end

      # Ansible parses a command:/shell:'s trailing `creates=`/
      # `removes=`/`chdir=`/`executable=` specials from the module args
      # AFTER templating, not before - this engine's parse-time pass
      # (PlaybookParser.extract_command_special_params) runs on the RAW
      # text, so it silently missed the shape where the whole command is
      # a `{% if %}...{% endif %}` block (found live via kamaln7.
      # swapfile): the raw text's last token there is the literal
      # `{% endif %}` tag, the `creates=...` sits inside one branch, and
      # the strip never fired - so `creates=...` reached `fallocate` as
      # a literal positional argument ("unexpected number of arguments").
      # Ansible renders the whole block FIRST (resolving to one
      # flat command line where `creates=` genuinely IS last) and only
      # then parses trailing specials - this post-render pass replicates
      # that ordering. Idempotent with the parse-time pass: for a plain
      # command the specials were already stripped and moved into named
      # params at parse time, so there's nothing trailing left here to
      # find a second time.
      if module_name
        resolved = PlaybookParser.resolve_module_name(module_name) || module_name
        if PlaybookParser::RAW_COMMAND_MODULES.includes?(resolved)
          cmd_key = result.has_key?("cmd") ? "cmd" : result.has_key?("_raw_params") ? "_raw_params" : nil
          if cmd_key && (raw_cmd = result[cmd_key]?)
            cmd, special = PlaybookParser.extract_command_special_params(raw_cmd)
            result[cmd_key] = cmd
            special.each do |special_key, special_value|
              result[special_key] = special_value unless result.has_key?(special_key)
            end
          end
        end
      end

      ordered = Hash(String, String).new
      params.each_key do |key|
        if (value = result[key]?)
          ordered[key] = value
        end
      end
      result.each { |key, value| ordered[key] = value unless ordered.has_key?(key) }
      ordered
    end

    # substitute_task_params' per-(module, key) finalizer (issue
    # 3295): ONE loop iteration extracted verbatim - the dozen
    # module-specific special cases keep their exact inline order
    # (the `_jinja_block_args` pass-through, assert `that:`, the
    # mysql_query JSON-wire leaves, then the generic substitution
    # with its fail/msg, uri-body, copy-content, set_stats, ini_file/
    # sudoers, `mode:` and free-form shapes). Returns
    # {rendered_key, substituted_value}; the caller stores it in
    # `result`. The sort order upstream is unchanged.
    private def substitute_one_task_param(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, task : Task?, params : Hash(String, String), raw_command_module : Bool, uri_body_module : Bool, copy_content_module : Bool) : {String, String}?
      # Per-(module, key) finalizer dispatch (issue #3295 leftover):
      # the `_jinja_block_args` pass-through, assert `that:` raw, and
      # the mysql_query JSON-wire leaves. Returns a pair when one of
      # them fired; nil falls through to the generic substitution.
      if pair = task_param_special_case(key, value, substitutor, module_name)
        return pair
      end
      # Dynamic variable names - `set_fact: "{{ item.key }}": "{{ item.value }}"`
      # - carry a template in the *key*, not just the value. Ansible
      # (and dev-sec os_hardening's "Set OS dependent variables", which
      # builds os_* vars exactly this way) substitutes the key too, so a
      # role can name facts from a loop item's fields. Substituting only
      # the value used to register the fact under the literal key
      # `{{ item.key }}`, making `{{ auditd_package }}` resolve undefined
      # in the next task.
      # strict: true - Ansible's module-arg templating is
      # strict-undefined by default and raises when a `{{ }}` span
      # references a genuinely undefined variable, failing the task
      # ("Finalization of task args ... failed"). See
      # UndefinedVariableError's own comment for the narrow, bare-
      # reference-only scope of what actually raises here.
      # output: a module argument is final text (see
      # VarSubstitutor#substitute), so a container inside MIXED text
      # renders the way Ansible renders one (Python repr,
      # live-verified: `msg: "pre {{ list }} post"` prints
      # "pre ['a', 'b'] post"). EXCEPT for a param whose ENTIRE value
      # is one bare `{{ }}` span: Ansible's native typing keeps
      # the referenced value's native type there (live-verified vs
      # ansible-playbook 2.19.11: `apt: name: "{{ pkg_list }}"` with a
      # real list var looks up the clean ELEMENTS - "No package
      # matching 'probe-pkg-one'" - never the repr text), so the
      # plugin wire carries the double-quoted JSON form this codebase
      # uses for containers everywhere else (set_fact's own
      # native_containers path, stringify_json_scalar). Rendering
      # whole-span containers as repr text instead forced every
      # list-param plugin to "repair" single-quoted repr back into a
      # real list - a repair that also swallowed values that merely
      # LOOK like a repr (a literal `name: "['a', 'b']"` string, or a
      # `{% if %}...{% else %}['a']{% endif %}` block's output - both
      # plain strings in Ansible, live-verified - the latter via
      # HanXHX.debian_bootstrap) into containers Ansible never
      # had.
      # set_fact (native_containers) keeps output:false for ALL its
      # params: Ansible keeps a set_fact: value NATIVELY typed -
      # a container expression stays a real dict/list, not display
      # text. Formatting it as output text here produced a
      # Python-repr STRING fact (buluma.ara_api's own
      # `ara_api_configuration: "{{ {ara_api_env: reconciled_configuration} }}"`
      # became the literal `{'default': {...}}` text, which its own
      # to_nice_yaml then quoted as a scalar and the app failed to
      # parse, round 190).
      stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param =
        task_param_families(key, value, module_name, uri_body_module, copy_content_module)
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, key, value, free_form: task.free_form_param?(key)) if task
      pair_final, substituted_value, native_typed = task_param_substitute_wrapped(key, value, substitutor, native_containers, module_name, task, params, stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param)
      return {key, substituted_value} if pair_final

      substituted_value = task_param_apply_sentinel_marks(value, substitutor, task, params, stripped_value, whole_single_span, substituted_value)
      substituted_value = task_param_apply_mode_rescue(key, value, substitutor, module_name, substituted_value)

      substituted_value = task_param_apply_omit_and_fact_marks(key, value, native_containers, task, params, whole_single_span, native_typed, substituted_value)
      return nil unless substituted_value

      rendered_key = task_param_rendered_key(key, substitutor, native_containers)
      task_param_record_fact_tags(value, substitutor, rendered_key, native_containers)
      {rendered_key, substituted_value}
    end

    # substitute_one_task_param's per-(module, key) dispatch table
    # (issue #3295 leftover): the early special cases, in their
    # exact inline order - the `_jinja_block_args` pass-through,
    # assert `that:` raw, then the mysql_query JSON-wire leaves.
    # Returns the {key, value} pair when a case fires, else nil.
    private def task_param_special_case(key : String, value : String, substitutor : VarSubstitutor, module_name : String?) : {String, String}?
      # The `_jinja_block_args` raw string (see parse_module_params's
      # marker comment) must reach expand_templated_args UNRENDERED:
      # substituting it here would inline-render its `{% %}` blocks and
      # erase exactly the block-contribution shape the executor's
      # finalization failure needs to inspect.
      if key == "_jinja_block_args"
        return {key, value}
      end
      # assert's `that:` is the one module argument Ansible does NOT
      # pre-render: its action plugin compiles each item as a raw
      # EXPRESSION (that's why `that: [a.b >= {{ x }}]` reaches
      # Ansible's "Template delimiters are not supported in
      # expressions" error instead of being rendered away first -
      # chriswayg.mailcow / rockandska.rabbitmq, rounds 1500413/
      # 1500208). Leaving it raw lets AssertActionPlugin run its own
      # delimiter rejection (ConditionalEvaluator.
      # template_delimiter_error) on text where the delimiters still
      # exist, then substitute per-item exactly as before - a bare
      # reference (no `{{ }}`) is untouched by this branch either way,
      # so the verified "Error while evaluating conditional: 'x' is
      # undefined" shape is unaffected.
      if module_name == "ansible.builtin.assert" && key == "that"
        return {key, value}
      end
      # mysql_query's positional_args:/named_args: JSON wire (see
      # parse_module_params) carries template LEAVES, and rendering the
      # container as flat output text would paste a bound value's own
      # quotes/commas/backslashes into the JSON unescaped and corrupt
      # the list (claranet.mariadb's looped DELETE with
      # `item.Host`-style bindings, issue #455). Decode, render
      # leaf-by-leaf the way Ansible templates each list element
      # individually, and re-encode - msg_leaf_rendered keeps a
      # whole-span leaf's native type, which pymysql binding wants too
      # (a YAML-int binding stays an unquoted SQL literal).
      if (module_name == "ansible.mysql.mysql_query" || module_name == "community.mysql.mysql_query") &&
         (key == "positional_args" || key == "named_args") &&
         (bound_container = json_container_value(value.strip))
        return {key, render_json_container_leaves(substitutor, bound_container).to_json}
      end
    end

    # substitute_one_task_param's whole-value container cases (issue
    # 3295 leftover): the fail/msg, uri-body and copy-content early
    # returns, in their exact inline order. Returns the wire pair when
    # one of them fired, nil to fall through to the generic path.
    private def task_param_container_wire(key : String, value : String, substitutor : VarSubstitutor, module_name : String?, stripped_value : String, uri_body_param : Bool, copy_content_param : Bool) : {String, String}?
      # fail's `msg:` keeps a literal list/dict so the action can put it
      # into result['msg'] verbatim (see parse_module_params's fail
      # branch), and Ansible templates such a container ELEMENT BY
      # ELEMENT: a whole-span `{{ expr }}` item keeps its native type
      # (`msg: ["x", "{{ 1 + 1 }}", "{{ false }}"]` fails with
      # {'msg': ['x', 2, False]}), a block-tag-only item becomes None,
      # mixed text its rendered string. The generic substitution below
      # renders the whole marked JSON as one template, which collapsed
      # every leaf to its TEXT ("['x', '2', 'False']"). Render the
      # leaves here and put the marker back for FailActionPlugin.
      if key == "msg" && module_name == "ansible.builtin.fail" &&
         (fail_msg_container = marked_json_container(stripped_value))
        return {key, Krikri::NON_STRING_PARAM_PREFIX + render_json_container_leaves(substitutor, fail_msg_container).to_json}
      end
      # A literal mapping/list uri body: Ansible templates each
      # mapping value natively before json.dumps, so a whole-span int
      # leaf stays an unquoted JSON number. Rendering the container
      # leaf-by-leaf preserves that, and the container marker lets
      # plugins/uri.cr apply json.dumps' own spacing/ensure_ascii
      # escaping; every other body_format still sees the previous
      # plain JSON text (BasePlugin demotes the marker) - issue #1489.
      if uri_body_param && (body_wire = json_container_param_wire(substitutor, stripped_value))
        return {key, body_wire}
      end
      # A literal mapping/list copy content takes the same per-leaf
      # rendering: ansible templates each mapping value before
      # copy.py's json.dumps, so `{{ n }}` stays an unquoted JSON
      # number (issue #1959).
      if copy_content_param && (content_wire = json_container_param_wire(substitutor, stripped_value))
        return {key, content_wire}
      end
    end

    # substitute_one_task_param's native-typed chain (issue #3295
    # leftover): the debug/assert msg container, the whole-span native
    # evaluation for the native-typed param families, and the
    # set_stats/uri/copy container re-wires, in their exact order.
    private def task_param_native_typed(key : String, substitutor : VarSubstitutor, native_containers : Bool, stripped_value : String, whole_single_span : Bool, native_msg_param : Bool, set_stats_data_param : Bool, uri_body_param : Bool, copy_content_param : Bool) : String?
      # inside the begin: native_typed_value's strict-undefined check must
      # get the same "Error while resolving value for '<key>'" wrapper
      native_typed = if native_msg_param && (msg_container = native_typed_msg_container(stripped_value))
                       # A parse-time literal list/dict msg (NATIVE_TYPED_PREFIX JSON
                       # from parse_module_params's debug/assert branches) renders its leaves
                       # HERE, per-leaf: Ansible templates each list item as its own
                       # string, so mixed-text items ("The OS is {{ os_arch }}") keep
                       # their surrounding literal text instead of being flattened
                       # into the comma-joined string the generic substitution below
                       # would produce (issue #7, zhan9san.java). Non-string leaves
                       # keep their native type; a failing leaf raises through the
                       # same rescue chain as every other msg shape.
                       render_debug_msg_container(substitutor, msg_container)
                     else
                       (native_containers || native_msg_param || set_stats_data_param || uri_body_param || copy_content_param) && whole_single_span ? native_typed_value(substitutor, stripped_value) : nil
                     end
      unless native_typed
        # A set_fact param whose parse-time wire is a JSON container
        # with template leaves (a dict-valued set_fact: stringify_value
        # encoded the Hash to JSON at parse time, leaves intact) keeps
        # its leaf TYPES the way ansible-core templates each mapping
        # value natively - `is_mariadb: "{{ item | regex_search('X')
        # is not none }}"` is a real bool in the fact, not the
        # "True"/"False" text the flat string substitution produces
        # (xolyu.mariadb round-1300026 "Define mariadb_version.").
        # Only whole-single-span leaves are natively typed here; any
        # other templated leaf (mixed text, block tags) falls back to
        # the flat substitution, which owns those shapes.
        native_typed = native_containers ? native_typed_container_value(substitutor, stripped_value) : nil
      end
      # set_stats' parse-time literal mapping rides the same
      # NATIVE_TYPED_PREFIX marker, so its templated leaves get the
      # per-leaf native typing too while the marker tells
      # execute_set_stats the argument really was a dict.
      if !native_typed && set_stats_data_param && stripped_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        native_typed = native_typed_marked_container_value(substitutor, stripped_value)
      end
      # A whole-span uri body keeps its container (per-leaf native
      # typing included), re-marked as a NON-STRING container so
      # BasePlugin still demotes it to the same plain JSON text for
      # every body_format except json. A whole-span STRING body stays
      # a str in Ansible (uri.py takes it verbatim), so it drops here
      # and takes the ordinary substitution.
      if uri_body_param && native_typed
        native_typed = json_container_param_wire(substitutor, native_typed)
      end
      # Same for a whole-span copy content: only a CONTAINER keeps the
      # marker. A str/None/bool result drops out here (nil) and takes
      # the ordinary substitution, so copy.py's str verbatim rule and
      # the explicit-null NONE_SENTINEL flow stay exactly as they were
      # (issue #1959).
      if copy_content_param && native_typed
        native_typed = json_container_param_wire(substitutor, native_typed)
      end
      native_typed
    end

    # substitute_one_task_param's generic substitution tail (issue
    # 3295 leftover): flat/container/block-tag rendering, the
    # block-tag boolean re-mark and the ini_file/sudoers scalar mark.
    # Runs inside the caller's begin/rescue so its failures keep the
    # same finalization wrapping.
    private def task_param_generic_substitution(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, task : Task?, params : Hash(String, String), stripped_value : String, whole_single_span : Bool, native_typed : String?, native_msg_param : Bool, set_stats_data_param : Bool, ini_values_param : Bool) : String
      # A MIXED value (literal text around the span) under
      # native_containers still renders to TEXT in real ansible-core -
      # native typing requires the whole value to be one span - so it
      # needs output:true's Python-repr container rendering
      # (`{{ p0 + [foo2] }}'` stores `['...']'`, not the JSON-compact
      # `["..."]'`; round 5250000, opsta.graylog's accumulated
      # graylog_search_config_paths set_fact). A whole-single-span
      # value keeps output:false in every module: its structured/
      # native handling owns the shape, and flipping it to text broke
      # the dict-shaped argsplat params (`args:` loops) that consume
      # the rendered span as structured data.
      #
      # ANSIBLE TYPES EVERY TASK PARAM THIS WAY, not just the families
      # above: a whole-span `{{ expr }}` keeps the expression's own
      # type wherever it appears, so an int/list/dict result reaches
      # the action plugin and the module as that value (live-verified
      # vs 2.21.6): `add_host: name: "{{ 42 }}"` dies in AddHost's
      # `host_name: str` field validation, `ping: data: "{{ ['a',
      # 'b'] }}"` reaches ping as a list its own argspec str()s to
      # "['a', 'b']", and `add_host: ansible_port: "{{ 2200 }}"` makes
      # the new host's var the int 2200. The text-only wire cannot
      # express any of that, so #whole_span_native_param_wire supplies
      # the wire form - but only for a render that could BE a
      # non-string's text: every other (overwhelmingly common) shape is
      # a str either way, and re-evaluating its expression here would
      # only cost a second templating pass.
      #
      # The same native typing applies to a block-tag template's SINGLE
      # output node (issue #2815, live-verified vs 2.21.6: `{% set l =
      # ['a', 'b'] %}{{ l }}` reaches debug as the list), so a value
      # carrying block tags asks for the chunk-typed wire and
      # block_tag_native_param_wire converts it into this param
      # family's wire form below.
      block_tag_value = value.includes?("{%") || value.includes?("{#")
      substituted_value = native_typed || substitutor.substitute(value, strict: true, output: !whole_single_span, native: native_containers || block_tag_value)
      if block_tag_value && !native_containers && !native_typed && (block_native = Krikri.native_typed_scalar(substituted_value))
        substituted_value = block_tag_native_param_wire(
          block_native, substituted_value, module_name, key,
          keep_marker: native_msg_param || set_stats_data_param)
      end
      if !native_typed && whole_single_span && !native_containers &&
         !ENGINE_WIRE_PARAM_KEYS.includes?(key) && !key.starts_with?('_') &&
         native_text_render?(substituted_value) &&
         !Krikri.probe_has_side_effecting_call?(value)
        if wire = whole_span_native_param_wire(substitutor, stripped_value, module_name, key)
          substituted_value = wire
        end
      end
      # A set_fact value rendered from a `{% %}` block tag can land on
      # exactly a boolean spelling ("yes", "True", "false", ...). Real
      # ansible 2.19 keeps the templated result a STR (type_debug ->
      # str) - its native typing only preserves the type of `{{ expr }}`
      # results, never block-tag output - so a later `when: that_fact`
      # fails with "Conditional result (True) was derived from value of
      # type 'str'. Conditionals must have a boolean result." (live-
      # verified). The legacy string-shape coercion in set_fact's coerce
      # would turn it into a real bool here and wrongly run the task;
      # re-marking it with NATIVE_TYPED_PREFIX + a JSON STRING makes
      # coerce's prefix decode keep it the string Ansible keeps.
      if native_containers && !native_typed && value.includes?("{%")
        stripped = substituted_value.strip
        if stripped.in?("true", "false", "True", "False", "yes", "no")
          substituted_value = Krikri::NATIVE_TYPED_PREFIX + substituted_value.to_json
        end
      end
      if ini_values_param && !substituted_value.starts_with?(Krikri::NON_STRING_PARAM_PREFIX) &&
         !substituted_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX) &&
         (value.includes?("{{") || value.includes?("{%") || value.includes?("{#"))
        substituted_value = Krikri::NON_STRING_PARAM_PREFIX + substituted_value.to_json
      end
      substituted_value
    end

    # substitute_one_task_param's post-render sentinel repairs (issue
    # 3295 leftover): the empty block-tag/None/`"[]"` wire marks.
    private def task_param_apply_sentinel_marks(value : String, substitutor : VarSubstitutor, task : Task?, params : Hash(String, String), stripped_value : String, whole_single_span : Bool, substituted_value : String) : String
      # A block-tag template (`{%`/`{#`) that renders to a literally
      # EMPTY string is an explicit NULL, not an empty-string value:
      # ansible-core's Jinja native-environment concat returns None
      # when the render produced no output parts at all, so such an
      # argument arrives at its action plugin as a genuine None (live-
      # verified against 2.21.6, where a debug msg read back as
      # `NoneType=None` from an empty for-loop, from a false if-block
      # and from a comment-only template alike). That is NOT the same
      # as an absent argument, which is why debug's `msg` default
      # never applies to one: debug over an empty loop prints
      # `ok: [host] => {}` on real - the result carries no msg key at
      # all - while this engine used to drop the argument and print
      # debug's "Hello world!" default (issue #1006).
      # copy's own restic-shaped `content:` (a `{% for %}` loop over an
      # empty list, hbjydev.restic) still fails its "src (or content)
      # is required" check because copy reads an explicit null content
      # as unset (see copy.cr#explicit_null_param?). A BARE
      # `{{ some_empty_string_var }}`, mixed text (`"prefix{{ e }}"`),
      # a literal `content: ""`, and even a bare `{{ '' }}` expression
      # all render to real empty strings and must keep behaving
      # exactly as before (verified live, all four shapes, same
      # ansible-core version) - so this rule is specific to block-tag
      # rendering, not "any empty value". Only the WHOLE-VALUE case is
      # treated this way, matching the OMIT_SENTINEL split immediately
      # below - a block tag that's only PART of a larger value and
      # happens to contribute nothing keeps the surrounding literal
      # text.
      if VariableSubstitutor::Rerender.zero_output_blank?(value, substituted_value)
        substituted_value = Krikri::NONE_SENTINEL
      end

      # A whole-span template whose rendered result is empty text is
      # ambiguous at this string layer: a real empty string and a real
      # Python None both render as "", yet Ansible keeps the two
      # natively apart and its own module argspecs treat them
      # differently - an explicit None fails every `type: list` param
      # with the generic NoneType-conversion message while an empty
      # string (and an omitted param) coerce to an empty list just fine
      # (live-verified against ansible-core 2.19.11 for all four of
      # yum/dnf's `type: list` params). Found via round 900905
      # officel.httpd: every loop item's `enablerepo: ~` default made
      # ansible-playbook fail the task while this engine installed
      # the packages anyway. The hand-rolled FilterEngine's
      # nil-as-undefined collapse hides the None behind
      # `item.enablerepo | default('')` (Jinja2's default filter
      # never triggers on a DEFINED None - live-verified), but the engine's
      # is Jinja2-faithful, so the structural re-resolution here sees
      # through it; evaluate_structured returns nil for a genuinely
      # undefined expression, which must NOT mark the param (only
      # strict-mode bare refs already raise for those, above). The
      # None-ness rides the string-only wire as NONE_SENTINEL, which
      # BasePlugin demotes back to "" for every plugin that never
      # consults explicit_null_param? - same pattern as OMIT_SENTINEL
      # directly above.
      if whole_single_span && substituted_value.empty?
        structured = whole_span_probe_structured(substitutor, stripped_value)
        substituted_value = Krikri::NONE_SENTINEL if structured && structured.raw.nil?
      end

      # The same strings-only-wire collapse one shape over: a whole-span
      # `{{ }}` that renders to the TEXT "[]" is either a real empty LIST
      # (`{{ empty_list_var }}` with the var `[]` - which the package
      # family no-ops, round 83246) or a STRING whose own content is
      # literally "[]" (`name: "{{ item }}"` over a with_items entry like
      # "{% if x %}apt-transport-https{% else %}[]{% endif %}",
      # wangsha.ansible_role_lynis round 29880205) - both arrive here as
      # the same wire text, and the JSON-bracket decode any list arg does
      # would read BOTH as an empty list. ansible-core keeps the two
      # apart natively: the str "[]" reaches the dnf backend whole and
      # fails the install with its own per-spec shape (msg "Failed to
      # install some of the specified packages", failures ["No package
      # [] available."], rc 1). Re-derive the span's STRUCTURED type
      # exactly like the None case above and mark a String result with
      # NON_STRING_PARAM_PREFIX, so BasePlugin hands it back to the
      # plugins that consult #non_string_param while every other consumer
      # (argspec validation, all plugins that never ask) sees the same
      # demoted plain "[]" text it always did.
      if whole_single_span && substituted_value == "[]"
        structured = whole_span_probe_structured(substitutor, stripped_value)
        substituted_value = Krikri::NON_STRING_PARAM_PREFIX + "[]".to_json if structured && structured.raw.is_a?(String)
      end

      substituted_value
    end

    # substitute_one_task_param's `mode:` octal rescue (issue #3295
    # leftover): a whole-span int mode re-formats to octal digits.
    private def task_param_apply_mode_rescue(key : String, value : String, substitutor : VarSubstitutor, module_name : String?, substituted_value : String) : String
      # `mode:` piped through a variable (`mode: "{{ redis_conf_mode
      # }}"`, geerlingguy.redis's own style) loses its octal-ness the
      # same way a *direct* unquoted `mode: 0770` literal does (see
      # playbook_parser.cr's own #parse_task_params octal-mode comment)
      # - Crystal's YAML parser already decimal-converted the variable's
      # defining `redis_conf_mode: 0640` at vars-file parse time,
      # so #substitute above just stringifies that decimal (Int64 416)
      # as "416" verbatim. Ansible's own file module hits the
      # exact same decimal-rendered string internally, but recovers the
      # original octal digits because its `mode:` argspec is `type:
      # raw` - a *bare* single `{{ }}` template preserves the
      # variable's native Python int type instead of stringifying, and
      # the module's own `set_fs_attributes_if_different` explicitly
      # reformats an int mode via `'%04o' % mode` before ever comparing
      # or applying it. Re-derive the same octal digit text here,
      # narrowly scoped to key == "mode" (matching the parse-time fix's
      # own scope) rather than generally preserving native types for
      # every param, since only mode: has this real-Ansible-specific
      # int -> octal-string reinterpretation. rjust(4, '0') mirrors
      # `'%04o'`'s own minimum-width padding exactly ("640" from
      # 0640's decimal 416, "2770" from 02770's decimal 1528).
      #
      # This used to keep the int's plain decimal digits when they
      # already LOOKED like a valid octal mode (`\A[0-7]{3,4}\z`), to
      # protect set_fact-decimal-coerced mode strings ("1777" -> int
      # 1777 -> reformatted to "3361") - but that heuristic misfires on
      # exactly the most common YAML-octal modes, whose decimal values
      # coincidentally have octal-only digits: 0640 -> 416, 0644 ->
      # 420, 0777 -> 511. geerlingguy.redis's own `mode: "{{
      # redis_conf_mode }}"` (0640) applied as octal 416 instead, then
      # never converged against redis-server's own postinst chmod 640 -
      # changed: true on every warm run. The escape is gone because its
      # other side is now fixed at the root: set_fact's coerce no
      # longer decimal-coerces octal-mode-shaped strings into ints at
      # all (see plugins/set_fact.cr - Ansible's native typing
      # keeps a string-sourced fact a string), so every Int64 arriving
      # here is a genuine YAML-octal-derived int and to_s(8) always
      # round-trips the original octal digits.
      # Same argspec gate as the parse-time rescue: only a raw-typed
      # (permission-style) `mode:` option gets the octal reformat -
      # async_status's str-typed choices `mode` keeps the int's decimal
      # text, matching real ansible's invalid-choice message
      # ("got: 36", issue #759). A task with no resolvable module name
      # (or a module the argspec table doesn't know) keeps the old
      # always-convert behavior.
      if key == "mode" && templated_mode_octal_rescue_applies?(module_name)
        stripped = value.strip
        if VariableSubstitutor::Rerender.whole_span_exact?(stripped)
          # The structured (memoized) whole-span evaluation first: with
          # native typing, a vars entry like `m_int: "{{ 420 }}"` now
          # resolves to the INT 420 (ansible-core keeps the
          # expression's type), and the int -> octal reformat below needs
          # that int - live-verified vs 2.19.11 that `mode: "{{ 420 }}"
          # applies 0644, while the pre-native-typing string "420" was
          # applied as octal digits (mode 0o420). The raw lookup stays as
          # the fallback for anything the structured path doesn't cover
          # (a var whose stored value is already a YAML int).
          native = VariableSubstitutor::Rerender.whole_span_structured(substitutor.vars, stripped) ||
                   VariableSubstitutor::VariableLookup.new(substitutor.vars).resolve(VarSubstitutor.whole_span_expression(stripped))
          if native && (raw = native.raw).is_a?(Int64)
            substituted_value = raw.to_s(8).rjust(4, '0')
          end
        end
      end
      substituted_value
    end

    # substitute_one_task_param's omit handling and set_fact text
    # re-mark (issue #3295 leftover). Returns nil when the whole value
    # is the omit sentinel (the param drops out).
    private def task_param_apply_omit_and_fact_marks(key : String, value : String, native_containers : Bool, task : Task?, params : Hash(String, String), whole_single_span : Bool, native_typed : String?, substituted_value : String) : String?
      # A whole member of a flat scalar LIST argument drops out of the
      # list the same way as a parameter whose whole value is omit
      # (ansible's _finalize_list skips an Omit entry), so the
      # comma-joined wire must lose the member too: leaving the
      # separator behind hands a module whose option is `type: list`
      # Python's own empty split member - a member real never had (the
      # `find: paths: [/tmp, "{{ omit }}"]` warning in issue #2906).
      # Only a literal list takes this - the parse-time member record
      # is what tells it apart from a STRING argument carrying the
      # identical comma-joined text, which keeps real's empty split
      # member. A one-member list is the shape that MUST be handled
      # before the whole-value drop below: its wire is that member's
      # own template, so the substitution can equal the omit sentinel
      # while the argument itself is a present empty LIST. A list whose
      # every member went is the empty list, the same wire a literal
      # `[]` uses.
      if substituted_value.includes?(OMIT_SENTINEL) && literal_list_members(task, key, params)
        parts = substituted_value.split(',', remove_empty: false)
        kept = parts.reject { |part| part == OMIT_SENTINEL }
        if kept.size < parts.size
          substituted_value = kept.empty? ? "[]" : kept.join(",")
        end
      end

      # `{{ ... | default(omit) }}` (Ansible's magic variable for
      # dropping a parameter entirely rather than giving it any real
      # value - see OMIT_SENTINEL) - skip the key altogether instead of
      # sending the plugin a literal sentinel string as the param value.
      return nil if substituted_value == OMIT_SENTINEL

      # An omit that is only PART of a larger value cannot drop the
      # parameter - Ansible renders it as nothing and keeps the
      # rest (verified against ansible-core 2.19.4: with `v_omit: "{{
      # never_set | default(omit) }}"`, `msg: "[{{ v_omit }}]"` prints
      # "[]"). This engine used to emit its own raw sentinel text
      # there, so `__crystal_ansible_omit__` reached the module - and
      # a user's log, config file or command line - as if it were
      # real content.
      #
      # Deliberately AFTER the whole-value check above: mapping the
      # sentinel to "" first would turn "the whole param is omit" into
      # "the param is the empty string", which is the opposite of what
      # omit exists to do.
      substituted_value = strip_omit_sentinel(substituted_value)

      # A set_fact value that is a MULTI-node `{{ }}` template - two or
      # more spans (`"{{ 1 }}{{ 2 }}"`), literal text beside a span
      # (`"pre {{ 1 }}"`) or whitespace around one (`" {{ 12 }} "`) -
      # renders TEXT, and ansible's native typing keeps that text a str:
      # AnsibleEnvironment.concat joins every 2+-node render into a
      # plain str (`_internal/_templating/_jinja_bits.py`). set_fact's
      # legacy string-shape coercion re-inferred a type from the joined
      # text instead, so `"{{ 1 }}{{ 2 }}"` stored the int 12 where real
      # stores the str "12", `"{{ '{' }}{{ '}' }}"` a dict,
      # `"{{ 1.5 }}{{ 2 }}"` the float 1.52 and `" {{ 12 }} "` the int
      # 12 (issue #2648, live-verified vs 2.21.6; the same class #1686
      # fixed for block-tag output). Re-marking the rendered text as a
      # JSON STRING under the NATIVE_TYPED_PREFIX the whole-span path
      # already uses makes coerce's prefix decode keep the string
      # Ansible keeps. Values carrying `{%`/`{#` never reach here
      # unmarked (see native_typed_block_tag_value, which already typed
      # them), the empty-render NONE_SENTINEL case above owns its own
      # None flow, and a whole-single-span value's shape is
      # native_typed's to decide.
      #
      # Known corner: concat DROPS a None node, so `"{{ none }}{{ 5 }}"`
      # is the int 5 on real (one node left, no literal text to join it
      # with). A `{{ }}`-only value is never node-captured here (it takes
      # the span-by-span path, not the renderer's), so that shape keeps
      # the joined text's str - never a value a playbook builds on
      # purpose, and the alternative (re-rendering the text to count its
      # nodes) would run a side-effecting lookup twice.
      # The free-form args sentinels are not fact values: their text is
      # parsed into key=value params afterwards (parse_kv), so marking it
      # would put the prefix in a KEY (`set_fact: "{{ k }}={{ 'v' }}"`
      # became fact name `native:"k`).
      if native_containers && !native_typed && !whole_single_span &&
         !ENGINE_WIRE_PARAM_KEYS.includes?(key) &&
         value.includes?("{{") && substituted_value != Krikri::NONE_SENTINEL &&
         !substituted_value.starts_with?(Krikri::NATIVE_TYPED_PREFIX)
        substituted_value = Krikri::NATIVE_TYPED_PREFIX + substituted_value.to_json
      end
      substituted_value
    end

    # substitute_one_task_param's rendered-key computation (issue
    # 3295 leftover): the varname-key native re-mark shapes.
    # Returns the rendered key.
    private def task_param_rendered_key(key : String, substitutor : VarSubstitutor, native_containers : Bool) : String
      # A set_fact key templated to a non-string (`"{{ 1 }}"` /
      # `"{{ true }}"` / `"{{ none }}"`) re-marks HERE, after rendering:
      # substitute() returns the flat text ("1"/"True"/""), which is
      # indistinguishable from a string key of the same spelling, so
      # the whole-span structured value's native type rides the
      # substituted result as a VARNAME_KEY_TYPE_PREFIX key - the same
      # marker the parser puts on a literal non-string YAML key - and
      # SetFactActionPlugin's validate_variable_name refusal can name
      # the type real names (issue #2673; a mixed text key stays a
      # string, exactly as real's native typing keeps it). A literal
      # marked key has no template, so its marker passes through.
      rendered_key = if (native_key = Krikri.varname_key_native(key))
                       substituted_key = substitutor.substitute(key)
                       Krikri.varname_key_marked(Krikri.varname_key_text(substituted_key), native_key)
                     elsif native_containers && VariableSubstitutor::Rerender.whole_span_exact?(key)
                       structured_key = VariableSubstitutor::Rerender.whole_span_structured(substitutor.vars, key)
                       if structured_key && !structured_key.raw.is_a?(String)
                         text = substitutor.substitute(key)
                         Krikri.varname_key_marked(Krikri.varname_key_text(text), structured_key, key)
                       else
                         substitutor.substitute(key)
                       end
                     else
                       substitutor.substitute(key)
                     end
      rendered_key
    end

    # substitute_one_task_param's set_fact tagged-name records (issue
    # 3295 leftover): the vars-dict/default-fact/tagged-paths writes
    # for the rendered key.
    private def task_param_record_fact_tags(value : String, substitutor : VarSubstitutor, rendered_key : String, native_containers : Bool) : Nil
      # set_fact stores the VALUE a `vars`-dict read produced, and that
      # object still carries ansible-core's _DEPRECATE_VARS tag - so a
      # later template read of the stored fact warns again. Record (or
      # clear) it on the name this param names (see
      # VarSubstitutor#set_vars_dict_tagged_name).
      if native_containers
        VarSubstitutor.set_vars_dict_tagged_name(substitutor.host_name, rendered_key,
          VarSubstitutor.vars_dict_tagged_value?(value, substitutor))
        # The write's own scope decides whether a `base | default(<fact>)`
        # took its fallback - see
        # VarSubstitutor#set_fact_default_fact_tagged_value?.
        VarSubstitutor.set_set_fact_default_fact_tagged(substitutor.host_name, rendered_key,
          VarSubstitutor.set_fact_default_fact_tagged_value?(value, substitutor.vars))
        # set_fact stores the OBJECT a deprecated fact read produced, so
        # where such a value sits inside the stored one decides every later
        # read that reaches it (VarSubstitutor#set_fact_tagged_paths).
        VarSubstitutor.record_set_fact_tagged_paths(substitutor.host_name, rendered_key,
          VarSubstitutor.set_fact_tagged_paths(value, substitutor.vars))
      end
    end

    # substitute_one_task_param's param-family classification (issue
    # #3295 leftover): stripped value, whole-span verdict and the
    # native-msg/set_stats/uri/copy/ini param predicates, verbatim.
    # The fiber current-param registration stays in the caller,
    # whose ensure pops it (see the comment there).
    private def task_param_families(key : String, value : String, module_name : String?, uri_body_module : Bool, copy_content_module : Bool) : {String, Bool, Bool, Bool, Bool, Bool, Bool}
      stripped_value = value.strip
      # Rerender.whole_span_top_level? owns both halves of the verdict: the
      # quote-aware span count (a nested `'{{ var }}'` string literal is
      # one span, the double-templated lookup idiom of rhaamo.snmpd round
      # 5460199 - treating that param as mixed text cost it the
      # native-typed container on the plugin wire, apt getting the
      # Python-repr text where ansible-core passes the real list) and
      # Jinja's single trailing-newline strip. Whitespace around the span
      # is literal TEXT to Ansible - a second TemplateData node, which
      # keeps the value a str (see Rerender.whole_span_exact?) - so the
      # decision reads the param's value with that whitespace still on it:
      # buluma.victoriametrics' `victoriametrics_version2: "{{ ... }} "`
      # keeps its trailing space in ansible's debug output and lost it
      # here (issue #2272). A trailing NEWLINE is not such text - Jinja's
      # lexer drops it - which is what a `|` block-scalar fact's
      # multi-line template ends with (issue #2317).
      whole_single_span = VariableSubstitutor::Rerender.whole_span_top_level?(value)
      # set_fact whole-single-span values are evaluated STRUCTURALLY, once,
      # to keep the expression's native type (see NATIVE_TYPED_PREFIX's
      # comment below). Evaluating first and skipping the string
      # substitution when it succeeds keeps side-effecting expressions
      # (`lookup('pipe', ...)`, now(), random) to exactly ONE run, like
      # Ansible - evaluating twice ran a pipe lookup twice and
      # stored the second run's output. Undefined/None/omit results fall
      # back to the plain substitution, which owns the strict-undefined
      # error and the NONE/OMIT sentinel flows.
      # While finalizing THIS param, register its (task, key) on the
      # current fiber so the evaluator can originate the "Jinja
      # constant strings should not contain embedded templates"
      # warning at the param's value position (issue #259) - ansible
      # inherits the templated value's Origin onto its embedded
      # lookup-arg constants, and the evaluator has no task context of
      # its own. Popping in the begin's ensure keeps the stack
      # consistent through the strict-undefined rescues too.
      # debug's msg and assert's fail_msg/msg/success_msg ride Ansible's
      # action into result['msg'] VERBATIM, so their container/native
      # values must keep their type across this strings-only wire - the
      # same whole-span structural typing set_fact (native_containers)
      # gets, and the same per-leaf container rendering the parse-time
      # literal marking (parse_module_params's debug/assert branches)
      # asks for.
      native_msg_param = (key == "msg" && module_name == DEBUG_MODULE_FQCN) ||
                         (module_name == "ansible.builtin.assert" && key.in?({"fail_msg", "msg", "success_msg"}))
      # set_stats' `data` is the one module-looking argument Ansible
      # templates natively before its ACTION plugin inspects the type:
      # `data: "{{ a_dict }}"` stays a dict, `data: "{{ a_string }}"`
      # stays a string its own dict-shape check rejects, and a literal
      # mapping keeps its dict-ness (the parser marks it
      # NATIVE_TYPED_PREFIX - see parse_module_params) even though a
      # string that merely looks like JSON reaches the same wire
      # (issue #1242).
      set_stats_data_param = key == "data" && module_name.try(&.ends_with?("set_stats")) == true
      # uri's `body:` is the same shape: Ansible's templating keeps a
      # whole-span container native, and uri.py's json.dumps (not the
      # param wire's compact text) decides the bytes for body_format:
      # json - see #json_container_param_wire (issue #1489).
      uri_body_param = uri_body_module && key == "body"
      # copy.py's own `isinstance(content, dict) or isinstance(content,
      # list)` branch serializes a whole-span container content the same
      # way (issue #1959).
      copy_content_param = copy_content_module && key == "content"
      # community.general.ini_file's values: is type=list: a templated
      # whole-span expression that renders a STRING goes through
      # check_type_list's comma split (a string '["a"]' is ONE value),
      # while an expression that yields a list must stay an array. The
      # list-result path already rides a NON_STRING marker; mark the
      # string-result path as a scalar so the plugin can tell the two
      # apart instead of JSON-parsing a rendered string.
      ini_values_param = ((module_name == "community.general.ini_file" || module_name == "ini_file") && key == "values") ||
                         ((module_name == "community.general.sudoers" || module_name == "sudoers") && key == "commands")
      {stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param, ini_values_param}
    end

    # substitute_one_task_param's wrapped substitution (issue #3295
    # leftover): the container-wire early returns, native-typed
    # chain, generic substitution and the full finalization rescue
    # ladder, verbatim. The caller registers the current-param fiber
    # context before calling; the ensure here pops it.
    private def task_param_substitute_wrapped(key : String, value : String, substitutor : VarSubstitutor, native_containers : Bool, module_name : String?, task : Task?, params : Hash(String, String), stripped_value : String, whole_single_span : Bool, native_msg_param : Bool, set_stats_data_param : Bool, uri_body_param : Bool, copy_content_param : Bool, ini_values_param : Bool) : {Bool, String, String?}
      begin
        if pair = task_param_container_wire(key, value, substitutor, module_name, stripped_value, uri_body_param, copy_content_param)
          return {true, pair[1], nil}
        end
        # inside the begin: native_typed_value's strict-undefined check must
        # get the same "Error while resolving value for '<key>'" wrapper
        native_typed = task_param_native_typed(key, substitutor, native_containers, stripped_value, whole_single_span, native_msg_param, set_stats_data_param, uri_body_param, copy_content_param)
        # A literal mapping/list arg the parser marked as a CONTAINER
        # (NON_STRING_PARAM_PREFIX + JSON - see parse_module_params'
        # Hash and dict-member-list branches) still carries UNRENDERED
        # template leaves, and ansible-core templates such an argument
        # value by value: each leaf is its own template, and a
        # whole-span leaf keeps the expression's native type. Running
        # the JSON text through one flat substitution instead pastes a
        # leaf's rendered quotes or newlines into the JSON unescaped,
        # so the plugin receives an undecodable str and reports
        # "argument '<key>' is of type str and we were unable to convert
        # to dict" (ageres210784.ansible_gitlab's compose definition
        # with a multi-line GITLAB_OMNIBUS_CONFIG, issue #2882). Render
        # the leaves and re-encode under the same marker; a container
        # with no template span keeps its original wire text untouched.
        if !native_typed && (container = Krikri.non_string_scalar(stripped_value)) &&
           (container.raw.is_a?(Hash) || container.raw.is_a?(Array)) &&
           (stripped_value.includes?("{{") || stripped_value.includes?("{%") || stripped_value.includes?("{#"))
          return {true, Krikri::NON_STRING_PARAM_PREFIX + render_json_container_leaves(substitutor, container).to_json, native_typed}
        end
        {false, task_param_generic_substitution(key, value, substitutor, native_containers, module_name, task, params, stripped_value, whole_single_span, native_typed, native_msg_param, set_stats_data_param, ini_values_param), native_typed}
      rescue e : UndefinedVariableError
        # ansible-core 2.19 wraps every undefined module-arg
        # reference with the param it failed on: the task's fatal msg
        # reads "Task failed: Finalization of task args for 'MOD'
        # failed: Error while resolving value for 'KEY': 'var' is
        # undefined" (live-verified). The KEY context is added here, at
        # the only place that knows it; the caller's
        # finalize_args_failure_message adds the Finalization wrapper.
        raise e if e.value_resolution_wrapped?
        # Real ansible-core 2.19.11 wraps an operator TypeError as
        # "Error rendering template: ..." inside the finalization chain
        # but leaves an undefined name bare - the exception type carries
        # the distinction, not the call path.
        detail = e.is_a?(PlusMinusOperandError) ? e.template_text : e.message.to_s
        raise resolving_value_error(key, detail, e)
      rescue e : VariableSubstitutor::FilterEngine::FilterFailureError
        # The filter was FOUND and dispatched - ansible-core 2.19 only
        # words the failure "Syntax error in template: No filter named
        # 'x'." when it cannot RESOLVE the name; a filter that raised
        # mid-run fails the task with its own error and no syntax-error
        # prefix ("Error while resolving value for 'xrt_package_path':
        # The filter plugin 'xrt_latest' failed: No XRT version found
        # for this OS", live-verified vs 2.19, Accelize.aws_fpga).
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
        raise resolving_value_error(key, TemplateSyntaxErrorText.wrap(e.message.to_s), e)
      rescue e : VariableSubstitutor::UnknownTestError
        raise resolving_value_error(key, TemplateSyntaxErrorText.wrap(e.message.to_s), e)
      rescue e : VariableSubstitutor::TemplateSyntaxError
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : Krikri::PipeLookupError | Krikri::FirstFoundLookupError | Krikri::PythonLookupRunner::LookupError | FilterPluginError | TestPluginError | VariableSubstitutor::TemplateRecursionError
        # Lookup/filter/test-plugin failures and a mutual-template
        # recursion that reaches arg finalization ride the same
        # finalization chain - Ansible 2.19.11 fails the task with "Task
        # failed: Finalization of task args for 'MOD' failed: Error while
        # resolving value for 'KEY': <error>" (live-verified for each
        # shape), never the bare "Action failed" chain a non-wrapped
        # raise fell into.
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : VarSubstitutor::UndecryptableVaultError
        # An undecryptable vault reference fails the same finalization
        # chain, and real 2.19 wraps the failed template itself as
        # "Error rendering template:" regardless of whether the arg is
        # a scalar or a container (live-verified 2.19.11, both shapes).
        raise resolving_value_error(key, "Error rendering template: #{e.message}", e)
      rescue e : KrikriJinja::TemplateError
        # A `+`/`-` TypeError or a `/`/`//`/`%` ZeroDivisionError that
        # fell through to krikri-jinja's own evaluator fails the same
        # finalization chain - ansible-core words both through "Error
        # rendering template: <msg>" (live-verified vs 2.21.6, OT-012),
        # so wrap the recognized arithmetic shapes, else keep the
        # engine's own text.
        if PlusMinusOperandError.zero_division_message?(e.raw_message)
          raise resolving_value_error(key, "Error rendering template: #{e.raw_message}", e)
        end
        if py = PlusMinusOperandError.from_engine_message(e.raw_message)
          raise resolving_value_error(key, py.template_text, e)
        end
        # A `{% %}` block-tag value that reached a failing TEST plugin
        # (`{% if x is version(y, 'lt') %}true{% endif %}`) arrives here
        # with the engine's own wrapper. Real ansible fails the task
        # through the arg-finalization chain, four stanzas, the last
        # being the cause alone with no Origin - identical to a `{{ }}`
        # test failure (issue #2439, hampusstrom.headscale, live-
        # verified vs 2.21.6). Raising the typed error (not the
        # TemplateError) keeps resolving_value_error from attaching a
        # span, so the block stays four stanzas instead of gaining a
        # container split.
        if detail = TestPluginError.executed_detail(e.raw_message)
          raise resolving_value_error(key, detail, TestPluginError.new(detail))
        end
        raise e
      rescue e : ConditionalEvaluator::OrderingTypeError | VariableSubstitutor::ComparisonTypeError
        # An ordering comparison (`<`, `<=`, `>`, `>=`) between a string
        # and a number is Python's TypeError, and real ansible-core
        # 2.19.11 wraps every such render failure as "Error rendering
        # template: <msg>" inside the arg-finalization chain - e.g.
        # PeterMosmans.ansible-role-letsencrypt's
        # `ansible_distribution_version|int >= '14.04'`:
        #
        #   Task failed: Finalization of task args for
        #   'ansible.builtin.set_fact' failed: Error while resolving
        #   value for 'virtual_env': Error rendering template: '>=' not
        #   supported between instances of 'int' and 'str'
        #
        # (live-verified 2.19.11, both operand orders). These classes
        # are not UndefinedVariableErrors, so without this clause they
        # escaped the finalization ladder entirely and the task failed
        # with the bare TypeError text alone.
        raise resolving_value_error(key, "Error rendering template: #{e.message}", e)
      rescue e : Krikri::LookupPluginError
        # Typed lookup failures ("The lookup plugin 'file' failed: ...",
        # issue #3301A): route by exception type, not by message text, so
        # a wording change in a lookup plugin cannot silently change
        # which failure shape the task gets. Pipe/first_found/python
        # lookup errors are already handled by the clause above.
        raise resolving_value_error(key, e.message.to_s, e)
      rescue e : Exception
        raise e
      ensure
        VarSubstitutor.pop_current_task_param if task
      end
    end

    # The msg Ansible produces when a task-arg templating failure
    # (strict-undefined during module-arg finalization) fails the task -
    # NOT the bare inner error text. Real wraps every
    # AnsibleUndefinedVariable with "The task includes an option with an
    # undefined variable. The error was: <text>. <text>" (the doubled
    # copy is Ansible's own message+orig_exc concatenation), then appends
    # its AnsibleError-obj context: the offending task's source location
    # from the playbook YAML and the surrounding lines with a caret.
    # Live-captured from ansible-core 2.14 (podman-diff
    # set_fact_edge_cases S1):
    #
    #   "The task includes an option with an undefined variable. The
    #   error was: 'undefined_source_var' is undefined.
    #   'undefined_source_var' is undefined\n\nThe error appears to be
    #   in '/work/case.yml': line 10, column 7, but may\nbe elsewhere in
    #   the file depending on the exact syntax problem.\n\nThe offending
    #   line appears to be:\n\n  tasks:\n    - name: \"S1 ...\"\n      ^ here\n"
    #
    # The location block is best-effort: the parser doesn't track
    # per-task source positions, so the task is located by scanning the
    # Expands a `_templated_args` param (see playbook_parser.cr's
    # whole-args-template branch, calvinbui.ansible_apt's
    # `apt: "{{ item }}"`): the value has already been substituted
    # (native whole-span rendering carries the double-quoted JSON form),
    # so a dict render becomes the module's real params and anything
    # else falls back to free-form k=v parsing - Ansible's own
    # post-template dispatch for a string args value. The sentinel key
    # never reaches the plugin (every plugin's validation now ignores
    # `_`-prefixed keys anyway).
    private def expand_templated_args(params : Hash(String, String), substitutor : VarSubstitutor, task : Task? = nil) : Hash(String, String)
      raw = params.delete("_templated_args")
      templated_warns = params.delete("_argsplat_warn")
      # The `{% ... %}`/`{# ... #}` string-args marker (see
      # parse_module_params's marker comment) warns through the SAME
      # once-per-task-occurrence argsplat machinery as the `{{ }}`
      # sentinel, while leaving the value's own resolution untouched -
      # Ansible's TaskArgsFinalizer warns for both delimiter families
      # (is_possibly_all_template) before anything about the rendered
      # value is known.
      block_marker = params.delete("_argsplat_block_marker")
      jinja_block_args = params.delete("_jinja_block_args")
      # The `{{ }}` sentinel warns when the parser's `_argsplat_warn` marker
      # says parse_kv left free-form text on the UNRENDERED string (a
      # key=value-only string parses to a plain dict and never warns); the
      # `{% %}`/`{# #}` markers warn unconditionally. See the
      # emit_argsplat_warning doc below for the real trigger.
      emit_argsplat_warning(task) if task && ((raw && templated_warns) || block_marker || jinja_block_args)
      # An unquoted `{%`-starting token made Ansible finalize the WHOLE
      # free-form string as one Jinja template (see parse_module_params's
      # `_jinja_block_args` marker comment). The rendered text is not a
      # dict, so Ansible's finalizer fails the task before the module runs -
      # including in check mode - per host and per loop item, exactly where
      # this method runs. The type name is observed Ansible behaviour
      # (2.19.11): 'NoneType' when no `{% %}` block contributed any output
      # (all blocks false or empty - the rendered args resolve to nothing),
      # 'str' when at least one block produced text. The whole string is
      # rendered first like Ansible's single-template render (surfacing the
      # k=v text's own `{{ }}` spans and any block syntax error), then the
      # top-level block constructs decide the contribution - reusing the
      # same substitutor every other task param renders through, so a true
      # block's undefined reference fails with the same strict-undefined
      # finalization error.
      if jinja_block_args
        substitutor.substitute(jinja_block_args, strict: true)
        contributed = PlaybookParser.jinja_block_constructs(jinja_block_args).any? do |construct|
          rendered = substitutor.substitute(construct, strict: true)
          !(rendered.strip.empty? || rendered == OMIT_SENTINEL)
        end
        raise UndefinedVariableError.new("Task args must resolve to a 'dict' not '#{contributed ? "str" : "NoneType"}'.")
      end
      return params unless raw
      rendered = raw.strip
      expanded = params.dup
      json = begin
        JSON.parse(rendered)
      rescue JSON::ParseException | ArgumentError
        nil
      end
      if json && json.as_h?
        json.as_h.each do |key, value|
          expanded[key] = value.as_s? ? value.as_s : value.to_json
        end
      else
        kv, leftover = PlaybookParser.parse_inline_kv_params_public(rendered)
        kv.each { |key, value| expanded[key] = value }
        expanded["_raw_params"] = leftover if leftover
      end
      expanded
    end

    # ansible-core 2.19.11's warning for a task whose module args are
    # a single all-template string (`copy: "{{ some_dict }}"`, live-
    # verified against 2.19.11):
    #
    #   [WARNING]: Using a template for task args is unsafe in some
    #   situations (see https://docs.ansible.com/ansible/devel/reference_appendices/faq.html#argsplat-unsafe).
    #   Origin: <file>:<line>:<col>
    #
    # Its trigger (ansible-core's post_validate + ansible-core's
    # TaskArgsFinalizer) is NOT "the value
    # renders to a dict": ansible only puts a bare STRING layer into
    # the finalizer when its parse_kv split of the string args leaves
    # free-form text (an `_raw_params` value - tokens with no `=`);
    # a key=value-only string parses to a plain dict and prints no
    # warning (live-verified vs 2.19.11: `set_fact: "{{ x }}={{ 'v' }}"`
    # is silent while `debug: "{{ d }}"` warns). Modules that DO take
    # free-form params (`command:`/`shell:`/`script:`/`raw:`, see
    # module_registry.cr's RAW_COMMAND_MODULES) never reach that
    # string layer at all. krikri's `{{ }}` sentinel warns only when the
    # parser's `_argsplat_warn` marker (the parse_kv leftover of the
    # unrendered string) is set, since the executor only ever sees the
    # rendered value. Gated on INJECT_FACTS_AS_VARS upstream; that is
    # true by default and krikri does not model the knob.
    #
    # Live-verified print counts: ONE per task occurrence however many
    # hosts it runs on and however many loop items it has (real dedups by
    # the task's own finalization, which is cached per host and the
    # warning is keyed off the same object) - so the rendered text, which
    # carries the Origin position, is the dedup key. It is NOT printed
    # for a when:-skipped task (finalization never runs) and NOT
    # suppressed by `no_log:` (which only censors the task's result).
    @@argsplat_warning_seen = Set(String).new

    private def emit_argsplat_warning(task : Task) : Nil
      text = argsplat_warning_text(task)
      return if text.empty?
      return unless @@argsplat_warning_seen.add?(text)
      STDERR.puts text
    end

    # Best-effort Origin for the argsplat warning: the position ansible
    # gives the whole-string args scalar itself - its first character, so
    # the opening quote for a quoted value (`      ansible.builtin.copy:
    # "{{ d }}"`, 6 spaces, reports column 29, the quote's column, for
    # both double and single quotes). When the scalar sits on a line of
    # its own after the module key (nothing follows the colon), ansible's
    # caret moves to that value line instead - live-verified against
    # 2.19.11 with `  htpasswd:` + `    "{{ item }}"` reporting Origin
    # 5:5 (issue #292's real calvinbui.ansible_htpasswd role task). A
    # folded value (`module: >`) never triggers the warning at all (its
    # trailing newline keeps the string from both starting AND ending
    # with the delimiters; the stripped `>-` variant errors upstream as
    # "does not support raw params" before finalization runs).
    private def argsplat_warning_text(task : Task) : String
      path = task.source_file
      return "" unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      mod_idx, mod_col = module_key_position(lines, task) || return ""
      _, column = free_form_value_position(lines, mod_idx, task.action_name || task.module_name) || {mod_idx, mod_col}
      line_num = mod_idx
      line = lines[mod_idx]
      colon = module_key_colon_on_line(line, task.action_name || task.module_name) || return ""
      rest = line[(colon + 1)..]
      if block_value_only_after_colon?(rest)
        next_idx = (mod_idx + 1...lines.size).find { |idx| !lines[idx].strip.empty? }
        if next_idx
          line_num = next_idx
          next_line = lines[next_idx]
          column = next_line.size - next_line.lstrip.size + 1
        end
      end

      String.build do |io|
        io << "[WARNING]: Using a template for task args is unsafe in some situations (see https://docs.ansible.com/ansible/devel/reference_appendices/faq.html#argsplat-unsafe).\n"
        io << origin_context_block(path, lines, line_num + 1, column)
        io << "\n"
      end
    end

    # A block-style scalar value: the module key's line ends at the colon
    # or at a trailing YAML comment (a `#` only opens a comment after
    # whitespace), so the string args start on the next content line
    # instead of inline after `<module>:`.
    private def block_value_only_after_colon?(after_colon : String) : Bool
      stripped = after_colon.lstrip
      stripped.empty? || (stripped.size < after_colon.size && stripped.starts_with?("#"))
    end

    # ansible-core 2.19's task-arg undefined-variable failure
    # (live-captured from 2.19.11, replacing the 2.14-era "The task
    # includes an option with an undefined variable ..." wording): the
    # fatal msg is
    #
    #   "Task failed: Finalization of task args for '<module>' failed:
    #    Error while resolving value for '<key>': '<var>' is undefined"
    #
    # and BEFORE the fatal line Ansible prints an `[ERROR]:` chain block
    # (see emit_finalization_error_block). Non-undefined errors (lookup
    # failures etc.) and already-wrapped environment:/name: keyword
    # errors keep their own real-verified wording.
    private def finalize_args_failure_message(ex : Exception, task : Task) : String
      msg = ex.message || "Failed to resolve task arguments"
      return msg unless ex.is_a?(UndefinedVariableError)
      return msg if msg.starts_with?(KeywordMessage.middle_prefix) || msg.starts_with?("Task failed:")
      msg = msg.sub("Error while resolving value for 'cmd':", "Error while resolving value for '_raw_params':") if free_form_raw_command?(task)
      # include_vars's other args live under 'file' in krikri, but the
      # free-form path Ansible reports as '_raw_params' (issue #230).
      msg = msg.sub("Error while resolving value for 'file':", "Error while resolving value for '_raw_params':") if free_form_include_vars?(task)

      "Task failed: Finalization of task args for '#{finalization_module_name(task)}' failed: #{msg}"
    end

    # The failed result for a task-arg finalization failure: `debug` (which
    # templates its own msg inside the action plugin) fails with no `changed`
    # key; every other module - action-only ones like fail/assert/set_fact
    # included - carries changed: false. Live-verified vs 2.19.11 for
    # set_fact/assert/add_host/group_by/include_vars/pause/stat/ping/debug.
    private def finalization_failure_json(ex : Exception, task : Task) : JSON::Any
      h = Hash(String, JSON::Any).new
      # Ansible raises the finalization error before the module ever runs,
      # outside the until:/retries: attempt loop - so the failure is never
      # retried, never evaluated against until:, and its fatal carries no
      # attempts key (issue #587 ground truth). The marker lets the retry
      # loop escape the same way _ansible_action_level does.
      h["_ansible_finalization_failure"] = JSON::Any.new(true)
      unless debug_task?(task)
        h["changed"] = JSON::Any.new(false)
      else
        # Ansible's debug fatal DUMP carries msg alone, but the REGISTERED
        # result does carry changed: false (live-verified vs 2.19.11:
        # `debug: msg: "{{ undefined }}" | ignore_errors | register` ->
        # {"failed": true, "exception": ..., "msg": ..., "changed":
        # false}) - so the key is dropped for the dump and backfilled at
        # register time instead.
        h["_ansible_register_changed"] = JSON::Any.new(false)
        # A looped debug item is a task-level failure: ansible prints the
        # per-item line msg-only (no loop bindings) and closes the loop with
        # the aggregate `fatal: ... "One or more items failed"`; the marker
        # routes it through the same display path as a when:-failed item.
        h["_ansible_task_error_msg_only"] = JSON::Any.new(true)
      end
      h["failed"] = JSON::Any.new(true)
      h["msg"] = JSON::Any.new(finalize_args_failure_message(ex, task))
      Krikri.mark_failed_key_order(JSON::Any.new(h), FAILED_KEY_ORDER_EXCEPTION_FIRST)
    end

    # The failed result for a KEYWORD conversion failure (a templated
    # `become:` that rendered to a non-boolean - issue #143):
    # finalization_failure_json's shape plus the marker the display path
    # needs to render Ansible's three-link [ERROR] chain ("Task failed."
    # / "Error processing keyword 'become'." / the conversion message,
    # the last two Origin'd at the become: value and (when the rendered
    # value's lineage reaches a file definition - see
    # bool_keyword_lineage_origin) the value's defining site).
    # Without the marker the generic display path misroutes the brief
    # through debug:'s action-level "Action failed." shape - a segment
    # real never prints for a keyword failure, which is not an
    # action-plugin failure.
    private def become_conversion_failure_json(ex : KeywordBooleanError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
        "keyword"           => JSON::Any.new(ex.keyword),
        "conversion"        => JSON::Any.new("The value '#{ex.rendered}' could not be converted to 'bool'."),
        "origin"            => JSON::Any.new(keyword_value_origin(task, ex.keyword)),
        "conversion_origin" => JSON::Any.new(bool_keyword_lineage_origin(task, ex.keyword, ex.rendered)),
      } of String => JSON::Any)
      result
    end

    # A connection/become plugin setting real refuses while loading the
    # plugin (issue #2877): the fatal msg is the collapsed brief, and the
    # marker carries the pieces of real's own event chain, which differ
    # between the two settings (one folds into a single segment, the other
    # keeps the choices help_text under a caused-by link).
    private def connection_plugin_option_failure_json(ex : ConnectionPluginOptionError, task : Task) : JSON::Any
      result = finalization_failure_json(ex, task)
      result.as_h["_ansible_connection_plugin_option"] = JSON::Any.new({
        "detail" => JSON::Any.new(ex.detail),
        "help"   => JSON::Any.new(ex.help_text),
      } of String => JSON::Any)
      result
    end

    # Routes a task-keyword rescue to the right failure shape: a boolean
    # conversion failure carries the chain marker, everything else keeps
    # the plain finalization shape.
    # Callers holding only the common superclass narrow at runtime here;
    # the typed overload below carries the real dispatch. (Overloads
    # dispatch on the STATIC type, so this shim is what keeps a
    # KeywordBooleanError held as an UndefinedVariableError routing to
    # its conversion shape instead of the plain finalization shape.)
    private def keyword_failure_json(ex : UndefinedVariableError, task : Task) : JSON::Any
      if ex.is_a?(TaskKeywordError) || ex.is_a?(ConnectionPluginOptionError)
        return keyword_failure_json(ex, task)
      end
      finalization_failure_json(ex, task)
    end

    private def keyword_failure_json(ex : TaskKeywordError | ConnectionPluginOptionError, task : Task) : JSON::Any
      # no_log has its own display contract (a warning, then a masked
      # result), so its literal conversion failure is built there.
      return no_log_keyword_failure_json(task, ex) if ex.is_a?(NoLogKeywordError)
      return become_conversion_failure_json(ex, task) if ex.is_a?(KeywordBooleanError)
      return connection_plugin_option_failure_json(ex, task) if ex.is_a?(ConnectionPluginOptionError)
      # Every keyword-templating failure shares become:'s chain shapes
      # (issue #694): a direct undefined reference collapses to real's
      # two-link chain (conversion_origin nil, the display path folds the
      # bare message into the middle link), a keyword whose rendered value
      # int() refuses keeps the three-link conversion chain, and an
      # undefined that resolves to a variable whose OWN value fails points
      # the innermost link at that definition - all three via the same
      # become_user machinery. ONE branch for every keyword: the caller
      # raises a TaskKeywordError instead of spelling the message out, so
      # a new keyword (ignore_errors, #2471) cannot invent its own chain.
      #
      # A connection keyword is the exception that proves it: real
      # PlayContext-post-validates it and prints a two-link chain whose
      # middle link is Origin'd at the VARIABLE's defining site (issue
      # 1419), so its conversion_origin stays nil.
      if ex.is_a?(TaskKeywordError)
        result = finalization_failure_json(ex, task)
        origin = if ex.is_a?(ConnectionKeywordError)
                   ex.origin
                 else
                   ex.keyword_origin || keyword_value_origin(task, ex.keyword)
                 end
        conversion_origin = if ex.is_a?(ConnectionKeywordError)
                              nil
                            elsif ex.is_a?(KeywordChoicesError)
                              # _post_validate_debugger raises its refusal with
                              # obj=self.get_ds(), so this one innermost link points at the
                              # task's own mapping rather than the keyword value.
                              ResultDisplay.error_origin_context(task)
                            else
                              undef_chain_origin_block(task, ex.conversion, reachable_from: keyword_value_text(task, ex.keyword))
                            end
        result.as_h["_ansible_keyword_conversion"] = JSON::Any.new({
          "keyword"           => JSON::Any.new(ex.keyword),
          "conversion"        => JSON::Any.new(ex.conversion),
          "origin"            => JSON::Any.new(origin),
          "conversion_origin" => JSON::Any.new(conversion_origin),
        } of String => JSON::Any)
        return result
      end
      finalization_failure_json(ex, task)
    end

    # A task keyword's VALUE's own column (the first non-space character
    # after the key's colon), scanned forward from the task's own line -
    # Ansible's keyword-failure chain points both of its lower links
    # there, not at the key (same convention timeout_keyword_value_origin
    # applies to timeout:).
    private def keyword_value_origin(task : Task, keyword : String) : String?
      # A value the task INHERITED from an import_tasks: line (become:/
      # become_user:/become_flags:) is not written in the task's own file
      # at all - real labels its chain at the importing file's value
      # token, which the parser recorded when it inlined the task (issue
      # 1213). `port:` rides the same shape for a play/block value (and
      # records its own token even when the task wrote it, so a sibling
      # `port:` line further down the file can never be mistaken for it).
      if keyword == "port" && (origin = task.port_kw.origin)
        path, line, column = origin
        return ErrorBlock.origin_context(path, line, column)
      end
      # timeout: records its token the same way, so a play- or block-level
      # value's chain is labeled at the site that wrote it even when that
      # line sits BEFORE the task (a play-level keyword) - the forward scan
      # below would never reach it (issue #2922).
      if keyword == "timeout" && (origin = task.timeout_kw.origin)
        path, line, column = origin
        return ErrorBlock.origin_context(path, line, column)
      end
      if inherited = task.inherited_invalid[keyword]?.try(&.origin) || task.inherited_keyword_origins.try(&.[keyword]?)
        path, line, column = inherited
        return ErrorBlock.origin_context(path, line, column)
      end
      return nil unless span = keyword_value_span(task, keyword)
      ErrorBlock.origin_context(span[0], span[1], span[2])
    end

    # Runs *block* with the fiber's templated-param site pinned to a task
    # keyword's value token. Ansible templates every templated keyword
    # (`no_log:`, `ignore_errors:`, `become:`, `remote_user:`, ...) as its
    # own YAML scalar operation, so a top-level fact read inside it
    # deprecates at that keyword's value token; keeping the registration in
    # this one wrapper is what stops a keyword render (no_log's, issue
    # 3090) from dropping the INJECT_FACTS_AS_VARS Origin when it was not
    # routed through the site helper.
    private def with_keyword_template_site(task : Task, keyword : String, text : String,
                                           origin_override : {String, Int32, Int32}? = nil, & : -> T) : T forall T
      origin = if override = origin_override
                 path, line, column = override
                 ErrorBlock.origin_context(path, line, column)
               else
                 keyword_value_origin(task, keyword)
               end
      VarSubstitutor.set_current_task_param(task.source_file, task.source_line, keyword, text, origin: origin)
      begin
        yield
      ensure
        VarSubstitutor.pop_current_task_param
      end
    end

    # The stripped source text at a 1-based file line/column, or nil when
    # the file or line can't be read.
    private def source_text_at(path : String, line : Int32, column : Int32) : String?
      return nil unless File.file?(path)
      return nil unless row = cached_file_lines(path)[line - 1]?
      row[(column - 1)..].strip
    end

    # The keyword VALUE's raw source text (the template literal `become_user:
    # "{{ backup_user }}"` carries, not the variable it resolves through).
    # ansible's failure chain only gains the definition link when one of the
    # keyword's own templates reaches that definition, so the chain scan
    # needs the literal the keyword was written with: a role var like
    # gantsign.backup's `backup_group: '{{ backup_user }}'` fails with the
    # same "'backup_user' is undefined" message but is unreachable from
    # `become_user: '{{ backup_user }}'`, and real prints the two-link
    # collapsed form there (issue #2388, live-verified vs 2.21.6).
    private def keyword_value_text(task : Task, keyword : String) : String?
      origin = keyword == "port" ? task.port_kw.origin : nil
      origin ||= task.inherited_keyword_origins.try(&.[keyword]?)
      if origin
        return source_text_at(origin[0], origin[1], origin[2])
      end
      keyword_value_span(task, keyword).try(&.[3])
    end

    # The keyword VALUE's source span in the file the task was written in:
    # {path, 1-based line, 1-based column, raw value text}. See
    # keyword_value_origin for the block-form and import_tasks: rules.
    private def keyword_value_span(task : Task, keyword : String) : {String, Int32, Int32, String}?
      path = task.source_file
      return nil unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      start_idx = task.source_line - 1
      key_needle = /\A[ \t]*#{Regex.escape(keyword)}[ \t]*:/
      (start_idx...lines.size).each do |idx|
        line = lines[idx]
        break if idx > start_idx && next_task_marker?(lines, start_idx, line)
        # Whitespace before the colon is YAML-legal (`become_user : x`)
        # and ansible still origins at its value token, so the key match
        # tolerates spaces/tabs before the colon (the value column then
        # lands past the colon, not past the key).
        key_match = line.match(key_needle)
        next unless key_match
        key_indent = line.size - line.lstrip.size
        col = key_match.end(0)
        while col < line.size && line[col] == ' '
          col += 1
        end
        if col >= line.size
          # Block-form keyword (`become_user:` alone on its line, the
          # quoted value on the next): Ansible's origin is the VALUE
          # node's own line/column (live-verified vs 2.19.11 on issue
          # 420's ansible-role.nodejs `become_user:` shape), not the
          # key line. A next line that is not indented deeper than the
          # key's own column is the following sibling key, not this
          # keyword's value - no origin to report.
          nxt = idx + 1
          while nxt < lines.size && lines[nxt].strip.empty?
            nxt += 1
          end
          next unless nxt < lines.size
          ncol = 0
          while ncol < lines[nxt].size && lines[nxt][ncol] == ' '
            ncol += 1
          end
          return {path, nxt + 1, ncol + 1, lines[nxt][ncol..].strip} if ncol > key_indent
          return nil
        end
        return {path, idx + 1, col + 1, line[col..].strip}
      end
      nil
    end

    # The conversion link's origin for a BOOL keyword whose template is a
    # bare variable reference: ansible-core 2.19 follows the rendered
    # value's data lineage, so "The value 'vagrant' could not be
    # converted to 'bool'." is Origin'd at where that variable was
    # DEFINED, not at the keyword's own value token (issue #881,
    # danbohea.platformsh-setup: `become: "{{ platformsh_user }}"` behind
    # the role default `platformsh_user: vagrant` - real 2.19.11 printed
    # defaults/main.yml:31:18, we printed the become value's own
    # tasks/main.yml:8:11). The lineage follows a stored value that is
    # itself a single-variable template to its innermost source
    # (live-verified vs 2.19.11: `user_ref: "{{ user_name }}"` behind
    # `become: "{{ user_ref }}"` labels user_name's own line), while a
    # value the expression DERIVED (`{{ user_name | upper }}`) has no
    # lineage and stays at the keyword token (also live-verified). The
    # host-free layer scan uses merge_author_var_layers' real tier order
    # (same precedence var_origin_for resolves for file-origin layers);
    # host-keyed
    # layers (inventory vars, vars_files, registered results, facts,
    # set_fact) have no host here and are simply absent - a name they
    # alone supply then returns nil. A name the scan can't place, or
    # whose winning raw value is not exactly the rendered string, also
    # returns nil and the keyword value's own origin stays in charge
    # rather than guessing.
    private def bool_keyword_lineage_origin(task : Task, keyword : String, rendered : String) : String?
      expr = {"become"     => task.become_kw.expr,
              "diff"       => task.diff_mode_kw.expr,
              "check_mode" => task.check_mode_kw.expr}[keyword]?
      return nil unless expr
      first = expr.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\s*\z/)
      return nil unless first

      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      # Real tiers (2.21.6): play vars outrank every role default, and
      # this role's vars outrank play-wide role vars (#3294).
      merge_author_var_layers(task, merged, origins)

      name = first[1]
      KEYWORD_LINEAGE_MAX_DEPTH.times do
        origin = origins[name]?
        return nil unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        value = merged[name]?.try(&.raw)
        return nil unless value.is_a?(String)
        if inner = value.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\s*\z/)
          name = inner[1]
          next
        end
        return value == rendered ? ErrorBlock.origin_context(origin.path, origin.line, origin.column) : nil
      end
      nil
    end

    # raw: is internally aliased onto shell for argspec/dispatch, but Ansible
    # reports the task's own resolved FQCN 'ansible.builtin.raw' in arg
    # finalization errors and its free-form value as `_raw_params`.
    private def raw_action_task?(task : Task) : Bool
      PlaybookParser::RAW_ACTION_MODULES.includes?(task.action_name || task.module_name)
    end

    # The short module spelling AS WRITTEN in the source, which is what a
    # free-form module key looks like (`raw:` even when module_name is the
    # internally aliased ansible.builtin.shell).
    private def free_form_source_name(task : Task) : String
      (task.action_name || task.module_name).split(".").last
    end

    # command/shell/script/raw written free-form (`command: echo {{ x }}`, also
    # folded/literal blocks) name their argument `_raw_params` in Ansible's error
    # text, krikri's parser calls it `cmd`.
    private def free_form_raw_command?(task : Task) : Bool
      key = task
      if @free_form_raw_cache.has_key?(key)
        return @free_form_raw_cache[key]
      end
      result = PlaybookParser::RAW_COMMAND_MODULES.includes?(task.module_name) &&
               (free_form_call?(task) || free_form_directive_call?(task))
      @free_form_raw_cache[key] = result
      result
    end

    # Free-form include_vars carries its path as Ansible's `_raw_params` too
    # (`include_vars: "{{ undefined }}"` -> "Error while resolving value for
    # '_raw_params': 'undefined' is undefined", live-captured 2.19.11), but
    # the task's module name is the engine-internal `_include_vars`, which
    # free_form_call?'s as-written short-name match never finds in the
    # playbook source.
    private def free_form_include_vars?(task : Task) : Bool
      key = task
      if @free_form_include_vars_cache.has_key?(key)
        return @free_form_include_vars_cache[key]
      end
      result = task.include_vars? && free_form_value_in_source?(task, "include_vars")
      @free_form_include_vars_cache[key] = result
      result
    end

    # True when the task's module key carries a non-mapping inline value
    # (`module: text`), i.e. the argument arrives as `_raw_params` rather
    # than a `key: value` mapping. A bare `module:` (empty rest) returns
    # false.
    private def free_form_call?(task : Task) : Bool
      free_form_value_in_source?(task, free_form_source_name(task))
    end

    # A legacy free-form `action:`/`local_action: <module> <args>` directive
    # names its module INLINE, so the bare `shell:`/`command:` key
    # free_form_call? looks for never appears in the source (deveth0.pct's
    # `local_action: shell ssh ...`, issue #814). Ansible resolves such a
    # value through _normalize_old_style_args, which stores the argument
    # string under `_raw_params` exactly like a plain free-form call, so the
    # undefined-variable wording must rename `cmd` the same way.
    private def free_form_directive_call?(task : Task) : Bool
      key = task
      if @free_form_directive_cache.has_key?(key)
        return @free_form_directive_cache[key]
      end
      result = compute_free_form_directive_call?(task)
      @free_form_directive_cache[key] = result
      result
    end

    private def compute_free_form_directive_call?(task : Task) : Bool
      short = free_form_source_name(task)
      path = task.source_file
      return false unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      matcher = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:[ \t]*(?:ansible\.(?:builtin|legacy)\.)?#{Regex.escape(short)}(?:\s|\z)/
      ((task.source_line - 1)...Math.min(lines.size, task.source_line + KEYWORD_SCAN_LINE_WINDOW)).each do |idx|
        line = lines[idx]
        break if idx > task.source_line - 1 && next_task_marker?(lines, task.source_line - 1, line)
        stripped = line.strip.lchop("- ").strip
        return true if stripped.matches?(matcher)
      end
      false
    end

    private def free_form_value_in_source?(task : Task, short_name : String) : Bool
      key = {task, short_name}
      if @free_form_value_cache.has_key?(key)
        return @free_form_value_cache[key]
      end
      result = compute_free_form_value_in_source?(task, short_name)
      @free_form_value_cache[key] = result
      result
    end

    private def compute_free_form_value_in_source?(task : Task, short_name : String) : Bool
      path = task.source_file
      return false unless path && task.source_line > 0 && File.file?(path)
      lines = cached_file_lines(path)
      short = Regex.escape(short_name)
      matcher = /\A(?:ansible\.(?:builtin|legacy)\.)?#{short}:/
      ((task.source_line - 1)...Math.min(lines.size, task.source_line + KEYWORD_SCAN_LINE_WINDOW)).each do |idx|
        stripped = lines[idx].strip.lchop("- ").strip
        next unless stripped.matches?(matcher)
        rest = stripped.split(":", 2)[1]?.to_s.strip
        return !rest.empty? && !rest.starts_with?('{')
      end
      false
    end

    # Prints a result's stashed finalization error block, deduped across
    # the whole run exactly like the inline emission path (Ansible's
    # Display dedups by full formatted message - the Origin's file:line
    # makes the text task-unique).
    def self.flush_deferred_finalization_error_block(result : JSON::Any) : Nil
      return unless text = result.as_h?.try(&.["_ansible_finalization_error_block"]?).try(&.as_s?)
      emit_finalization_error_chain(text)
    end

    # The one place a finalization chain's text reaches the console, for
    # the inline and the stashed (deferred-display) paths alike. Real's
    # callback shows a failed result's captured deprecations BEFORE the
    # exception detail the result carries, so a task-arg template that also
    # read a top-level fact prints its INJECT_FACTS_AS_VARS block ahead of
    # this chain - the block is still held in the task's window when the
    # display site asks for the stashed chain (issue #2376:
    # galaxyproject.pulsar's loop_control.label block came out after the
    # chain, in the looped and the solo shape both).
    def self.emit_finalization_error_chain(text : String) : Nil
      return unless @@finalization_error_chain_seen.add?(text)
      ResultDisplay.replay_open_task_deprecation_capture
      puts text
    end

    # The one debug-detection spelling for tasks: debug via its resolved
    # FQCN (redirects and raw-aliasing already applied), never a bare
    # leaf-name comparison - a collection module that merely ends in
    # `debug` is not ansible's debug action.
    private def debug_task?(task : Task) : Bool
      finalization_module_name(task) == DEBUG_MODULE_FQCN
    end

    private def finalization_module_name(task : Task) : String
      key = task
      if @finalization_module_name_cache.has_key?(key)
        return @finalization_module_name_cache[key]
      end
      result = compute_finalization_module_name(task)
      @finalization_module_name_cache[key] = result
      result
    end

    private def compute_finalization_module_name(task : Task) : String
      # A bare name served by a role's / the playbook's own `library/`
      # module resolves as a legacy FILE plugin BEFORE any collection
      # redirect is consulted, and a legacy resolution has no collection
      # to name: ansible's `resolved_fqcn` (what this message reports,
      # ansible-core 2.19+ Task#_post_validate_args) stays the name
      # exactly as written (issue #1140: superlumic.superlumic-osx-defaults
      # ships library/osx_defaults, and its arg-finalization failure says
      # 'osx_defaults', not 'community.general.osx_defaults').
      raw = task.module_name
      if !raw.includes?('.') &&
         CollectionIndex.library_module?(raw, task.role_path, File.expand_path(@playbook_dir))
        return raw
      end
      return "ansible.builtin.raw" if raw_action_task?(task)
      name = PlaybookParser.resolve_module_name(task.module_name) ||
             fallback_finalization_module_name(task.module_name)
      # Ansible names a redirected module by its redirect target in this
      # message, even when the task was spelled ansible.builtin.* (live
      # 2.19.x: both `authorized_key:` and `ansible.builtin.authorized_key:`
      # report 'ansible.posix.authorized_key', bare `mount:` reports
      # 'ansible.posix.mount'). Dispatch still uses the builtin FQCN; only
      # the reported name follows the redirect. The builtin hop is only
      # the FIRST hop: the target collection's own meta/runtime.yml may
      # rename the leaf again (hetzner.hcloud 7.x renames its legacy
      # hcloud_* FQCNs onto unprefixed module files), and the name real
      # reports is the end of that full chain - so chase it here too
      # (issue #800).
      name = CollectionIndex.module_redirect_chain(name)
      # engine-internal pseudo modules (_include_vars, ...) are real actions
      name = "ansible.builtin.#{name.lchop('_')}" if name.starts_with?('_')
      name
    end

    # When krikri has no plugin for the name, ansible's task-args
    # finalization error still names the module the way its loader would
    # resolve it: a bare name with an ansible_builtin_runtime.yml
    # redirect shows the redirected FQCN (bare `docker_swarm_service:` ->
    # 'community.docker.docker_swarm_service'), not the bare name as
    # written.
    private def fallback_finalization_module_name(as_written : String) : String
      return as_written if as_written.includes?('.')
      CollectionIndex.builtin_module_redirect(as_written) || as_written
    end

    # The `[ERROR]:` chain block ansible-core 2.19.11 prints on
    # stdout BEFORE the fatal: line for a task-arg undefined failure
    # (live-captured; three levels, each with its own Origin at the
    # playbook YAML and "<<< caused by >>>" between them):
    #
    #   [ERROR]: Task failed: Finalization of task args for 'M' failed: E
    #
    #   Task failed.
    #   Origin: f.yml:5:7            <- the task's `name` key
    #   ...2 context lines + caret
    #
    #   <<< caused by >>>
    #
    #   Finalization of task args for 'M' failed.
    #   Origin: f.yml:6:7            <- the module key line
    #
    #   <<< caused by >>>
    #
    #   E (the "Error while resolving value for 'key': ..." inner error)
    #   Origin: f.yml:7:23           <- the param's value token
    #
    # The parser doesn't track per-task source positions reliably enough to
    # point straight at the param, so each level is located by scanning the
    # task's OWN source file (the playbook for playbook tasks, the role or
    # included tasks file otherwise - ansible-core prints the block with
    # the task's defining file either way, live-captured on a role task);
    # when the task can't be located there, no block is printed.
    private def emit_finalization_error_block(task : Task, ex : UndefinedVariableError, host : Host) : Nil
      if text = finalization_error_block_text(task, ex, host)
        TaskExecutor.emit_finalization_error_chain(text)
      end
    end

    # Renders the [ERROR] chain block's text WITHOUT printing it, so the
    # batch paths can defer the print to the failed result's own display
    # (see stash_finalization_error_block). Returns nil when the task's
    # source can't be located - no block either way, same as the emit-time
    # behavior this was split from.
    # VARS_CONTEXT: the failing task's own vars (the loop item included)
    # when the caller has them in scope - a lookup('vars', EXPR) param's
    # chain stanza needs them to evaluate EXPR the way the loop would
    # (issue #505); nil keeps the text-only reachability seed.
    private def finalization_error_block_text(task : Task, ex : UndefinedVariableError, host : Host, vars_context : Hash(String, JSON::Any)? = nil) : String?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      msg = ex.message || ""
      free_form = free_form_raw_command?(task)
      # A directive call's chain shape does NOT depend on the module being a
      # raw-command one: any `local_action: <module> <args>` whose args fail
      # finalization gets the whole directive value templated as one string,
      # so real prints the full message on the middle stanza and ends the
      # chain there (issue #1792, mm0.clone-and-upload-git-repository's
      # `local_action: git ... dest={{ temp_directory_local.path }}/{{ repo }}`
      # with repo undefined, live-verified vs 2.21.6).
      free_form_directive = free_form_directive_call?(task)
      free_form_include_vars = free_form_include_vars?(task)
      msg = msg.sub("Error while resolving value for 'cmd':", "Error while resolving value for '_raw_params':") if free_form
      msg = msg.sub("Error while resolving value for 'file':", "Error while resolving value for '_raw_params':") if free_form_include_vars
      # ansible-core 2.19 renders an undefined variable under the
      # environment: keyword as its own three-link keyword chain (issue
      # 625, live-captured), NOT the "Finalization of task args" chain
      # below - a keyword failure is not a task-arg one, and the middle
      # link carries no Origin with the raw value's python repr instead.
      env_prefix = KeywordMessage.brief_prefix("environment")
      if msg.starts_with?(env_prefix)
        env_name = msg[env_prefix.size..].match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/).try(&.[1])
        return nil unless env_name
        return environment_keyword_undefined_block(task, env_name, path, lines)
      end
      l3 = msg
      module_name = finalization_module_name(task)
      # A free-form directive's middle stanza keeps the FULL message: its
      # value is templated as one string to split the module name off, so
      # ansible's chain has no separate per-key cause level to shorten it
      # to "failed." (deveth0.pct, live-captured 2.19.11, issue #814) -
      # unlike a plain free-form call, where the failing key's own
      # resolution is a distinct level.
      l2 = free_form_directive ? "Finalization of task args for '#{module_name}' failed: #{msg}" : "Finalization of task args for '#{module_name}' failed."
      l1 = "Task failed: Finalization of task args for '#{module_name}' failed: #{msg}"

      l3, plugin_cause, vault_cause, storage_cause, template_miss_cause =
        finalization_cause_shapes(task, ex, host, msg, l3)

      origin_position = finalization_module_position(lines, task, module_name, free_form_directive)
      return unless origin_position
      name_idx, name_col, _named, module_idx, module_col, two_level = origin_position

      # Free-form include_tasks: has no locatable `_raw_params:` key in the
      # source - its value sits on the module key's own line, where
      # free_form_value_position's after-the-colon scan finds it
      # (live-verified vs 2.19.11: `include_tasks: "{{ state }}.yml"` ->
      # innermost Origin column 38, the value token's quote).
      # Dict-form include_tasks raises the same '_raw_params' message even
      # though its value sits on the later `file:` line (issue #202,
      # philnewm.vagrant_box_prep) - locate_param_key_position finds that
      # value's first character (quote included); the free-form scan stays
      # as the fallback for shapes with no `file:` key.
      # Free-form include_vars reaches this block through its own 'file'
      # wrapping (issue #230), and its `_raw_params` value sits on the
      # module key's line exactly like the free-form include_tasks shapes
      # below - only here free_form_value_position locates it (live-
      # captured 2.19.11: `include_vars: "{{ include_vars }}"` -> column
      # 17, the value token's quote).
      # The whole-string 'Task args must resolve to a dict' failure is
      # raised by Ansible with obj=the string args layer itself, so its
      # innermost Origin points at the value's first character on the
      # module key's line, not the module key (live-captured 2.19.11:
      # `pip: name=supervisor ...` -> 10:12) - the position
      # free_form_value_position already finds.
      dict_args_failure = msg.starts_with?("Task args must resolve to a 'dict'")
      include_tasks = ["include_tasks", Task::INCLUDE_TASKS_MODULE].includes?(task.module_name)
      # A free-form command/shell task's failing key is only the module
      # key's line when it names the free string itself (Ansible's
      # `_raw_params`, stored here as `cmd`): a NAMED key's error goes
      # through locate_param_value_line, which keeps both of Ansible's
      # origin rules - a key parsed out of the INLINE free string
      # (`creates={{ x }}` on the command line) carries the string's own
      # start position, while a key coming from the `args:` dict
      # (`chdir: "{{ app_path }}"`) carries its own value line (issue
      # 409, amritsingh.eye, live-captured 2.19.11).
      err_key = (m = msg.match(/\AError while resolving value for '([^']+)':/m)) ? m[1] : nil
      raw_params_failure = dict_args_failure ||
                           (free_form && (err_key.nil? || err_key == "_raw_params" || err_key == "cmd")) ||
                           (free_form_include_vars && (err_key.nil? || err_key.in?("file", "_raw_params")))
      # A free-form directive's whole value is templated as one string to
      # split the module name off, so the failure's span starts at the
      # value's first character - the module token itself, the same
      # position the middle stanza already carries.
      param_idx, param_col = if raw_params_failure
                               if free_form_directive
                                 {module_idx, module_col}
                               else
                                 free_form_value_position(lines, module_idx, task.action_name || task.module_name) ||
                                   {module_idx, module_col}
                               end
                             else
                               located = locate_param_value_line(lines, module_idx, msg)
                               if located
                                 located
                               elsif include_tasks
                                 ((err_key == "_raw_params" ? locate_param_key_position(lines, module_idx, "file") : nil) ||
                                   free_form_value_position(lines, module_idx, module_name)) ||
                                   {module_idx, module_col}
                               else
                                 {module_idx, module_col}
                               end
                             end

      # When the fourth chained stanza is emitted, the third level's text
      # shortens to the prefix alone - the inner message moves entirely
      # into the chained stanza (live-verified p12 vs 2.19.11). A
      # template-lookup miss already owns its fourth stanza (above), so
      # the var-definition scan must not claim it.
      l2, l3, chain_stanza = finalization_chain_stanza(task, ex, host, msg, l2, l3, module_name, free_form_directive, vars_context)

      # A block-style MAPPING or LIST param chains one level DEEPER still:
      # see finalization_mapping_split (extracted verbatim, issue #3295
      # leftover) for the full live-captured rationale.
      l3, mapping_key_pos, mapping_val_stanza = finalization_mapping_split(task, ex, msg, l3, lines, path, module_idx, param_idx, param_col, chain_stanza, template_miss_cause, storage_cause)

      text = String.build do |io|
        io << "[ERROR]: " << l1 << "\n"
        if two_level
          io << "\n" << "Task failed: Finalization of task args for '#{module_name}' failed.\n"
          io << origin_context_block(path, lines, module_idx + 1, module_col)
        else
          io << "\nTask failed.\n"
          io << origin_context_block(path, lines, name_idx + 1, name_col)
          io << "\n<<< caused by >>>\n\n"
          io << l2 << "\n"
          io << origin_context_block(path, lines, module_idx + 1, module_col)
        end
        # A free-form directive's middle stanza already carries the full
        # message, so ansible's chain ends there - no third level at all
        # (deveth0.pct, live-captured 2.19.11, issue #814).
        unless free_form_directive
          io << "\n<<< caused by >>>\n\n"
          io << l3 << "\n"
          stanza3_pos = mapping_key_pos || {param_idx, param_col}
          io << origin_context_block(path, lines, stanza3_pos[0] + 1, stanza3_pos[1])
        end
        finalization_tail_stanza(io, mapping_val_stanza, plugin_cause, chain_stanza, vault_cause, storage_cause, template_miss_cause)
      end
      # Same dedup rule as emit_when_error_chain's (Ansible's Display dedups
      # by full formatted message; the Origin's file:line makes the text
      # task-unique, so a looped task's failing items display the chain
      # once) - applied by the caller at print time.
      text
    end

    # finalization_error_block_text's module-position resolution
    # (issue #3295 leftover): extracted verbatim. Returns
    # {name_idx, name_col, named, module_idx, module_col, two_level}
    # or nil when no position resolves (the caller returns nil).
    private def finalization_module_position(lines : Array(String), task : Task, module_name : String, free_form_directive : Bool) : {Int32, Int32, Bool, Int32, Int32, Bool}?
      origin_line = task_origin_line(lines, task)
      return unless origin_line
      name_idx, name_col, named = origin_line
      if named
        # Locate by the module name AS WRITTEN in the source
        # (task.action_name, the pre-resolution spelling): the resolved
        # task.module_name is the redirect target for a redirected
        # builtin (`ansible.builtin.authorized_key:` ->
        # ansible.posix.authorized_key) and ansible.builtin.<leaf> for
        # an `ansible.legacy.<leaf>:` key, and neither reported name
        # matches the playbook text, so locating by it alone drops the
        # whole block (issue #3130). The resolved and reported names
        # stay as fallbacks for tasks built outside the parser (no
        # action_name), whose short form matches a bare-name line.
        module_line = locate_module_key_line(lines, name_idx, task.action_name || task.module_name) ||
                      locate_module_key_line(lines, name_idx, task.module_name) ||
                      locate_module_key_line(lines, name_idx, module_name) ||
                      directive_mapping_module_position(lines, name_idx) ||
                      (free_form_directive ? directive_free_form_module_position(lines, name_idx, free_form_source_name(task)) : nil)
        return unless module_line
        module_idx, module_col = module_line
        two_level = false
      else
        # A task without `name:` starts at its module key: the task-level
        # and module-level origins are the same line, so Ansible prints two
        # levels - "Task failed: Finalization ... failed." then the cause.
        module_idx = name_idx
        module_col = name_col
        two_level = true
        # A nameless free-form directive still separates its task level (the
        # `- local_action:` line itself) from the module token opening the
        # value, so real prints the ordinary two-stanza chain there - "Task
        # failed." at the directive line, then the full middle message at the
        # module token - not the collapsed single-segment shape a `- git:`
        # key gets (live-verified vs 2.21.6, issue #1792).
        if free_form_directive
          short = free_form_source_name(task)
          pos = directive_module_token_position(lines[module_idx], module_idx, short) ||
                directive_free_form_module_position(lines, module_idx, short)
          if pos
            module_idx, module_col = pos
            two_level = false
          end
        end
      end
      {name_idx, name_col, named, module_idx, module_col, two_level}
    end

    # finalization_error_block_text's chain-stanza shortening
    # (issue #3295 leftover): extracted verbatim. Returns the
    # possibly-shortened {l2, l3} and the chain stanza.
    private def finalization_chain_stanza(task : Task, ex : UndefinedVariableError, host : Host, msg : String, l2 : String, l3 : String, module_name : String, free_form_directive : Bool, vars_context : Hash(String, JSON::Any)?) : {String, String, String?}
      # When the fourth chained stanza is emitted, the third level's text
      # shortens to the prefix alone - the inner message moves entirely
      # into the chained stanza (live-verified p12 vs 2.19.11). A
      # template-lookup miss already owns its fourth stanza (above), so
      # the var-definition scan must not claim it.
      chain_stanza = ex.template_origin ? nil : chain_value_failure_stanza(task, msg, host, vars_context)
      if chain_stanza && (cm = msg.match(/\A(Error while resolving value for '[^']+'): /))
        l3 = cm[1] + "."
        # A free-form directive's middle stanza carries the whole message
        # only when the chain ENDS there; a failure that chains one level
        # deeper (into a variable's own definition) shortens it to the same
        # param-level prefix, its inner message living in the last stanza
        # like any other shape (live-verified vs 2.21.6, issue #1792).
        if free_form_directive
          l2 = "Finalization of task args for '#{module_name}' failed: #{l3}"
        end
      end
      {l2, l3, chain_stanza}
    end

    # finalization_error_block_text's block-mapping split (issue
    # 3295 leftover): extracted verbatim. Returns the possibly
    # shortened l3 plus the mapping positions/stanza.
    private def finalization_mapping_split(task : Task, ex : UndefinedVariableError, msg : String, l3 : String, lines : Array(String), path : String, module_idx : Int32, param_idx : Int32, param_col : Int32, chain_stanza : String?, template_miss_cause : String?, storage_cause : String?) : {String, {Int32, Int32}?, String?}
      # A block-style MAPPING or LIST param chains one level DEEPER still
      # (ansible-core 2.19.11 live-captured on issue #265,
      # opichon.mysql-backup's docker_container env, and issue #323,
      # s2ansible.zabbix_host's local_action zabbix_host host_groups):
      # the params stanza shortens to "Error while resolving value for
      # 'K'." with Origin at the block's FIRST entry line (a mapping key
      # or a list's dash, column = indent+1), and a fourth stanza holds
      # the inner failure message with Origin at the failing value
      # token's first character (quote included). A block param whose
      # entries never carry the failing `{{ }}` span keeps the param's
      # own origin and the three-stanza block; a flow container takes
      # the adjacent branch below. The var-definition chain above stays
      # ahead: a var whose
      # own definition bottoms out at the same message is ansible's
      # OTHER fourth-stanza shape (issue #36) - when that stanza applies,
      # this one does not.
      #
      # Any failure carrying a template origin splits the same way, not
      # just the plain-undefined message (issue #803, live-captured
      # 2.19.11: an attribute miss, "Syntax error in template: ..." and
      # "Error rendering template: ..." all shorten the params stanza and
      # append the inner message as a fourth link). What DOESN'T split
      # keeps the three-stanza block: a lookup or filter-plugin RUNTIME
      # failure has no template origin in ansible's chain, so
      # resolving_value_error attaches no span for it and the gate below
      # declines. For the split shapes the failing entry is located by
      # the span text the substitutor recorded (#expand_mustache_spans),
      # which the message alone cannot always name.
      mapping_key_pos : {Int32, Int32}? = nil
      mapping_val_stanza : String? = nil
      if chain_stanza.nil? && template_miss_cause.nil? && storage_cause.nil? &&
         (pm = msg.match(/\AError while resolving value for '([^']+)': (.*)\z/m))
        param_key = pm[1]
        inner_msg = pm[2]
        undefined_var = inner_msg.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/).try(&.[1])
        # When the substitutor could not record a span (a `{% %}` block
        # tag renders the whole param at once, so there is no single
        # `{{ }}` text to record), a message that NAMES the failing
        # member still locates an unambiguous entry: the name must match
        # exactly one entry's template text, else this declines rather
        # than guessing (issue #803).
        named_fallback = ex.span ? nil : failing_name_from_message(inner_msg)
        if (undefined_var || ex.span || named_fallback) &&
           (mp = mapping_value_failure_origin(lines, module_idx, param_key, undefined_var || named_fallback, ex.span, require_unique: named_fallback != nil))
          l3 = "Error while resolving value for '#{param_key}'."
          mapping_key_pos = mp[0]
          mapping_val_stanza = inner_msg + "\n" +
                               origin_context_block(path, lines, mp[1][0] + 1, mp[1][1])
        elsif ex.span &&
              (fp = flow_container_value_failure_origin(lines, module_idx, param_key, ex.span))
          # A FLOW-style container splits the same way, but stanza 3
          # keeps the flow value's own position (already param_idx/
          # param_col) and only the fourth link is new (live-captured
          # 2.19.11).
          l3 = "Error while resolving value for '#{param_key}'."
          mapping_val_stanza = inner_msg + "\n" +
                               origin_context_block(path, lines, fp[0] + 1, fp[1])
        end
      end
      {l3, mapping_key_pos, mapping_val_stanza}
    end

    # finalization_error_block_text's fourth-stanza tail (issue
    # 3295 leftover): extracted verbatim from the String.build.
    private def finalization_tail_stanza(io : IO, mapping_val_stanza : String?, plugin_cause : String?, chain_stanza : String?, vault_cause : String?, storage_cause : String?, template_miss_cause : String?) : Nil
      if mapping_val_stanza
        io << "\n<<< caused by >>>\n\n"
        io << mapping_val_stanza
        io << "\n"
      elsif cause = plugin_cause
        io << "\n<<< caused by >>>\n\n"
        io << cause << "\n"
        io << "\n"
      elsif chain_stanza
        io << "\n<<< caused by >>>\n\n"
        io << chain_stanza
        io << "\n"
      elsif vault_cause
        io << "\n<<< caused by >>>\n\n"
        io << vault_cause
        io << "\n"
      elsif storage_cause
        io << "\n<<< caused by >>>\n\n"
        io << storage_cause
        # The method's repr is the record's last line and real leaves a
        # blank line before the fatal dump (issue #2806).
        io << "\n\n"
      elsif template_miss_cause
        io << "\n<<< caused by >>>\n\n"
        io << template_miss_cause
        io << "\n"
      else
        io << "\n"
      end
    end

    # finalization_error_block_text's cause-shape classification (issue
    # 3295): the near-identical match blocks that shorten l3 and split
    # off an innermost cause stanza, extracted verbatim as one helper.
    # The FIRST matching shape wins - the sequential plugin_cause.nil?
    # guards and the vault/storage/template checks below keep their
    # exact relative order (see each block's own comment for its live
    # instance). Returns {l3, plugin_cause, vault_cause, storage_cause,
    # template_miss_cause}; any cause may be nil.
    private def finalization_cause_shapes(task : Task, ex : UndefinedVariableError, host : Host, msg : String, l3 : String) : {String, String?, String?, String?, String?}
      # A test-plugin failure can carry one MORE cause level: Ansible's
      # chain ends "... : The test plugin 'FQCN' failed: <cause>" and the
      # block then shows "Error while resolving value for 'KEY': The test
      # plugin 'FQCN' failed." (Origin at the param), then the bare
      # <cause> text with NO Origin. That extra level only exists when the
      # plugin wrapped an underlying Python exception; a validation error
      # it raised directly stays inline on the params stanza
      # (live-verified vs 2.21.6, issue #1365).
      # A FILTER plugin whose own builtin exception bubbled out of the core
      # filter (hash's hashlib ValueError, strftime's rejected epoch
      # argument) chains the same way; a filter that words its own failure
      # directly (mandatory, join) keeps the full text in the middle stanza
      # with no extra level (issue #2771, live-verified vs 2.21.6).
      test_plugin_pattern = /\A(Error while resolving value for '[^']+': The test plugin '[^']+' failed): (.*)\z/m
      filter_plugin_pattern = /\A(Error while resolving value for '[^']+': The filter plugin '[^']+' failed): (.*)\z/m
      plugin_cause = nil
      if (m = msg.match(test_plugin_pattern)) && !m[2].empty? && PluginFailure.chained_cause?(m[2])
        l3 = m[1] + "."
        plugin_cause = m[2]
      end
      if plugin_cause.nil? && (m = msg.match(filter_plugin_pattern))
        if inner = PluginFailure.argument_must_be_iterable_cause(m[2])
          l3 = "#{m[1]}: argument must be iterable"
          plugin_cause = inner
        elsif inner = PluginFailure.json_query_unknown_function_cause(m[2])
          plugin_cause = inner
        elsif PluginFailure.chained_cause?(m[2])
          l3 = m[1] + "."
          plugin_cause = m[2]
        end
      end

      # A FILTER plugin that failed on an ARGUMENT whose type ansible rejects
      # splits the same way: the params stanza shortens to "Error while
      # resolving value for 'KEY': The filter plugin 'F' failed." and the
      # cause carries the Origin-less record holding the offending value
      # (michaelsjp.ansible_role_bootstrap's `default('', '0.0.3-1_all')`,
      # issue #2487, live-verified vs 2.21.6). Every other filter failure
      # ends the chain at the params stanza - see FilterPluginError's
      # cause_record.
      if plugin_cause.nil? && ex.is_a?(FilterPluginCauseError) &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The filter plugin '[^']+' failed): /m))
        l3 = m[1] + "."
        plugin_cause = ex.cause_record
      end

      # A lookup that fails while its plugin loads (a missing Python
      # library) splits like the test-plugin case: the middle stanza
      # shortens to "...failed to load." and the loader's reason becomes an
      # Origin-less innermost stanza (live-captured 2.19 on hashi_vault).
      # Only when the plugin's own load error carried a cause at all -
      # ansible's Display walks that chain, so a plugin file whose
      # module-level `import pandas` raises the bare ImportError keeps the
      # whole reason INLINE on the params stanza (live-verified vs 2.21.6,
      # issue #2496). `lookup_load_chained` is nil for a message built
      # without the dispatched plugin's own error, which keeps the split.
      if plugin_cause.nil? && ex.lookup_load_chained != false &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin '[^']+' failed to load): (.+)\z/m))
        l3 = m[1] + "."
        plugin_cause = m[2]
      end

      # A lookup whose RUN failure wrapped an underlying exception splits
      # like the test-plugin case above: the params stanza keeps only
      # "Error while resolving value for 'KEY': The lookup plugin 'X'
      # failed." and the plugin's wrapped-error text becomes the
      # Origin-less innermost stanza. The amazon.aws lookups' own
      # ClientError/BotoCoreError handler raises "Failed to retrieve
      # secret: <botocore text>" from inside its except block, so ansible's
      # Display walks it as a chained cause (live-captured 2.21.6 on
      # aws_secret's SSO credential failure, issue #2460); errors a plugin
      # raises directly (file's "Unable to access the file", first_found's
      # no-file message) have no chain to walk and stay inline on the
      # params stanza.
      if plugin_cause.nil? &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin '[^']+' failed): (Failed to retrieve secret: .+)\z/m))
        l3 = m[1] + "."
        plugin_cause = m[2]
      end

      # A lookup whose wrapped exception is shown as its own innermost
      # stanza (ini's rejected `type`): the params stanza keeps the
      # generic plugin sentence and the recorded option error follows
      # (issue #2748).
      if plugin_cause.nil? && ex.is_a?(LookupPluginCauseError)
        if m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin '[^']+' failed): /)
          l3 = m[1] + "."
          plugin_cause = ex.cause_record
        end
      end

      # The url lookup chains one level deeper than the aws_secret shape:
      # url.py raises `AnsibleError("Failed lookup url for <url>") from
      # URLError` (and the same around an HTTPError), so the params stanza
      # keeps the plugin's own sentence, URL included, and the urllib error
      # text is the Origin-less innermost stanza (live-verified vs 2.21.6,
      # issues #976/#2764).
      if plugin_cause.nil? &&
         (m = msg.match(/\A(Error while resolving value for '[^']+': The lookup plugin 'url' failed: .+?): (<urlopen error .*>|HTTP Error \d+: .+|\[Errno .+\])\z/m))
        l3 = m[1]
        plugin_cause = m[2]
      end

      # The undecryptable-vault case splits the same way, and its
      # innermost stanza gets its own Origin at the vault variable's
      # DEFINITION (live-captured 2.19.11; see vault_value_failure_origin
      # for the exactly-one-match rule) - when that definition can't be
      # located unambiguously the three-level block keeps the full
      # message instead, never a mislabeled Origin.
      vault_cause = nil
      if (m = msg.match(/\AError while resolving value for '([^']+)': Error rendering template: (Attempt to use undecryptable variable: .+)\z/m)) &&
         (vault_origin = vault_value_failure_origin(task, m[1], host))
        l3 = "Error while resolving value for '#{m[1]}': Error rendering template."
        vault_cause = m[2] + "\n" +
                      origin_context_block(vault_origin.path, cached_file_lines(vault_origin.path), vault_origin.line, vault_origin.column)
      end

      # A bound method or a function (a bare `undef`) reaching variable
      # storage fails the way ansible's conversion does, and real chains it
      # one level deeper than the plain "Error rendering template: ..."
      # shapes: the params stanza shortens to "Error while resolving value
      # for 'K': Error rendering template." and the cause record is the
      # storage message under a position-less `Origin: <unknown>` plus the
      # object's repr (live-verified vs 2.21.6, issues #2806 and #2815).
      # A false else-less inline conditional is the same refusal WITHOUT a
      # repr: real's record is just the storage message and `<unknown>`
      # (issue #2916).
      storage_cause = nil
      if (m = msg.match(/\AError while resolving value for '([^']+)': Error rendering template: Type '(method|function|Undefined)' is unsupported for variable storage\.\z/)) &&
         (repr = ex.storage_refusal_repr)
        l3 = "Error while resolving value for '#{m[1]}': Error rendering template."
        storage_cause = "Type '#{m[2]}' is unsupported for variable storage.\nOrigin: <unknown>"
        storage_cause += "\n\n#{repr}" unless repr.empty?
      end

      # A lookup('template') file that READ an undefined variable splits
      # the same way: real renders the file through its strict engine, so
      # the params stanza shortens to "Error while resolving value for
      # 'KEY'." and a fourth stanza carries the bare miss with the
      # template FILE as its Origin (live-verified vs 2.21.6, issue
      # 1512). Any other lookup failure stays three stanzas.
      template_miss_cause = nil
      if (template_path = ex.template_origin) &&
         (m = msg.match(/\A(Error while resolving value for '[^']+'): (.*)\z/m))
        l3 = m[1] + "."
        template_miss_cause = m[2] + "\n" +
                              ErrorBlock.origin_context(File.expand_path(template_path), 0, nil, show_content: false) + "\n"
      end

      {l3, plugin_cause, vault_cause, storage_cause, template_miss_cause}
    end

    # The [ERROR] chain ansible-core 2.19 prints for an undefined variable
    # under the environment: keyword (issue #625, live-captured): "Task
    # failed." Origin'd at the task's name: key, then "Error processing
    # keyword 'environment'." with Origin: <unknown> followed by the task's
    # RAW environment value wrapped as a one-element list in python repr
    # form, then the bare "'x' is undefined" Origin'd at the failing
    # value's first character (string form: the quote after `environment:`;
    # dict form: the entry whose value templates the missing name).
    private def environment_keyword_undefined_block(task : Task, undefined_name : String, path : String, lines : Array(String)) : String?
      return nil unless name_line = locate_name_line(lines, task)
      return nil unless value_pos = environment_value_position(lines, task, undefined_name)
      # The value this segment dumps carries no Origin of its own, so real
      # renders it through SourceContext.from_value: python repr, then
      # textwrap.shorten's 120-column event truncation - a long PATH entry
      # prints as `.../bin:{{ [...]` and never as the whole string.
      repr = if raw_text = task.environment_raw
               ResultDisplay.shorten_event_repr(JSON::Any.new([JSON::Any.new(raw_text)]))
             elsif env_hash = task.environment
               ResultDisplay.shorten_event_repr(JSON::Any.new([JSON::Any.new(env_hash.transform_values { |v| JSON::Any.new(v) })]))
             else
               return nil
             end

      String.build do |io|
        io << "[ERROR]: " << KeywordMessage.brief("environment", "'#{undefined_name}' is undefined") << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_line[0] + 1, name_line[1])
        io << "\n<<< caused by >>>\n\n"
        io << KeywordMessage.middle("environment") << "\n"
        io << "Origin: <unknown>\n\n"
        io << repr << "\n"
        io << "\n<<< caused by >>>\n\n"
        io << "'" << undefined_name << "' is undefined\n"
        io << origin_context_block(path, lines, value_pos[0] + 1, value_pos[1])
        # ansible-core 2.19 leaves a blank line between this block and the
        # fatal: line (live-captured, both forms), like the finalization chain
        io << "\n"
      end
    end

    # The failing environment: VALUE's source position, scanned forward
    # from the task's own line the way keyword_value_origin scans. A value
    # written inline after `environment:` is the string form - its first
    # non-space character is the Origin column; a value on deeper-indented
    # entry lines is the dict form - the entry whose value templates the
    # undefined name owns the Origin, at that value's first character.
    private def environment_value_position(lines : Array(String), task : Task, undefined_name : String) : {Int32, Int32}?
      return nil unless task.source_line > 0 && task.source_line <= lines.size
      start_idx = task.source_line - 1
      key_needle = /\A[ \t]*environment[ \t]*:/
      (start_idx...lines.size).each do |idx|
        line = lines[idx]
        break if idx > start_idx && next_task_marker?(lines, start_idx, line)
        key_match = line.match(key_needle)
        next unless key_match
        col = key_match.end(0)
        while col < line.size && line[col] == ' '
          col += 1
        end
        return {idx, col + 1} if col < line.size && line[col] != '#'
        indent = line.size - line.lstrip.size
        ((idx + 1)...lines.size).each do |entry_idx|
          entry = lines[entry_idx]
          break if next_task_marker?(lines, idx, entry)
          next if entry.strip.empty?
          break if entry.size - entry.lstrip.size <= indent
          entry_colon = entry.index(':')
          next unless entry_colon
          value_col = entry_colon + 1
          while value_col < entry.size && entry[value_col] == ' '
            value_col += 1
          end
          next unless value_col < entry.size
          value_text = entry[value_col..]
          next unless value_text.includes?("{{") && whole_identifier_text?(value_text, undefined_name)
          return {entry_idx, value_col + 1}
        end
        return nil
      end
      nil
    end

    # Batch-build (execute_batch_group / execute_looped_task_batched)
    # prepares every member UP FRONT, before the earlier members' results
    # display - printing the [ERROR] chain block during that preparation
    # put it ahead of the PREVIOUS task's changed: line (issue #14,
    # pylabs.nginx: the block surfaced under the previous task's header,
    # ahead of its own result line). Instead the rendered text rides the
    # failed result on this private marker - the same pattern as
    # _ansible_loop_error_emitted - and the display path
    # (finish_single_task / finish_looped_task) prints it just before the
    # fatal/failed line, under the failing task's own banner.
    def self.stash_finalization_error_block(result : JSON::Any, text : String) : Nil
      result.as_h?.try &.[]=("_ansible_finalization_error_block", JSON::Any.new(text))
    end

    # Seed text for a chained value-failure message: the named param's raw
    # string, with the free-form command's `_raw_params` -> `cmd` fallback.
    private def param_seed_text(task : Task, key : String, raw_params_fallback : Bool = false) : String?
      raw = if raw_params_fallback && key == "_raw_params"
              task.params["cmd"]? || task.params["_raw_params"]?
            else
              task.params[key]?
            end
      raw.is_a?(String) ? raw : nil
    end

    private def origin_context_for_file(origin : FileVarOrigin) : String
      origin_context_block(origin.path, cached_file_lines(origin.path), origin.line, origin.column)
    end

    # Renders a chained failure stanza (the inner detail plus its Origin
    # block at the defining value's file position).
    private def chain_origin_stanza(origin : FileVarOrigin?, detail : String) : String?
      return nil unless origin
      "#{detail}\n" + origin_context_for_file(origin)
    end

    private def value_failure_chain_stanza(task : Task, key : String, detail : String, *, host : Host? = nil, raw_params_fallback : Bool = false, first_leaf : Bool = false) : String?
      seed = param_seed_text(task, key, raw_params_fallback)
      origin = value_failure_var_origin(task, detail, reachable_from: seed, host: host, first_leaf: first_leaf)
      chain_origin_stanza(origin, detail)
    end

    # The fourth chain stanza real 2.19.11 appends when the arg's
    # undefined failure came from a VARIABLE'S OWN template value
    # bottoming out at a missing name (`badvar: "{{ undefined_deep }}"`
    # consumed by `msg: "{{ 'a' ~ badvar ~ 'b' }}"`, live-verified p12
    # probe): the bare innermost message with its own Origin at the
    # DEFINITION whose value failed to render. The stanza is only
    # emitted when exactly one host-independent var layer holds a plain
    # `{{ }}`-text value that both references the missing name and
    # strictly fails WITH that name's message - anything ambiguous (or a
    # direct, non-chained undefined) keeps the three-stanza block, never
    # a mislabeled Origin.
    private def chain_value_failure_stanza(task : Task, msg : String, host : Host, vars_context : Hash(String, JSON::Any)? = nil) : String?
      # An unresolvable filter/test NAME in the failing value's own variable
      # definition is a compile failure of that definition, which
      # ansible-core chains exactly like an undefined name: the innermost
      # stanza keeps the message and points its Origin at the definition's
      # value token (live-verified vs 2.21.6, `v: "{{ 'x' | nosuchfilter }}"`
      # read through a debug msg:).
      if (fm = msg.match(/\AError while resolving value for '([^']+)': (Syntax error in template: (?:No filter|No test) named '[^']+'\.)\z/))
        return value_failure_chain_stanza(task, fm[1], fm[2])
      end
      m = msg.match(/\A(Error while resolving value for '([^']+)': )'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
      unless m
        # Same fourth stanza for an empty-key `groups[...]` miss inside the
        # arg's variable (live-verified 2.19.11, issue #319): the bare
        # lazy-dict message with Origin at the variable's definition.
        lazy = msg.match(/\AError while resolving value for '([^']+)': ('#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object' has no attribute '')\z/)
        if lazy
          return value_failure_chain_stanza(task, lazy[1], lazy[2])
        end
        # Same fourth stanza for a var whose own template value bottoms
        # out at a missing dict ATTRIBUTE (issue #587: `temp_directory:
        # "{{ ansible_env.TEMP }}"` consumed by win_get_url's dest:) -
        # ansible puts the bare dict-miss message in the stanza with
        # Origin at the variable's definition, the value token's first
        # character (quote included).
        dict_attr = msg.match(/\AError while resolving value for '([^']+)': (object of type '(.+?)' has no attribute '(.*?)')\z/)
        if dict_attr
          # Real templates the var's container leaves in document order and
          # stops at the first failure, so when several leaves miss the same
          # way (issue #415: dotnet_deps's libcurl/libssl/libicu items all
          # miss a release key) the innermost Origin names the FIRST failing
          # leaf - the ambiguity rule would hide the stanza entirely.
          return value_failure_chain_stanza(task, dict_attr[1], dict_attr[2], host: host, first_leaf: true)
        end
        # Same fourth stanza for indexing an empty play/role/set_fact
        # LIST variable (live-verified 2.19.11, issue #582): ansible
        # wraps those in its lazy template list, so the bare innermost
        # message carries that type name, with Origin at the defining
        # value's first character - the same mechanism the nested
        # "'x' is undefined" stanza uses.
        lazy_list = msg.match(/\AError while resolving value for '([^']+)': (#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)} object has no element 0)\z/)
        return nil unless lazy_list
        # A free-form command's text lives under "cmd" (the module's own
        # key), not the "_raw_params" the message names - without that seed
        # the reachability filter never narrows, so sibling defaults that
        # index the same empty list look ambiguous and no Origin is shown
        # (live-verified 2.19.11, issue #582: a role's four path defaults).
        return value_failure_chain_stanza(task, lazy_list[1], lazy_list[2], raw_params_fallback: true)
      end
      # Real 2.19.11 only follows the vars actually reachable from the
      # failing arg (issue #36: other layers failing with the same
      # message but unreachable from this param don't suppress the
      # stanza) - pass the param's raw text as the reachability seed.
      # A `lookup('vars', EXPR)` arg names its target only at RUNTIME
      # (galaxyproject.galaxy's layout task, issue #505: the unrendered
      # key `"{{ item }}"` holds `lookup('vars', '__' ~ item)`, text that
      # never mentions `__galaxy_venv_dir`), so the text scan alone
      # reached no var layer and dropped the fourth stanza real prints.
      # Real evaluates the lookup expression against the task's own
      # (loop item included) vars, so the seed grows by every rendered
      # name - and HOST joins the origin scan, because the looked-up
      # layer is the include_vars one, whose per-key origins the
      # stanza's inner Origin points at.
      # Same free-form seed rule the lazy-list branch below applies: a
      # free-form command's text lives under "cmd" (the module's own key),
      # not the "_raw_params" the message names (issue #879,
      # adriano-di-giovanni.consul-tls) - without it the reachability
      # filter never narrows and a sibling default failing with the same
      # message looks ambiguous, hiding the stanza real prints.
      seed = param_seed_text(task, m[2], true)
      seed_text = seed ? seed + lookup_vars_seed_suffix(seed, vars_context) : nil
      origin = undef_chain_var_origin(task, m[3], reachable_from: seed_text, host: host)
      chain_origin_stanza(origin, "'#{m[3]}' is undefined")
    end

    # The reachability-seed suffix a `lookup('vars', EXPR)`-shaped failing
    # arg contributes: every name EXPR renders to against the task's own
    # vars (the loop item included - real 2.19 evaluates the lookup's term
    # per loop item, so the looked-up var is exactly what its chain
    # follows, issue #505). The whole expansion is best-effort by design:
    # an expression that fails to render (a nested undefined, a lookup
    # that would need a real connection) simply names nothing, never
    # widens the seed and never breaks the error display it runs on.
    private def lookup_vars_seed_suffix(text : String, vars_context : Hash(String, JSON::Any)?) : String
      return "" unless (ctx = vars_context)
      # Hoisted out of the match loop (Refs #3299 perf follow-up): every
      # iteration renders against this same ctx, which nothing here
      # mutates, so one substitutor serves them all.
      substitutor = VarSubstitutor.new(vars: ctx)
      suffix = ""
      pos = 0
      loop do
        m = text.match(/(?:lookup|query)\(\s*(['"])vars\1\s*,/, pos)
        break unless m
        pos = m.end(0)
        begin
          rendered = substitutor
            .substitute("{{ #{balanced_call_arg(text, pos)} }}", strict: false).strip
          if rendered.starts_with?("[") && rendered.ends_with?("]")
            names = JSON.parse(rendered).as_a?.try(&.compact_map(&.as_s?)) || [] of String
          else
            names = [rendered]
          end
          names.each do |name|
            name = name.strip
            suffix += " #{name}" unless name.empty?
          end
        rescue ex
          raise ex unless render_failure?(ex)
          next
        end
      end
      suffix
    end

    # The comma-trailing argument text of a `lookup(`-style call whose
    # open paren's text starts at *from*: everything up to the call's own
    # closing paren, with quoted spans skipped so parens inside string
    # literals never unbalance the count.
    private def balanced_call_arg(text : String, from : Int32) : String
      i = from
      until i >= text.size || !text[i].whitespace?
        i += 1
      end
      depth = 0
      quote = nil
      start = i
      while i < text.size
        char = text[i]
        if quote
          quote = nil if char == quote
        elsif char == '('
          depth += 1
        elsif char == ')'
          break if depth.zero?
          depth -= 1
        elsif char == '\'' || char == '"'
          quote = char
        end
        i += 1
      end
      text[start...i]
    end

    # Stanza 3 and 4's Origins for a template-origin failure under a
    # block-style MAPPING or LIST param: stanza 3's Origin is the block's
    # FIRST entry line, column = indent+1 (a mapping's first key -
    # ansible-core 2.19.11 live-captured on issue #265's failing
    # docker_container env - or a list's dash itself, live-captured on
    # issue #323's host_groups at main.yml:11:9), and stanza 4's is the
    # failing value token's first character (quote included - the column
    # formula locate_param_key_position applies, so aligning whitespace
    # before the value is skipped like issue #241's). For a mapping
    # entry the token follows the entry's key+colon; for a plain scalar
    # list item it follows the "- " marker itself (issue #323:
    # `- "{{ var }}"` -> column 11, the quote). Returns nil - and the
    # previous three-stanza block - unless every gate the behaviour
    # depends on matches: the `K:` line carries nothing after its colon
    # (whitespace or a comment only - a flow value keeps the param's own
    # value position), the next non-blank line is deeper than the key, and
    # inside the block (entries until indentation returns to the key's
    # level) some line's value carries the failing `{{ }}` span - named by
    # `var` for the plain-undefined message, or matched from the
    # substitutor's recorded `span` text for every other template-origin
    # failure (issue #803); no such line keeps the param's own position.
    private def mapping_value_failure_origin(lines : Array(String), from_idx : Int32, key : String, var : String?, span : String? = nil, require_unique : Bool = false) : ({ {Int32, Int32}, {Int32, Int32} } | Nil)
      # Same quoted-key tolerance locate_param_key_position applies - a
      # `"{{ item }}":`-style block entry is still a real param entry
      # whose block shape (or lack of one) decides the Origin.
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      key_indent = 0
      key_line_idx = nil
      idx = from_idx + 1
      while idx < lines.size
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (m = key_needle.match(line)) && (key_idx = m.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          remainder = line[m.end(0)..].strip
          if remainder.empty? || remainder.starts_with?('#')
            key_line_idx = idx
            key_indent = line.size - line.lstrip.size
            break
          end
        end
        idx += 1
      end

      first_entry_idx = nil
      if kl = key_line_idx
        eidx = kl + 1
        while eidx < lines.size
          line = lines[eidx]
          if line.strip.empty?
            eidx += 1
            next
          end
          break unless (line.size - line.lstrip.size) > key_indent
          first_entry_idx = eidx
          break
        end
      end
      return nil unless first_entry_idx

      entry_line = lines[first_entry_idx]
      key_origin : {Int32, Int32} = {first_entry_idx, (entry_line.size - entry_line.lstrip.size) + 1}

      unique_match : { {Int32, Int32}, {Int32, Int32} }? = nil
      eidx = first_entry_idx
      while eidx < lines.size
        line = lines[eidx]
        if line.strip.empty? || line.lstrip.starts_with?('#')
          eidx += 1
          next
        end
        # The param's own entries end where indentation returns to the
        # `K:` key's level - anything at or above it belongs to the task
        # (the module's next param, ignore_errors, the next task).
        return nil unless (line.size - line.lstrip.size) > key_indent
        indent = line.size - line.lstrip.size
        dash_item = line.lstrip.starts_with?("- ")
        # A mapping entry's value token follows its key colon; a plain
        # scalar list item's follows the "- " marker itself (issue #323:
        # the quote at main.yml:11:11, aligning whitespace skipped like a
        # mapping entry's). A dash item that is itself a mapping
        # (`- key: "{{ x }}"`) takes its own key's colon, and the same
        # rule applies to entries nested deeper under a mapping key or a
        # list item - exactly where ansible-core 2.19.11 puts the
        # fourth-stanza Origin for a nested container (live-captured).
        colon = entry_value_colon(line, dash_item ? indent + 1 : 0)
        value_start = colon ? colon + 1 : (dash_item ? indent + 2 : nil)
        if vs = value_start
          value = line[vs..]
          matched = span ? span_text_matches?(value, span) : (var ? template_span_refs_var?(line, var) : false)
          if matched
            found = {key_origin, {eidx, value_column(line, vs)}}
            return found unless require_unique
            # A message-derived name is only a hint: one match is the
            # failing entry, two or more leave it ambiguous and keep the
            # three-stanza block rather than mislabel an Origin.
            return nil if unique_match
            unique_match = found
          end
        end
        eidx += 1
      end
      unique_match
    end

    # The colon that separates a block entry's own key from its value:
    # the first one outside `{{ }}`/`{% %}` spans, quoted strings and
    # flow collections, followed by whitespace or end-of-line the way
    # YAML's own scanner requires. A plain scalar list item
    # (`- "{{ x['a:b'] }}"`) has none, so its value token follows the
    # dash instead.
    private def entry_value_colon(line : String, start : Int32) : Int32?
      depth = 0
      quote = nil
      i = start
      while i < line.size
        char = line[i]
        if q = quote
          if char == '\\'
            i += 2
            next
          elsif char == q
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '{'
          depth += 1
        elsif char == '}'
          depth -= 1 if depth > 0
        elsif char == ':' && depth == 0 && (i + 1 >= line.size || line[i + 1].whitespace?)
          return i
        end
        i += 1
      end
      nil
    end

    # Whether *value* (one block entry's text after its key colon or
    # list dash) carries the failing span the substitutor recorded. The
    # span travels through the container's JSON wire, where a double
    # quote inside the expression is backslash-escaped, and the source
    # may lay the same expression out with different whitespace - both
    # forms are compared, plus a whitespace-insensitive fallback.
    private def span_text_matches?(value : String, span : String) : Bool
      needle = span.strip
      return false if needle.empty?
      return true if value.includes?(needle)
      unescaped = needle.gsub("\\\"", "\"")
      return true if unescaped != needle && value.includes?(unescaped)
      compact = value.gsub(/\s+/, "")
      compact.includes?(needle.gsub(/\s+/, "")) ||
        (unescaped != needle && compact.includes?(unescaped.gsub(/\s+/, "")))
    end

    # The failing member a template-origin message names, when it names
    # one at all: a dict/list attribute miss or a compile-time unknown
    # filter/test. Used only when the substitutor could not record the
    # failing span, always with the unique-match requirement.
    private def failing_name_from_message(inner_msg : String) : String?
      if m = inner_msg.match(/has no attribute '([^']+)'\z/)
        return nil if m[1].empty?
        return m[1]
      end
      if m = inner_msg.match(/No (?:filter|test) named '([^']+)'\.?\z/)
        return m[1]
      end
      nil
    end

    # Stanza 4's Origin for a FLOW-style container param (`K: { ... }` /
    # `K: [ ... ]`, single-line or YAML multi-line): ansible-core
    # 2.19.11 splits these into the same four links (live-captured;
    # issue #803's block shape is only the common case), with stanza 3
    # keeping the flow value's own first character (the param's own
    # position) and stanza 4 at the failing element's value token - the
    # first non-space character after that element's preceding separator
    # (a key colon, a comma, or the opening bracket). Returns nil when
    # the param isn't a flow container or no line carries the failing
    # span, which keeps the previous three-stanza block.
    private def flow_container_value_failure_origin(lines : Array(String), from_idx : Int32, key : String, span : String?) : {Int32, Int32}?
      return nil unless span
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      key_line_idx = nil
      value_start = nil
      key_indent = 0
      idx = from_idx + 1
      while idx < lines.size
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (m = key_needle.match(line)) && (key_idx = m.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          rest = line[m.end(0)..]
          stripped = rest.strip
          if stripped.starts_with?('{') || stripped.starts_with?('[')
            key_line_idx = idx
            key_indent = line.size - line.lstrip.size
            value_start = value_column(line, m.end(0)) - 1
            break
          end
        end
        idx += 1
      end
      return nil unless key_line_idx && value_start

      lidx = key_line_idx
      start = value_start
      while lidx < lines.size
        line = lines[lidx]
        if lidx > key_line_idx
          break if line.strip.empty?
          break unless (line.size - line.lstrip.size) > key_indent
        end
        if match_idx = span_match_index(line, span, start)
          return {lidx, flow_element_token_col(line, start, match_idx) + 1}
        end
        lidx += 1
        start = 0
      end
      nil
    end

    # The first index in *line* (at or after *from*) where the failing
    # span's own text occurs. The container's JSON wire backslash-escapes
    # double quotes inside expressions, so the unescaped form is tried
    # too.
    private def span_match_index(line : String, span : String, from : Int32) : Int32?
      needle = span.strip
      return nil if needle.empty?
      search = line[from..]?
      return nil unless search
      if idx = search.index(needle)
        return from + idx
      end
      unescaped = needle.gsub("\\\"", "\"")
      if unescaped != needle && (idx = search.index(unescaped))
        return from + idx
      end
      nil
    end

    # The first non-space character after the separator that opens the
    # failing element: a key's colon, a comma, or the container's own
    # opening bracket. The scan stops at the span's own start so the
    # element's braces/quotes never count as separators.
    private def flow_element_token_col(line : String, start : Int32, match_idx : Int32) : Int32
      last_sep = start - 1
      quote = nil
      i = start
      while i < match_idx && i < line.size
        char = line[i]
        if q = quote
          if char == '\\'
            i += 2
            next
          elsif char == q
            quote = nil
          end
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == ':' || char == ',' || char == '[' || char == '{'
          last_sep = i
        end
        i += 1
      end
      tok = last_sep + 1
      while tok < line.size && line[tok].whitespace?
        tok += 1
      end
      tok
    end

    # Whether any `{{ ... }}` expression or `{% ... %}` block tag in
    # *line* names *var* as a whole identifier: substring neighbours
    # must not count (a failing MYSQL_PASSWORD value shapes the Origin, a
    # neighbouring MYSQL_PASSWORDS line must not take its place). Block
    # tags matter for a container entry like `b: "{% if var %}x{% endif
    # %}"`, whose undefined failure ansible also chains one level deeper
    # with the value token's Origin (live-captured 2.19.11).
    private def template_span_refs_var?(line : String, var : String) : Bool
      return false unless line.includes?("{{") || line.includes?("{%")
      word = /\b#{Regex.escape(var)}\b/
      { {"{{", "}}"}, {"{%", "%}"} }.each do |delimiters|
        open, close = delimiters
        pos = 0
        while start = line.index(open, pos)
          stop = line.index(close, start + 2)
          break unless stop
          return true if line[(start + 2)...stop].match(word)
          pos = stop + 2
        end
      end
      false
    end

    # The unique var-layer DEFINITION whose templated own value (a plain
    # `{{ }}` string or a full Jinja template with `{%`/`{#` tags) strictly
    # fails with "'#{missing}' is undefined" - the Origin real
    # 2.19.11 points an [ERROR] chain's variable-templating link at when
    # the missing name is reached through such a var (`server_ip: "{{
    # bind_addr }}"` consumed by template:- live-captured). Shared with
    # chain_value_failure_stanza (the task-arg finalization chain's
    # fourth stanza): same layer merge, same exactly-one-match
    # protection - ambiguous or lineage-less definitions (extra vars,
    # inventory) yield nil so no origin ever gets mislabeled.
    private def undef_chain_var_origin(task : Task, missing : String, reachable_from : String? = nil, first_leaf : Bool = false, host : Host? = nil) : FileVarOrigin?
      value_failure_var_origin(task, "'#{missing}' is undefined", skip_key: missing, required_text: missing, reachable_from: reachable_from, first_leaf: first_leaf, host: host)
    end

    # The DEFINING site real pins a conditional failure's bare missing-name
    # record at (see ConditionalUndefinedCause): a var-layer definition whose
    # own value fails to render on that name, else the task's own `vars:`
    # entry that reads it. BOTH conditional emitters - the when:/until: chain
    # here and assert's that: chain in ResultDisplay - resolve through this
    # one method, so they agree on the site and on when a third record exists
    # at all (issue #2417).
    private def conditional_undefined_cause_origin(task : Task, missing : String, reachable_from : String?) : FileVarOrigin?
      origin = undef_chain_var_origin(task, missing, reachable_from: reachable_from) ||
               task_var_reference_origin(task, missing, reachable_from: reachable_from)
      return nil unless origin && origin.column > 0 && File.file?(origin.path)
      origin
    end

    # The task's own `vars:` entry whose VALUE reads *missing* as a whole
    # identifier - real labels a chain cause reached through such a value at
    # that value's own source position when no var-layer DEFINITION of the
    # missing name exists to point at (issue #2378:
    # `vars: {json_item: "{{ item | from_json }}"}` under a `when:` reading
    # json_item, with `item` the task's never-bound loop variable, pins the
    # cause at the json_item value - live-verified vs 2.21.6). nil when no
    # single entry matches, so an ambiguous shape keeps the two-record block
    # undef_chain_var_origin's own scan leaves it with.
    private def task_var_reference_origin(task : Task, missing : String, reachable_from : String? = nil) : FileVarOrigin?
      return nil if reachable_from && reachable_from.matches?(/(?<![A-Za-z0-9_])#{Regex.escape(missing)}(?![A-Za-z0-9_])/)
      matches = [] of FileVarOrigin
      task.vars.each do |key, value|
        next if key == missing
        raw = value.raw
        next unless raw.is_a?(String) && whole_identifier_text?(raw, missing)
        origin = task.vars_origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
      end
      matches.size == 1 ? matches[0] : nil
    end

    # The unique var-layer DEFINITION whose templated own value (a plain
    # `{{ }}` string or a full Jinja template with `{%`/`{#` tags)
    # strictly fails with EXACTLY *message* - the general form of the
    # "'x' is undefined" scan above, also reached for failures whose
    # message is the value's own text (`undef(hint=...)`'s hint,
    # deekayen.cert_checker round 5460361's validate-args [ERROR]
    # chain). Same layer merge, same exactly-one-match protection -
    # ambiguous or lineage-less definitions (extra vars, inventory)
    # yield nil so no origin ever gets mislabeled.
    # REACHABLE_FROM: the failing param's raw text, when the caller knows
    # it - real 2.19.11 resolves a chain's Origin through the vars the
    # failing arg actually references, transitively, so sibling vars
    # failing with the SAME message but unreachable from that arg don't
    # make the origin ambiguous (issue #36: a role default
    # `jail_name: '{{ jail_net_ip }}'` plus an unrelated role var also
    # mentioning `jail_net_ip` kept the stanza hidden). nil (callers
    # without the param text) keeps the previous all-layers behaviour.
    private def value_failure_var_origin(task : Task, message : String, skip_key : String? = nil, required_text : String? = nil, reachable_from : String? = nil, first_leaf : Bool = false, host : Host? = nil) : FileVarOrigin?
      # include_vars values sit below -e, so -e is left out here and
      # applied after them.
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      merge_author_var_layers(task, merged, origins, include_extra: false)
      # include_vars: file values are baseB - final words below extra vars -
      # and their per-key origins point at the included file's own value
      # lines, so a chain stanza reached through an included var (issue
      # 415: dotnet_deps loaded from vars/Ubuntu.yml) is only findable
      # with this layer merged; its siblings the failing leaf references
      # (dotnet_libcurl) are included vars too, so without it the leaf's
      # re-render fails "'dotnet_libcurl' is undefined" and never
      # reproduces the dict-miss message the scan must match exactly.
      if h = host
        included = @included_vars[h.name]?
        merge_var_layer(merged, origins, included, included ? @included_var_origins[h.name]? : nil)
      end
      merge_var_layer(merged, origins, @extra_vars, @extra_var_origins)

      # The lazy-dict miss comes from subscripting the `groups` magic var,
      # which no var layer carries - without it the re-render fails on
      # `'groups' is undefined` instead and never reproduces the message.
      # The same applies to the NON-empty subscript miss on the same magic
      # var: `groups` is always defined in real ansible (2.19.11), so
      # injecting it only lets the exactly-one-match scan below see the
      # actual dict-miss failure rather than a spurious undefined.
      # A plain "'x' is undefined" needs it for the same reason: a
      # definition that subscripts `groups` with an unset key fails on that
      # KEY's own variable (`groups[pacemaker_cluster_group]`,
      # skriptfabrik.pacemaker's vars/main.yml, issue #2410), and without
      # `groups` the re-render blames the magic var instead, matching no
      # definition and hiding the chain link real ansible prints.
      if message.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object'") ||
         message.starts_with?("object of type '") ||
         message.matches?(/\A'[A-Za-z_][A-Za-z0-9_]*' is undefined\z/)
        merged["groups"] ||= JSON::Any.new(build_groups)
      end

      # A dict-attribute miss can bottom out in a FACT rather than any
      # var layer (issue #587: `ansible_env.TEMP` on a Linux host) -
      # facts live outside every layer merged above, so without them the
      # re-render of the defining value fails with "'x' is undefined"
      # instead of the dict-miss and the scan never reproduces the
      # message. Facts sit at ansible's lowest precedence, so they never
      # override a var layer's own value here.
      if h = host
        if facts = @facts[h.name]?
          facts.each { |key, value| merged[key] ||= value }
        end
        # The same facts under the `ansible_facts.<name>` spelling
        # (issue #3023: a defining value that subscripts a literal dict
        # with `ansible_facts.os_family` failed its re-render on
        # `'ansible_facts' is undefined` and lost the chain's third
        # record; real's `ansible_facts` dict is the unprefixed fact
        # keys, always present even when empty).
        merged["ansible_facts"] ||= JSON::Any.new(facts_dict_for(h.name))
        # The same gap for a miss that bottoms out in a HOSTVARS entry
        # (`hostvars[inventory_hostname]['ansible_' + iface]` on a host
        # without that interface): real names the per-host HostVarsVars
        # wrapper, and neither `hostvars` nor the `inventory_hostname`
        # that selects the entry is carried by a var layer (issue #1846,
        # mrlesmithjr.ansible_freeipa_server's freeIPA_server_ip_address).
        if message.starts_with?("object of type '")
          merged["hostvars"] ||= JSON::Any.new(build_hostvars)
          merged["inventory_hostname"] ||= JSON::Any.new(h.name)
        end
        # Registered results sit outside every var layer too, and a
        # definition that reads one is the same shape (#2346:
        # buluma.perforce's `_perforce_key_dir: "{{
        # _perforce_rpm_key_dir.path }}"`, whose re-render without the
        # registered dict failed "'_perforce_rpm_key_dir' is undefined"
        # instead of the attribute miss the message names). Only names no
        # layer defines are added, so no candidate's own resolution
        # changes - the registered value is only there for the re-render.
        if message.starts_with?("object of type '")
          @registered_vars[h.name]?.try(&.each { |key, value| merged[key] ||= value })
        end
      end

      reachable = candidate_reachable_keys(merged, reachable_from)

      # One substitutor for the whole scan (Refs #3299 perf follow-up):
      # merged is fully built above and only read below, so the
      # per-candidate `VarSubstitutor.new` needs no fresh instance.
      substitutor = VarSubstitutor.new(vars: merged)
      matches = [] of {String, FileVarOrigin, String?}
      merged.each do |key, value|
        next if skip_key && key == skip_key
        next if reachable && !reachable.includes?(key)
        raw = value.raw
        if raw.is_a?(String)
          # Block-tag values qualify too (issue #418,
          # andrewrothstein.openjdk's openjdk_install_subdir mixes `{{ }}`
          # spans with a `{% if openjdk_app == "jre" %}` tag and bottoms
          # out at 'openjdk_app' is undefined - real 2.19.11 still points
          # the chain's inner Origin at that definition). The pre-filter
          # only keeps the strict re-render off non-templated text; the
          # exact-message match below, not this gate, is what keeps a
          # candidate from being mislabeled.
          next unless (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
                      !UnsafeValues.verbatim?(raw)
          next if required_text && !whole_identifier_text?(raw, required_text)
          next if raw.includes?("lookup(") || raw.includes?("query(")
          origin = origins[key]?
          next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
          begin
            substitutor.substitute(raw, strict: true)
          rescue e : UndefinedVariableError
            next unless e.message == message
            matches << {key, origin, raw}
          rescue e : VariableSubstitutor::FilterEngine::UnknownFilterError
            # A filter NAME the engine cannot resolve is a Jinja compile
            # failure, which every caller words with the "Syntax error in
            # template: " prefix; a filter that WAS found and raised
            # (FilterFailureError) is a runtime failure no definition scan
            # should claim.
            next if e.is_a?(VariableSubstitutor::FilterEngine::FilterFailureError)
            next unless TemplateSyntaxErrorText.wrap(e.message.to_s) == message
            matches << {key, origin, raw}
          rescue e : VariableSubstitutor::UnknownTestError
            next unless TemplateSyntaxErrorText.wrap(e.message.to_s) == message
            matches << {key, origin, raw}
          rescue ex
            raise ex unless render_failure?(ex)
            # A `{%`-bearing value can fail to render in ways no
            # undefined-name report describes (a template syntax error);
            # the scan only runs on error-display paths, so such a
            # candidate just drops out.
            nil
          end
        else
          # A container-typed definition (a list of lazily-templated
          # items, a dict of templated values): the failing link lives in
          # a LEAF, and real's lineage points the innermost stanza at the
          # LEAF's own source position (issue #218:
          # `docker_users: ["{{ sudoer }}"]` under `when: docker_users`
          # -> Origin at the item, defaults main.yml:31:5 - not the
          # `docker_users:` key line). The same gates as the string scan
          # apply per leaf; the exactly-one-match rule protects against
          # ambiguity the same way.
          origin = origins[key]?
          next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
          next unless leaf_pos = failing_container_leaf_pos(key, value, message, required_text, merged, origin.path, substitutor, first_leaf: first_leaf)
          matches << {key, FileVarOrigin.new(origin.path, leaf_pos[0], leaf_pos[1]), nil}
        end
      end
      matches = innermost_failing_vars(matches, merged) if matches.size > 1
      matches.size == 1 ? matches[0][1] : nil
    end

    # Narrows several definitions whose strict render fails with the SAME
    # message down to the INNERMOST one, which is the definition real
    # ansible's chain stanza names: templating a value that reads another
    # failing definition raises INSIDE that other value, so the failing
    # templating operation is the one whose own declaration sits deepest
    # (live-verified vs 2.21.6: `a: "{{ b }}"` / `b: "{{ d.missing }}"`
    # consumed by `loop: "{{ a }}"` reports b's value token, both for a
    # bare source and for one behind a filter chain, issue #2432). The
    # chain can pass through INTERMEDIATE definitions that do not
    # themselves mention the missing name (issue #2995:
    # `environment_path: "{{ envs_path }}/{{ project_name }}--{{ branch }}"`
    # reaches `project_home: "...{{ project_name }}"` via `envs_path:
    # "{{ project_home }}/envs"`), so reachability is transitive over the
    # merged var values rather than a direct mention check. Only
    # candidates a candidate can reach can be ruled out, so independent
    # definitions failing alike (or mutually referencing ones) stay
    # ambiguous (no origin rather than a mislabeled one), and a container
    # leaf carries no text to inspect and therefore keeps the ambiguity it
    # had.
    private def innermost_failing_vars(matches : Array({String, FileVarOrigin, String?}), merged : Hash(String, JSON::Any)) : Array({String, FileVarOrigin, String?})
      referenced = {} of String => Set(String)
      matches.each do |(key, _, text)|
        next unless text
        referenced[key] = transitively_referenced_var_keys(merged, text)
      end
      matches.reject do |(key, _, text)|
        next false unless text
        reach = referenced[key]?
        next false unless reach
        matches.any? do |(other_key, _, other_text)|
          next false if other_key == key
          next false unless reach.includes?(other_key)
          other_reach = other_text ? referenced[other_key]? : nil
          !(other_reach && other_reach.includes?(key))
        end
      end
    end

    # Keys in *merged* reachable by following variable references through
    # *seed*'s text and the intermediate string values, with Jinja string
    # literals stripped so `select('search', 'rel=.last.')` cannot pass
    # for a reference. The stripping applies only to string literals
    # INSIDE template spans (`{{ }}`/`{% %}`) and to quoted literals in a
    # bare expression seed (a `when:`-style clause): a seed that is
    # itself quoted source text (`"{{ nvm_user }}"`, the raw keyword
    # value line) keeps its identifiers, because those outer quotes are
    # YAML/keyword-value quoting, not Jinja literals (issue #3290's
    # regression: blanking them emptied the reachable set and the
    # defaults definition fell out of the candidate scan).
    private def transitively_referenced_var_keys(merged : Hash(String, JSON::Any), seed : String) : Set(String)
      reachable = Set(String).new
      frontier = [] of String
      scan_var_references(seed, merged, reachable, frontier)
      until frontier.empty?
        raw = merged[frontier.shift].raw
        next unless raw.is_a?(String)
        scan_var_references(raw, merged, reachable, frontier)
      end
      reachable
    end

    # The identifiers *text* references, for the reachability BFS above:
    # one pass that drops Jinja string literals (and `{# #}` comments)
    # and keeps everything else - template-span code, bare-expression
    # code, and the plain text a seed carries outside any span (a
    # `lookup('vars', ...)` seed suffix names vars there). A quote opens
    # a literal only where a Jinja string could start: inside a span, or
    # outside one when the previous character is not part of a word (so
    # an apostrophe in template-file prose cannot swallow a span) - and
    # never outside a span when the quoted region itself holds a template
    # (the keyword-value source line above, or an inline-dict param's
    # `"password": "{{ grid_pass }}"`): that is source quoting, and the
    # template inside it is a real reference. A literal opened OUTSIDE a
    # span also ends at the newline, so prose quotes in a template file
    # cannot swallow the rest of the file either.
    private def scan_var_references(text : String, merged : Hash(String, JSON::Any), reachable : Set(String), frontier : Array(String)) : Nil
      code = String.build do |io|
        size = text.size
        i = 0
        in_template = false
        in_comment = false
        quote : Char? = nil
        triple = false
        quote_in_template = false
        while i < size
          ch = text[i]
          if in_comment
            if ch == '#' && text[i + 1]? == '}'
              in_comment = false
              i += 2
            else
              i += 1
            end
            next
          end
          if q = quote
            if ch == '\n' && !quote_in_template && !triple
              quote = nil
              next
            end
            if triple
              if ch == q && text[i + 1]? == q && text[i + 2]? == q
                quote = nil
                triple = false
                i += 3
              else
                i += 1
              end
            elsif ch == '\\'
              i += 2
            elsif ch == q
              quote = nil
              i += 1
            else
              i += 1
            end
            next
          end
          if !in_template && ch == '{' && (nxt = text[i + 1]?)
            case nxt
            when '{', '%'
              in_template = true
              i += 2
              next
            when '#'
              in_comment = true
              i += 2
              next
            end
          end
          if in_template && ch == '}' && text[i + 1]? == '}'
            in_template = false
            i += 2
            next
          end
          if in_template && ch == '%' && text[i + 1]? == '}'
            in_template = false
            i += 2
            next
          end
          if (ch == '\'' || ch == '"') && (in_template || !word_char?(i > 0 ? text[i - 1] : nil)) &&
             (in_template || !quoted_region_has_template?(text, i))
            quote = ch
            quote_in_template = in_template
            triple = text[i + 1]? == ch && text[i + 2]? == ch
            i += triple ? 3 : 1
            next
          end
          io << ch
          i += 1
        end
      end
      code.scan(/[A-Za-z_][A-Za-z0-9_]*/).each do |match|
        id = match[0]
        frontier << id if merged.has_key?(id) && reachable.add?(id)
      end
    end

    private def word_char?(ch : Char?) : Bool
      return false unless ch
      ch.alphanumeric? || ch == '_'
    end

    # Whether the quoted region starting at *from* (a quote character)
    # contains a template delimiter before its matching close quote -
    # the shape of a seed whose outer quotes are source quoting around
    # a template (`"{{ nvm_user }}"`), as opposed to a Jinja string
    # literal that merely starts the text.
    private def quoted_region_has_template?(text : String, from : Int32) : Bool
      quote = text[from]
      j = from + 1
      while j < text.size
        ch = text[j]
        if ch == '\\'
          j += 2
          next
        end
        return true if ch == '{' && (nxt = text[j + 1]?) && (nxt == '{' || nxt == '%' || nxt == '#')
        break if ch == quote
        j += 1
      end
      false
    end

    # The source position of the unique string leaf inside a container
    # var's value whose strict render fails with EXACTLY *message* - the
    # leaf's own mark in the defining file's YAML source map (an item of
    # a list, a dict value), the position real 2.19.11's lineage points
    # the innermost chain stanza at for a failure reached through the
    # container. nil on zero failing leaves - or, without FIRST_LEAF, on
    # multiple ones - or when the file's source map has no unambiguous
    # node for the leaf's path: the exactly-one-match rule every origin
    # scan here follows, so no origin is ever mislabeled. With FIRST_LEAF
    # set, the FIRST failing leaf in document order wins instead: real
    # templates the container's leaves in document order and stops at the
    # first failure, so for a loop source reaching a container with
    # several failing leaves that first one is the Origin it reports
    # (issue #359) - a scan that stopped on ambiguity would mislabel the
    # stanza at an unrelated var instead.
    private def failing_container_leaf_pos(key : String, value : JSON::Any, message : String, required_text : String?, vars : Hash(String, JSON::Any), file_path : String, substitutor : VarSubstitutor, first_leaf : Bool = false) : {Int32, Int32}?
      suffixes = [] of String
      collect_failing_leaf_paths(value, message, required_text, vars, [] of String, suffixes, substitutor)
      # FIRST_LEAF skips the exactly-one requirement: collect walks in
      # document order, so suffixes[0] is real's first failing leaf.
      return nil if suffixes.empty?
      return nil if suffixes.size > 1 && !first_leaf
      map = cached_yaml_source_map(file_path)
      positions = map.all_suffix_at?("#{key}/#{suffixes[0]}")
      return nil unless positions.size == 1
      positions[0]
    end

    # The "<key>/<index>"-style path suffixes of every string leaf inside
    # *value* whose strict render fails with EXACTLY *message*, walked in
    # the container's own shape (list indices, dict keys, nested
    # containers recurse). The same gates as the string scan above apply
    # per leaf; a scan failure of any other kind is skipped, never
    # propagated - this scan only runs on error-display paths.
    private def collect_failing_leaf_paths(value : JSON::Any, message : String, required_text : String?, vars : Hash(String, JSON::Any), path : Array(String), matches : Array(String), substitutor : VarSubstitutor) : Nil
      case raw = value.raw
      when Array
        raw.each_with_index do |item, idx|
          collect_failing_leaf_paths(item, message, required_text, vars, path + [idx.to_s], matches, substitutor)
        end
      when Hash
        raw.each do |key, item|
          collect_failing_leaf_paths(item, message, required_text, vars, path + [key], matches, substitutor)
        end
      when String
        return unless (raw.includes?("{{") || raw.includes?("{%") || raw.includes?("{#")) &&
                      !UnsafeValues.verbatim?(raw)
        return if required_text && !whole_identifier_text?(raw, required_text)
        return if raw.includes?("lookup(") || raw.includes?("query(")
        begin
          substitutor.substitute(raw, strict: true)
        rescue e : UndefinedVariableError
          matches << path.join("/") if e.message == message
        rescue ex
          raise ex unless render_failure?(ex)
          nil
        end
      end
    end

    # Real's chain Origin stays unambiguous when a candidate value only
    # mentions the missing name inside a LONGER identifier: with
    # `acme_certificate_domains: '{{ domains }}'` missing `domains`,
    # `acme_certificate_key_name`'s value (which names
    # `acme_certificate_domains`) is not a second defining site the way
    # a bare substring match would make it (issue #500) - real still
    # reports the fourth chain stanza, so the scan must count the name
    # as a whole identifier only.
    # The index of the next `key=` occurrence in *line* standing as a
    # whole token - at the line start or right after whitespace - or nil.
    # A first hit embedded in a longer identifier (`xkey=1 key=2` for key
    # `key`) is skipped for the next occurrence instead of failing the
    # whole branch the way a single first-occurrence `index` did.
    private def index_key_equals(line : String, key : String, from : Int32 = 0) : Int32?
      needle = "#{key}="
      pos = from
      while (idx = line.index(needle, pos))
        return idx if idx == 0 || line[idx - 1].whitespace?
        pos = idx + 1
      end
      nil
    end

    private def whole_identifier_text?(raw : String, required_text : String?) : Bool
      return true unless required_text
      word = @whole_identifier_regex_cache[required_text] ||=
        Regex.new("(?<![A-Za-z0-9_])#{Regex.escape(required_text)}(?![A-Za-z0-9_])")
      raw.matches?(word)
    end

    # The unique var-layer DEFINITION whose raw value is an encrypted
    # vault blob the supplied secrets cannot open - the Origin real
    # 2.19.11 points an arg-finalization [ERROR] chain's undecryptable-
    # variable link at, the `!vault` token of the defining vars file
    # (live-captured). Same layer merge and exactly-one-match protection
    # as value_failure_var_origin; each candidate blob is probed through
    # the substitutor so a secret that DOES decrypt it drops out, and an
    # ambiguous or lineage-less definition yields nil so no origin gets
    # mislabeled.
    private def vault_value_failure_origin(task : Task, key : String, host : Host) : FileVarOrigin?
      seed = task.params[key]?
      return nil unless seed.is_a?(String)
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      # A vars_files entry can hold the failing `!vault` value too (issue #196).
      merge_author_var_layers(task, merged, origins,
        vars_files: load_vars_files(host),
        vars_files_origins: @vars_files_origins_cache[vars_files_cache_key(host)]?)

      reachable = candidate_reachable_keys(merged, seed)
      # One substitutor for the whole probe scan (Refs #3299 perf
      # follow-up): merged is fully built above and only read below.
      substitutor = VarSubstitutor.new(vars: merged)
      matches = [] of FileVarOrigin
      merged.each do |name, value|
        next if reachable && !reachable.includes?(name)
        raw = value.raw
        next unless raw.is_a?(String) && raw.includes?("$ANSIBLE_VAULT")
        origin = origins[name]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        begin
          substitutor.substitute(raw, strict: true)
        rescue VarSubstitutor::UndecryptableVaultError
          matches << origin
        rescue ex
          raise ex unless render_failure?(ex)
          next
        end
      end
      matches.size == 1 ? matches[0] : nil
    end

    # Keys of MERGED transitively reachable from a failing param's text:
    # the identifiers named in the seed text itself, then - through each
    # reached var's own string value - the identifiers that var names,
    # until nothing new appears (a visited set, so definition cycles
    # terminate). Anything undefined in MERGED (the missing name itself)
    # drops out here; only existing candidate layers survive.
    private def candidate_reachable_keys(merged : Hash(String, JSON::Any), seed : String?) : Set(String)?
      return nil unless seed
      transitively_referenced_var_keys(merged, seed)
    end

    # The _ansible_undef_chain_origin ResultDisplay asks for: a template
    # action's undefined-variable failure (the crash-shaped one, see
    # ActionResult#crash_failure's *undef_chain*) points its second chain
    # link at the failing VALUE's DEFinition (`server_ip: "{{ bind_addr
    # }}"`) rather than the template file, exactly matching real
    # 2.19.11's chain for the same playbook. nil = leave the crash shape's
    # template-file default in place (no unique origin to show).
    # REACHABLE_FROM: the failing template's own source text when the caller
    # knows it, so the definition scan only considers vars that template can
    # actually reach (see value_failure_var_origin).
    private def undef_chain_origin_block(task : Task, bare_msg : String, template_path : String? = nil, *, reachable_from : String? = nil) : String?
      if bare_msg.starts_with?(DO_TAG_SYNTAX_PREFIX)
        origin = do_tag_var_origin(task, bare_msg, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      if m = TemplateSyntaxErrorText.unknown_filter_name(bare_msg)
        origin = unknown_filter_var_origin(task, m, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      if m = TemplateSyntaxErrorText.unknown_test_name(bare_msg)
        origin = unknown_test_var_origin(task, m, template_path)
        return nil unless origin
        return ErrorBlock.origin_context(origin.path, origin.line, origin.column)
      end
      m = bare_msg.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
      return nil unless m
      origin = undef_chain_var_origin(task, m[1], reachable_from)
      return nil unless origin
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    DO_TAG_SYNTAX_PREFIX = TemplateSyntaxErrorText.wrap(Krikri::TemplateDoTagScanner::UNKNOWN_TAG_DO)

    # The layered role-var merge used by the var-definition origin scans
    # below (do_tag/unknown-filter/unknown-test): real's author-layer
    # precedence order (see #merge_author_var_layers), returning
    # {merged values, per-name origins}.
    private def merged_role_var_layers(task : Task) : {Hash(String, JSON::Any), Hash(String, VarOrigin)}
      merged = {} of String => JSON::Any
      origins = {} of String => VarOrigin
      merge_author_var_layers(task, merged, origins)
      {merged, origins}
    end

    # The unique var-layer definition whose own text holds a `{% do %}` tag
    # failing with EXACTLY *message* - ansible-core compiles the value when
    # the template reads it and points the chain's inner Origin at that
    # definition (live-verified, issue #322: defaults/main.yml's
    # `chainsmith_cert_files: |`). Same exactly-one-match rule as the other
    # origin scans, so an ambiguous definition yields nil.
    # Many role vars can carry the same `{% do %}` failure; ansible names the
    # one the template actually reads, so definitions whose key the template
    # *source* mentions win when exactly one does.
    private def do_tag_var_origin(task : Task, message : String, template_path : String? = nil) : FileVarOrigin?
      merged, origins = merged_role_var_layers(task)
      bare = TemplateSyntaxErrorText.detail(message)
      source = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      matches = [] of FileVarOrigin
      named = [] of FileVarOrigin
      merged.each do |key, value|
        raw = value.raw
        next unless raw.is_a?(String) && Krikri::TemplateDoTagScanner.do_tag_error(raw) == bare
        origin = origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
        named << origin if source && source.matches?(/(?<![A-Za-z0-9_])#{Regex.escape(key)}(?![A-Za-z0-9_])/)
      end
      return named[0] if named.size == 1
      matches.size == 1 ? matches[0] : nil
    end

    # The var-layer definition whose own value uses the unknown filter the
    # supplied *name* failed with: ansible-core compiles the variable when
    # the template reads it, so the same uncaught TemplateAssertionError
    # chain shape as the {% do %} case points its inner Origin at that
    # definition (live-verified vs 2.19.11, issue #709 - vars/main.yml's
    # `x | version_compare('9','>=')`, the caret at the value token). Same
    # layered merge and exactly-one-match protection as do_tag_var_origin.
    # Many role vars can carry the same filter name; ansible names the one
    # the template reads FIRST, so among definitions whose key the template
    # source mentions the earliest first-occurrence wins, and only when the
    # template names none of them does a sole match stand.
    private def unknown_filter_var_origin(task : Task, filter_name : String, template_path : String? = nil) : FileVarOrigin?
      unknown_name_var_origin(task, Regex.new("\\|\\s*#{Regex.escape(filter_name)}(?![A-Za-z0-9_.])"), template_path)
    end

    # Same scan for a test NAME (`x is bogus_test`, `x is not bogus_test`):
    # Jinja resolves test names at compile time just like filter names, so
    # the chain real prints has the identical shape (live-verified vs
    # 2.21.6, the caret at the defining value token).
    private def unknown_test_var_origin(task : Task, test_name : String, template_path : String? = nil) : FileVarOrigin?
      unknown_name_var_origin(task, Regex.new("\\bis\\s+(?:not\\s+)?#{Regex.escape(test_name)}(?![A-Za-z0-9_.])"), template_path)
    end

    private def unknown_name_var_origin(task : Task, use_pattern : Regex, template_path : String?) : FileVarOrigin?
      merged, origins = merged_role_var_layers(task)
      source = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      matches = [] of FileVarOrigin
      named = [] of {FileVarOrigin, Int32}
      merged.each do |key, value|
        raw = value.raw
        next unless raw.is_a?(String) && raw.matches?(use_pattern)
        origin = origins[key]?
        next unless origin.is_a?(FileVarOrigin) && origin.column > 0 && File.file?(origin.path)
        matches << origin
        if source && (m = source.match(/(?<![A-Za-z0-9_])#{Regex.escape(key)}(?![A-Za-z0-9_])/))
          named << {origin, m.begin(0)}
        end
      end
      return named.min_by(&.[1])[0] unless named.empty?
      matches.size == 1 ? matches[0] : nil
    end

    # The executor-side hook the three action-failure result builder sites
    # call (execute_task_once, the batched loop, the handler loop): nil
    # unless the carrying result is an undefined-chain template failure
    # whose var scan resolved.
    private def undef_chain_result_origin(task : Task, action_result : ActionResult, host : Host? = nil) : String?
      return nil unless action_result.undef_chain?
      detail = action_result.error_detail?
      return nil unless detail
      undef_chain_origin_block(task, detail, action_result.error_origin?) ||
        attribute_miss_value_origin(task, detail, action_result.error_origin?, host)
    end

    # debug:'s `var:` expression failures are ACTION-level exceptions (see
    # DEBUG_VAR_EXPRESSION_PREFIX): real 2.21.6 dumps the fatal line msg-only
    # while the REGISTERED result keeps changed: false, and when the failing
    # value is itself an unrendered variable whose DEFINITION reproduces the
    # inner failure (a `{% do %}` tag in its text, an undefined name it
    # reaches) the [ERROR] chain gains one more segment pointing at that
    # definition - live-verified on both shapes, and absent for a failure
    # with no template origin of its own (a missing lookup plugin only fails
    # when rendered, so the chain stops at the `var:` value).
    private def shape_debug_var_expression_failure(task : Task, result : JSON::Any) : Nil
      hash = result.as_h?
      return unless hash
      detail = hash["_ansible_error_detail"]?.try(&.as_s?)
      return unless detail && detail.starts_with?(DEBUG_VAR_EXPRESSION_PREFIX)
      return unless debug_task?(task)
      hash["_ansible_task_error_msg_only"] = JSON::Any.new(true)
      hash["_ansible_register_changed"] = JSON::Any.new(false)
      inner = detail[DEBUG_VAR_EXPRESSION_PREFIX.size..]
      # A trust refusal is raised by evaluate_expression against the argument
      # itself, so its second and third chain records both sit at the var:
      # value token (real's obj is the finalized value carrying that
      # Origin). There is no deeper variable-definition record to look for.
      if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
        origin = hash["_ansible_debug_untrusted_origin"]?.try(&.as_s?)
        if !origin && (raw_var = task.params["var"]?) &&
           (bare = raw_var.match(/\A\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}\z/))
          # A bare reference whose target value is itself a template renders
          # to an untrusted string; real blames that value's declaration.
          origin = ResultDisplay.variable_definition_origin(task.source_file, bare[1])
        end
        origin ||= ResultDisplay.task_param_value_origin(task, "var") ||
                   ResultDisplay.module_defaults_param_value_origin(task, task.module_name || "debug", "var")
        return unless origin
        hash["_ansible_var_chain_inner"] = JSON::Any.new(inner)
        hash["_ansible_var_chain_origin"] = JSON::Any.new(origin)
        return
      end
      origin = undef_chain_origin_block(task, inner)
      return unless origin
      hash["_ansible_var_chain_inner"] = JSON::Any.new(inner)
      hash["_ansible_var_chain_origin"] = JSON::Any.new(origin)
    end

    # The template action's attribute-miss crash ("object of type 'dict'
    # has no attribute 'iteritems'", issue #451 chris1984.motd): the
    # failing expression lived in a VARIABLE's own template value - the
    # role default read through `{{ motd_content }}` in the template file,
    # so the walk marked the value as a chain-undefined leaf carrying that
    # message and the engine raised it on consumption - and real 2.19.11
    # points the chain's "caused by" Origin at that value's DEFINITION
    # (defaults/main.yml:14:15, caret at the value token), not the
    # template file the undefined-chain fallback keeps. The template
    # file's own source seeds the reachability filter, so a miss that
    # happened in the TEMPLATE file itself - real keeps the template-file
    # Origin there, live-verified - finds no var-layer candidate the
    # template never references and keeps the fallback.
    private def attribute_miss_value_origin(task : Task, detail : String, template_path : String?, host : Host?) : String?
      return nil unless detail.matches?(/\Aobject of type '.+?' has no attribute '.+?'\z/)
      seed = template_path && File.file?(template_path) ? cached_file_text(template_path) : nil
      origin = value_failure_var_origin(task, detail, reachable_from: seed, host: host, first_leaf: true)
      return nil unless origin
      ErrorBlock.origin_context(origin.path, origin.line, origin.column)
    end

    # The author-written layers every origin scan merges, lowest precedence
    # first, in the order of real VariableManager.get_vars (2.21.6, #3294):
    # play-wide role defaults, this role's defaults, play vars, vars_files,
    # play-wide (exported) role vars, this role's own vars, task vars, -e.
    # Host-scoped layers are the caller's to add.
    private def merge_author_var_layers(task : Task, merged : Hash(String, JSON::Any), origins : Hash(String, VarOrigin), include_extra : Bool = true, vars_files : Hash(String, JSON::Any)? = nil, vars_files_origins : Hash(String, VarOrigin)? = nil) : Nil
      merge_var_layer(merged, origins, @all_role_defaults, @all_role_default_origins)
      merge_var_layer(merged, origins, @dyn_public_defaults, @dyn_public_default_origins)
      merge_var_layer(merged, origins, task.role_defaults, task.role_default_origins)
      merge_var_layer(merged, origins, @play_vars, @play_var_origins)
      merge_var_layer(merged, origins, vars_files, vars_files_origins)
      merge_var_layer(merged, origins, @all_role_vars, @all_role_var_origins)
      merge_var_layer(merged, origins, @dyn_public_vars, @dyn_public_var_origins)
      merge_var_layer(merged, origins, task.role_vars, task.role_var_origins)
      merge_var_layer(merged, origins, task.vars, task.vars_origins)
      merge_var_layer(merged, origins, @extra_vars, @extra_var_origins) if include_extra
    end

    private def merge_var_layer(merged : Hash(String, JSON::Any), origins : Hash(String, VarOrigin), values : Hash(String, JSON::Any)?, layer_origins : Hash(String, VarOrigin)?) : Nil
      return unless values
      values.each do |key, value|
        merged[key] = value
        if (lo = layer_origins) && (o = lo[key]?)
          origins[key] = o
        end
      end
    end

    # ansible-core 2.19.11 warns whenever a groupby result (a
    # GroupTuple namedtuple) lands in variable storage - task-arg
    # finalization and set_fact values both count (live-verified); the
    # warning is "[WARNING]: Type 'GroupTuple' is unsupported in variable
    # storage, converting to 'list'." with an Origin block at the param
    # KEY's own position, deduplicated like Ansible's Display dedup.
    @@groupby_storage_warnings = Set(String).new

    private def warn_groupby_storage(task : Task) : Nil
      warn_storage_conversion(task,
        "[WARNING]: Type 'GroupTuple' is unsupported in variable storage, converting to 'list'.",
        @@groupby_storage_warnings) { |value| groupby_reaches_storage?(value) }
    end

    private def warn_storage_conversion(task : Task, text : String, seen : Set(String), &reaches : String -> Bool) : Nil
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)
      lines : Array(String)? = nil
      module_position : {Int32, Int32}? = nil
      module_position_computed = false
      task.params.each do |key, value|
        next unless reaches.call(value)
        lines = begin
          cached_file_lines(path)
        rescue File::Error | ArgumentError
          next
        end
        file_lines = lines || return
        unless module_position_computed
          module_position = module_key_position(file_lines, task)
          module_position_computed = true
        end
        found_module_idx, module_col = module_position || next
        param_idx, param_col = locate_param_key_position(file_lines, found_module_idx, key) ||
                               {found_module_idx, module_col}
        dedup_key = "#{path}:#{param_idx + 1}:#{param_col}"
        next unless seen.add?(dedup_key)
        STDERR.puts text
        STDERR.puts origin_context_block(path, file_lines, param_idx + 1, param_col)
        STDERR.puts
      end
    end

    # Dedup set for the Markup storage warning (see #warn_markup_storage).
    @@markup_storage_warnings = Set(String).new

    # ansible-core 2.19.11 warns when task-arg finalization stores a value
    # still tagged as a jinja2 Markup (a str subclass):
    # "[WARNING]: Type 'Markup' is unsupported in variable storage,
    # converting to 'str'." with an Origin at the param's value token,
    # deduped per loop. The producing vs soft_str-preserving filters live in
    # MARKUP_PRODUCING_FILTERS / MARKUP_STORAGE_PRESERVING_FILTERS below;
    # any other filter rebuilds a plain str, and text around a lone
    # expression never yields a whole-value Markup.
    private def warn_markup_storage(task : Task) : Nil
      warn_storage_conversion(task,
        "[WARNING]: Type 'Markup' is unsupported in variable storage, converting to 'str'.",
        @@markup_storage_warnings) { |value| markup_reaches_storage?(value) }
    end

    MARKUP_PRODUCING_FILTERS          = %w[safe escape e forceescape tojson]
    MARKUP_STORAGE_PRESERVING_FILTERS = %w[trim string default d lower upper capitalize title]

    # True when the whole param (stripped) is one `{{ ... }}` expression
    # whose chain ends on a Markup: walk the filters after the base
    # expression, a Markup-producing filter turns the state on, a
    # soft_str-preserving filter keeps whatever state it had, and any
    # other filter rebuilds a plain str (turn it off).
    private def markup_reaches_storage?(value : String) : Bool
      stripped = value.strip
      return false unless stripped.size > 4 &&
                          stripped.starts_with?("{{") && stripped.ends_with?("}}") &&
                          !stripped[2...-2].includes?("{{")
      segments = markup_filter_segments(VarSubstitutor.whole_span_expression(stripped))
      markup = false
      segments.each_with_index do |segment, idx|
        next if idx == 0
        name = markup_filter_name(segment)
        if name.in?(MARKUP_PRODUCING_FILTERS)
          markup = true
        elsif !name.in?(MARKUP_STORAGE_PRESERVING_FILTERS)
          markup = false
        end
      end
      markup
    end

    # A filter chain's `|`-separated segments split only at the chain's
    # top level: parentheses, brackets and string literals keep their
    # content together, so an argument like default('a|b') stays one
    # segment instead of ending the passthrough check early.
    private def markup_filter_segments(inner : String) : Array(String)
      segments = [] of String
      start = 0
      depth = 0
      quote = nil
      inner.each_char_with_index do |char, idx|
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"'
            quote = char
          when '(', '[', '{'
            depth += 1
          when ')', ']', '}'
            depth -= 1
          when '|'
            if depth.zero?
              segments << inner[start...idx].strip
              start = idx + 1
            end
          end
        end
      end
      segments << inner[start..].strip
      segments
    end

    # A chain segment's filter name: the leading identifier it is spelled
    # with ("default" in default('q')); "" when the segment doesn't spell
    # a filter name.
    private def markup_filter_name(segment : String) : String
      (match = segment.match(/\A[A-Za-z_][A-Za-z0-9_]*/)) ? match[0] : ""
    end

    # The shape a groupby chain hands to storage. do_groupby yields a LIST
    # of GroupTuple pairs; indexing (or first/last) reaches ONE pair, and
    # any further element access - `[0][0]`, `.0`, `.grouper`, `.list`,
    # `first | first` - leaves the pair behind. Ansible's storage warning
    # fires exactly when a pair is still there, so a value extracted from
    # one does not warn (live-verified vs 2.21.6, issue #2805).
    private enum GroupbyShape
      Pairs
      Pair
      Other
    end

    # Whether a groupby result survives to the value's storage: walk the
    # chain after each `groupby(...)` call and warn when it still yields a
    # pair. A tail this walker cannot parse keeps the earlier text-level
    # approximation: only a chain segment that clearly rebuilds the value
    # (map and the scalar extractors) suppresses the warning.
    private def groupby_reaches_storage?(value : String) : Bool
      offset = 0
      while (rel = value.index("groupby(", offset))
        offset = rel + "groupby(".size
        tail = groupby_chain_tail(value, rel) || next
        case groupby_chain_shape(tail)
        when GroupbyShape::Pairs, GroupbyShape::Pair then return true
        when GroupbyShape::Other                     then next
        else
          return true unless tail.matches?(/\|\s*(map|length|count|sum|join|first|last|min|max)\b/)
        end
      end
      false
    end

    # The text a groupby call's chain continues with, up to the end of the
    # enclosing `{{ }}` expression, or nil when the call is unterminated.
    private def groupby_chain_tail(value : String, call_start : Int32) : String?
      rest = value[(call_start + "groupby(".size)..]
      depth = 1
      close = nil
      rest.each_char_with_index do |char, idx|
        depth += 1 if char == '('
        if char == ')' && (depth -= 1) == 0
          close = idx
          break
        end
      end
      return nil unless close
      rest[(close + 1)..].split("}}").first
    end

    # The shape the tail leaves, or nil when it uses syntax the walker does
    # not model (the caller then falls back to the old approximation).
    private def groupby_chain_shape(tail : String) : GroupbyShape?
      shape = GroupbyShape::Pairs
      index = 0
      while index < tail.size
        case tail[index]
        when ' ', '\t', ')'
          index += 1
        when '|'
          index += 1
          while index < tail.size && tail[index].whitespace?
            index += 1
          end
          name = tail[index..].match(/\A[A-Za-z_][A-Za-z0-9_.]*/).try(&.[0]) || return nil
          index += name.size
          index = groupby_skip_parens(tail, index) if index < tail.size && tail[index] == '('
          shape = groupby_filter_shape(name, shape)
        when '.'
          index += 1
          name = tail[index..].match(/\A[A-Za-z0-9_]+/).try(&.[0]) || return nil
          index += name.size
          shape = GroupbyShape::Other
        when '['
          close = groupby_bracket_close(tail, index) || return nil
          content = tail[(index + 1)...close].strip
          shape = groupby_index_shape(content, shape)
          index = close + 1
        else
          return nil
        end
      end
      shape
    end

    # A filter segment's effect: only a sequence filter keeps the pairs;
    # first/last reach one pair, and anything else (map, a scalar extractor,
    # attr) rebuilds the value. default only returns its input, so it keeps
    # whatever shape it was given.
    private def groupby_filter_shape(name : String, shape : GroupbyShape) : GroupbyShape
      case shape
      when GroupbyShape::Pairs
        case name
        when "first", "last"
          GroupbyShape::Pair
        when "default", "d", "list", "reverse", "sort", "unique", "groupby", "batch"
          GroupbyShape::Pairs
        else
          name.starts_with?("select") || name.starts_with?("reject") ? GroupbyShape::Pairs : GroupbyShape::Other
        end
      when GroupbyShape::Pair
        name == "default" || name == "d" ? GroupbyShape::Pair : GroupbyShape::Other
      else
        GroupbyShape::Other
      end
    end

    # Indexing a pair sequence gives one pair, unless the subscript is a
    # slice; indexing a pair's element leaves the pair.
    private def groupby_index_shape(content : String, shape : GroupbyShape) : GroupbyShape
      return GroupbyShape::Other unless shape.pairs?
      content.includes?(':') ? GroupbyShape::Pairs : GroupbyShape::Pair
    end

    # The `]` matching the `[` at *open*, honoring nesting and quotes.
    private def groupby_bracket_close(text : String, open : Int32) : Int32?
      depth = 0
      quote = nil
      (open...text.size).each do |index|
        char = text[index]
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"' then quote = char
          when '['       then depth += 1
          when ']'
            depth -= 1
            return index if depth.zero?
          end
        end
      end
      nil
    end

    # The index just past the parenthesized argument list starting at *open*.
    private def groupby_skip_parens(text : String, open : Int32) : Int32
      depth = 0
      quote = nil
      index = open
      while index < text.size
        char = text[index]
        if quote
          quote = nil if char == quote
        else
          case char
          when '\'', '"' then quote = char
          when '('       then depth += 1
          when ')'
            depth -= 1
            return index + 1 if depth.zero?
          end
        end
        index += 1
      end
      index
    end

    # The task's stamped source line and column (`source_col` or the line's
    # indentation + 1), nil when the task has no in-range source line.
    private def source_line_position(lines : Array(String), task : Task) : {Int32, Int32}?
      return nil unless task.source_line > 0 && task.source_line <= lines.size
      idx = task.source_line - 1
      col = task.source_col > 0 ? task.source_col : (lines[idx].size - lines[idx].lstrip.size + 1)
      {idx, col}
    end

    # The task's `- name:` key position, or the nameless fallback's source
    # line position (see source_line_position). The Bool says whether the
    # name key was located.
    private def task_origin_line(lines : Array(String), task : Task) : {Int32, Int32, Bool}?
      if located = locate_name_line(lines, task)
        return {located[0], located[1], true}
      end
      fallback = source_line_position(lines, task)
      fallback.try { |(idx, col)| {idx, col, false} }
    end

    # The module key's own line/col, by name (located) or the task's
    # stamped position (nameless tasks).
    private def module_key_position(lines : Array(String), task : Task) : {Int32, Int32}?
      name_line = locate_name_line(lines, task)
      if name_line
        if module_line = locate_module_key_line(lines, name_line[0], task.action_name || task.module_name) ||
                         locate_module_key_line(lines, name_line[0], task.module_name)
          return {module_line[0], module_line[1]}
        end
        return nil
      end
      return nil unless pos = source_line_position(lines, task)
      {pos[0], pos[1]}
    end

    # The 1-based column of the first non-space character at or after
    # *after_key* (a 0-based index just past a YAML key's colon or a
    # `- ` marker) on *line*.
    private def value_column(line : String, after_key : Int32) : Int32
      rest = line[after_key..]
      after_key + (rest.size - rest.lstrip.size) + 1
    end

    # The colon index of a task's module key on one source line (leading
    # indent / list marker and an optional quoted key tolerated), or nil.
    private def module_key_colon_on_line(line : String, module_name : String) : Int32?
      short = module_name.split(".").last
      variants = [module_name, short]
      # Engine-internal pseudo modules (`_include_vars`, `_include_tasks`)
      # are written without the leading underscore in the playbook.
      if short.starts_with?('_')
        bare = short[1..]
        variants << bare
        variants << "ansible.builtin.#{bare}"
        variants << "ansible.legacy.#{bare}"
      end
      names = "(?:#{variants.map { |variant| Regex.escape(variant) }.join('|')})"
      needle = /\A[ \t]*(?:-[ \t]+)?(?:"#{names}"|'#{names}'|#{names})[ \t]*:/
      if match = line.match(needle)
        match.end(0) - 1
      end
    end

    # The value token's position for a free-form module call: on the module
    # key's own line, just past `<module>:` (Ansible's origin for `_raw_params`).
    private def free_form_value_position(lines : Array(String), module_idx : Int32, module_name : String) : {Int32, Int32}?
      return nil unless module_idx >= 0 && module_idx < lines.size
      line = lines[module_idx]
      colon = module_key_colon_on_line(line, module_name)
      return nil unless colon
      {module_idx, value_column(line, colon + 1)}
    end

    # Shared Origin renderer (also used by the task-name template-error
    # warning): `Origin: path:line:col`, a blank line, then 2 leading
    # context lines + the target line (right-aligned line numbers, tabs
    # echoed as spaces, 120-column truncation with a `...` marker) and a
    # caret line under the target column - byte-for-byte
    # ansible-core 2.19 _error_utils.SourceContext.from_origin.
    private def origin_context_block(path : String, lines : Array(String), line_num : Int, column : Int) : String
      String.build do |io|
        io << "Origin: " << File.expand_path(path) << ":" << line_num << ":" << column << "\n"
        io << "\n"

        label_width = line_num.to_s.size
        max_src_line_len = 120 - label_width - 1
        start_idx = Math.max(0, (line_num - 1) - 2)
        (start_idx..(line_num - 1)).each do |idx|
          line = lines[idx].chomp.gsub('\t', ' ')
          line = line[0...max_src_line_len - 3] + "..." if line.size > max_src_line_len
          io << (idx + 1).to_s.rjust(label_width) << (line.empty? ? "" : " ") << line << "\n"
        end
        io << " " * label_width << " " << " " * (column - 1) << "^ column " << column << "\n"
      end
    end

    # The `- name:` line whose raw name (quotes stripped) equals the
    # task's own; column is the `name` KEY's start (Ansible's task-level
    # origin points there, e.g. column 7 for `    - name:`). When a file
    # repeats a task name, ansible still Origins each failure at the
    # failing task's OWN mapping (stamped at parse), so prefer the match
    # on task.source_line - a same-named second task's error chain must
    # not pin the first copy's position (ecaepp.ansible_role_nginx
    # installation.yml, issue #338).
    private def locate_name_line(lines : Array(String), task : Task) : {Int32, Int32}?
      # An unnamed task's name is synthesized from its action (parser:
      # `Task.new(name || as_written_module_name, ...)`), so it can equal an
      # explicitly named sibling's text and pin that sibling's line -
      # ansible never Origins an unnamed task at a `name` key it does not
      # have, and the callers' nameless fallbacks take over (issue #2513).
      return nil unless task.has_explicit_name?
      first : {Int32, Int32}? = nil
      lines.each_with_index do |line, idx|
        stripped = line.strip
        next unless stripped.starts_with?("- ")
        # YAML lets whitespace sit between a key and its colon, and ansible
        # still Origins the task level at the `name` key's first character
        # (`- name : foo` -> column 3, live-captured 2.19.11 on
        # infOpen.archive-files, issue #1362). Matching only `name:` made
        # such a task look nameless, demoting it to the two-level block.
        # YAML keys may be quoted (`- "name": "x"` - JSON-style playbooks,
        # and ansible Origins the task level at the KEY's own start: the
        # opening quote's column when quoted, the first letter otherwise).
        next unless (name_match = stripped.match(/\A-\s*("name"|'name'|name)[ \t]*:[ \t]*(.+)\z/))
        next unless name_line_matches?(lines, idx, name_match[2].strip, task.name)
        col = line.index(name_match[1])
        return {idx, (col || 0) + 1} if col && idx == task.source_line - 1 && task.source_line > 0
        first = {idx, col + 1} if col && !first
      end
      first
    end

    # The most physical lines one `name:` value can fold over before the
    # locator gives up (a name is display text, never a multi-paragraph
    # scalar; this only bounds the scan's cost on a malformed file).
    private MAX_FOLDED_NAME_LINES = 20

    # Whether the text after a `- name:` key parses to the task's own name.
    # YAML folds a scalar over several physical lines into one value (each
    # line break becomes a single space, the continuation's indentation is
    # dropped), and a multi-line name is ordinary in real roles
    # (RedHatOfficial.rhel7_cis writes every long task name that way).
    # Comparing only the raw text of the `name:` line itself found no line
    # at all for those tasks, so their template-error warning printed with
    # no Origin section (issue #2220). A quoted scalar ends at its closing
    # quote, a plain one at the first line at or left of the key's indent,
    # so the fold can be compared as it grows.
    private def name_line_matches?(lines : Array(String), source_idx : Int32, raw : String, task_name : String) : Bool
      return true if unquote_yaml_scalar_name(raw) == task_name
      return false if raw.empty?
      quote = raw[0]
      quoted = quote == '"' || quote == '\''
      return false if quoted && yaml_quoted_scalar_body(raw, quote)
      folded = raw
      key_indent = lines[source_idx].size - lines[source_idx].lstrip.size
      ((source_idx + 1)...Math.min(lines.size, source_idx + MAX_FOLDED_NAME_LINES)).each do |idx|
        line = lines[idx]
        break if line.strip.empty?
        break if line.size - line.lstrip.size <= key_indent
        folded = "#{folded} #{line.strip}"
        return true if unquote_yaml_scalar_name(folded) == task_name
        # Past a quoted scalar's closing quote the text is no longer part
        # of the name, and a plain scalar that stopped being a prefix of
        # the task's name can never fold back into it.
        if quoted
          break if yaml_quoted_scalar_body(folded, quote)
        else
          break unless task_name.starts_with?(unquote_yaml_scalar_name(folded))
        end
      end
      false
    end

    # The text inside one matching YAML quote pair, or nil when the scalar
    # is not wrapped in matching quotes.
    private def unquote_matching_quotes(text : String) : String?
      return nil unless text.size >= 2
      first = text[0]
      return nil unless first == '"' || first == '\''
      return nil unless text[-1] == first
      text[1..-2]
    end

    # The characters between a quoted YAML scalar's opening and closing quote,
    # or nil when the quote has not closed yet (a folded name continues on
    # the next physical line). A double-quoted scalar may contain an escaped
    # `\"` (and `\\`), which must not be mistaken for the closing quote; a
    # single-quoted one escapes its quote by doubling it (`''`), decoded here.
    private def yaml_quoted_scalar_body(raw : String, quote : Char) : String?
      chars = raw.chars
      body = String::Builder.new
      i = 1
      while i < chars.size
        c = chars[i]
        if quote == '"'
          if c == '\\' && i + 1 < chars.size
            body << c << chars[i + 1]
            i += 2
            next
          end
          return body.to_s if c == '"'
        else
          if c == '\'' && i + 1 < chars.size && chars[i + 1] == '\''
            body << '\''
            i += 2
            next
          end
          return body.to_s if c == '\''
        end
        body << c
        i += 1
      end
      nil
    end

    # YAML double-quoted scalar escapes beyond the backslash/quote pairs that
    # task names usually carry; an unknown escape stays verbatim, as PyYAML
    # rejects only malformed input while ordinary role text keeps `\d` etc.
    private YAML_DOUBLE_QUOTED_ESCAPES = {
      '0'  => "\0",
      'a'  => "\a",
      'b'  => "\b",
      't'  => "\t",
      'n'  => "\n",
      'v'  => "\v",
      'f'  => "\f",
      'r'  => "\r",
      'e'  => "\e",
      ' '  => " ",
      '"'  => "\"",
      '/'  => "/",
      '\\' => "\\",
      'N'  => "\u0085",
      '_'  => "\u00A0",
      'L'  => "\u2028",
      'P'  => "\u2029",
    }

    # Decode a double-quoted YAML scalar so the source text compares equal to
    # the parsed task.name: Yaml parses `\"` in `name: "... \"{{ x }}\" ..."`
    # to a literal quote, and without decoding the locator saw no matching
    # name line, demoting the task-arg failure chain to the nameless shape
    # and dropping the template-error warning's Origin (issue #2982).
    private def unescape_yaml_double_quoted(text : String) : String
      return text unless text.includes?('\\')
      chars = text.chars
      size = chars.size
      String.build do |b|
        i = 0
        while i < size
          c = chars[i]
          if c != '\\' || i + 1 >= size
            b << c
            i += 1
            next
          end
          n = chars[i + 1]
          if escaped = YAML_DOUBLE_QUOTED_ESCAPES[n]?
            b << escaped
            i += 2
          elsif n == 'x' || n == 'u' || n == 'U'
            width = n == 'x' ? 2 : (n == 'u' ? 4 : 8)
            if ch = yaml_hex_escape_char(chars, i + 2, width)
              b << ch
              i += 2 + width
            else
              b << c
              i += 1
            end
          else
            b << c
            i += 1
          end
        end
      end
    end

    private def yaml_hex_escape_char(chars : Array(Char), start : Int32, width : Int32) : Char?
      return nil if start + width > chars.size
      hex = chars[start, width].join
      return nil unless hex.matches?(/\A[0-9a-fA-F]{#{width}}\z/)
      (cp = hex.to_i?(16)) && cp <= 0x10FFFF && !(0xD800 <= cp <= 0xDFFF) ? cp.chr : nil
    end

    # The parsed scalar value hiding in a `- name:` line's raw text: quote
    # unwrapping plus trailing-comment removal. YAML ends the scalar
    # before a ` # ...` comment, so the parsed task.name never carries the
    # comment the source line still shows: pgvillage.linux's
    # `- name: Add repository # noqa: args[module]` (issue #308) stopped
    # matching its own `- name:` line here and silently demoted its
    # argsplat-warning Origin from the module args line to the task-start
    # fallback, where real ansible reports the module line.
    # Only a `#` preceded by whitespace opens a comment on the raw text
    # (`foo#bar` stays one name), and one inside a quoted scalar is name
    # content too. A scalar only STARTS being quoted from a leading quote
    # char (quotes are otherwise ordinary, hence issue #244's plain name
    # ending in 'image_commit' keeps its quote); for a quoted scalar
    # everything after the closing quote is a comment.
    private def unquote_yaml_scalar_name(raw_name : String) : String
      first = raw_name[0]?
      if first && (first == '"' || first == '\'') && (body = yaml_quoted_scalar_body(raw_name, first))
        return first == '"' ? unescape_yaml_double_quoted(body) : body
      end
      raw_name.sub(/\s+#.*\z/, "")
    end

    # Whether *line* opens the NEXT task. A `- ` line nested deeper than the
    # task's own list marker is data (a `with_items:` entry, a list-valued
    # param) and ansible's origin scan runs through it - the [ERROR] chain
    # for a looped task whose loop list precedes the module key (issue #263)
    # was dropped by stopping at the first such line.
    private def next_task_marker?(lines : Array(String), from_idx : Int32, line : String) : Bool
      return false unless line.lstrip.starts_with?("- ")
      anchor = lines[from_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      indent = line.size - line.lstrip.size
      anchor.lstrip.starts_with?("- ") ? indent <= anchor_indent : indent < anchor_indent
    end

    # The task's module key line (first non-`- ` line after the name
    # whose stripped text starts with the invoked or FQCN-stripped module
    # name); column is the key's first character. Whitespace before the
    # colon is YAML-legal and keeps the key the module key (`cron :` ->
    # Origin at the key, live-captured 2.19.11, issue #1362).
    private def locate_module_key_line(lines : Array(String), from_idx : Int32, module_name : String) : {Int32, Int32}?
      short = module_name.split(".").last
      names = "(?:#{Regex.escape(module_name)}|#{Regex.escape(short)})"
      # A quoted key (`"ansible.builtin.debug":` - JSON-style playbooks)
      # is the same module key; the Origin column stays the key's first
      # character, which is the opening quote in that spelling.
      module_needle = /\A(?:"#{names}"|'#{names}'|#{names})[ \t]*:/
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if next_task_marker?(lines, from_idx, line)
        if module_needle.matches?(stripped)
          return {idx, line.size - line.lstrip.size + 1}
        end
      end
      nil
    end

    # A mapping-form `action:`/`local_action:` directive names its module on
    # a `module:` key, so no task line starts with the module name and
    # locate_module_key_line finds nothing (cans.ssh-authorize's
    # `local_action:` / `    module: stat`) - which used to drop the whole
    # [ERROR] chain. Real 2.19.11 still prints the chain for this shape and
    # points the middle Origin at the `module:` value's first token
    # (tasks/main.yml:4:13, live-captured) - the value-token position
    # locate_param_key_position already returns for a block-style param.
    # Only a directive key standing alone is the mapping form; a free-form
    # value names the module inline, where Ansible's own finalization never
    # reads a `module:` key out of the string - those fall through to
    # directive_free_form_module_position instead.
    private def directive_mapping_module_position(lines : Array(String), from_idx : Int32) : {Int32, Int32}?
      directive_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:/
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if next_task_marker?(lines, from_idx, line)
        next unless (m = directive_needle.match(stripped))
        return nil unless stripped[m.end(0)..].strip.empty?
        return locate_param_key_position(lines, idx, "module")
      end
      nil
    end

    # A free-form `action:`/`local_action: <module> <args>` directive has no
    # module-key line of its own: the module name opens the directive's
    # value. Ansible's chain still prints for this shape and points BOTH
    # the middle and the innermost Origin at that module token (deveth0.pct's
    # `local_action: shell ssh ...`, tasks/main.yml:4:17, live-captured
    # 2.19.11, issue #814). A nameless task carries its `- ` sequence marker
    # on the same line (`- local_action: git ...`), which the value position
    # starts past (issue #1792, live-verified vs 2.21.6).
    private def directive_free_form_module_position(lines : Array(String), from_idx : Int32, short : String) : {Int32, Int32}?
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if pos = directive_module_token_position(line, idx, short)
          return pos
        end
      end
      nil
    end

    # The module token opening a free-form directive value on ONE line, e.g.
    # `  local_action: git accept_hostkey=yes ...` -> the `git` column. The
    # nameless shape carries its `- ` sequence marker on the same line.
    private def directive_module_token_position(line : String, idx : Int32, short : String) : {Int32, Int32}?
      directive_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?(?:action|local_action)[ \t]*:[ \t]*/
      module_needle = /\A(?:ansible\.(?:builtin|legacy)\.)?#{Regex.escape(short)}(?:\s|\z)/
      stripped = line.lstrip
      stripped = stripped.lchop("- ")
      return nil unless (dm = directive_needle.match(stripped))
      value = stripped[dm.end(0)..]
      return nil unless (mm = module_needle.match(value))
      {idx, (line.size - stripped.size) + dm.end(0) + mm.begin(0) + 1}
    end

    # The failing param's line - located by parsing the wrapped message's
    # "Error while resolving value for '<key>': ..." prefix; column is the
    # value token's start (quote included). Returns nil when the message
    # carries no key context or the key isn't found before the next task.
    private def locate_param_value_line(lines : Array(String), from_idx : Int32, msg : String) : {Int32, Int32}?
      return nil unless (m = msg.match(/\AError while resolving value for '([^']+)':/m))
      locate_param_key_position(lines, from_idx, m[1]) || merge_key_anchor_position(lines, from_idx, m[1])
    end

    # A param that arrives through a YAML merge key (`<<: *name`) is not
    # written in the task itself, so locate_param_key_position finds
    # nothing and the chain used to fall back to the module key line.
    # ansible's observed behaviour (issue #376,
    # CiscoUcs.ucs/admin/timezone, live-captured vs 2.19): the innermost
    # Origin points at the value token on the ANCHOR DEFINITION's line
    # (tasks/main.yml:7:17, caret under the opening quote of
    # `hostname: "{{ ucs_hostname }}"`, context showing the two anchor
    # lines above it), even though the anchor lives under the task's
    # `vars:` ABOVE the module key while the `<<:` line is below it.
    # The merge key is looked up inside the task's own span; the anchor
    # definition is searched across the whole file (its `&name` may sit
    # anywhere). Only entries at the anchored mapping's own level count -
    # a deeper nesting level is a different mapping, not what the merge
    # pulls in.
    private def merge_key_anchor_position(lines : Array(String), from_idx : Int32, key : String) : {Int32, Int32}?
      merge_needle = /\A<<[ \t]*:[ \t]*\*([A-Za-z0-9_]+)/
      anchor_name : String? = nil
      ((from_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        break if next_task_marker?(lines, from_idx, line)
        if (mm = merge_needle.match(line.strip))
          anchor_name = mm[1]
          break
        end
      end
      return nil unless anchor_name

      anchor_idx = lines.index { |line| line =~ /&#{Regex.escape(anchor_name)}\b/ }
      return nil unless anchor_idx
      anchor_line = lines[anchor_idx]
      anchor_indent = anchor_line.size - anchor_line.lstrip.size
      # Same quoted-key tolerance locate_param_key_position applies - an
      # anchor's entries may quote their keys the same way the task body
      # does, and the Origin convention does not change with the quoting.
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      mapping_indent : Int32? = nil
      ((anchor_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        next if line.strip.empty?
        indent = line.size - line.lstrip.size
        break if indent <= anchor_indent
        mapping_indent ||= indent
        next unless indent == mapping_indent
        if (km = key_needle.match(line)) && (key_idx = km.begin(0)) && (key_idx == 0 || line[key_idx - 1].whitespace?)
          return {idx, value_column(line, km.end(0))}
        end
      end
      nil
    end

    private def locate_param_key_position(lines : Array(String), from_idx : Int32, key : String) : {Int32, Int32}?
      # Flow style (`- debug: msg="..."`) / free-form k=v: every key inside
      # the string args layer carries the STRING's origin (the first
      # non-space char after the module key's colon - issue #237); a flow
      # map entry `{msg: "{{ x }}"}` points at the entry's VALUE token
      # (issue #3108). Block-style keys may pad before the colon (issue
      # 241) and may be quoted (`"{{ item }}": value`), with the key
      # required to stand alone (start/whitespace) so `client_id` does not
      # match `xclient_id:`; a `<key>:` inside a value's quoted text must
      # not hijack the Origin.
      module_line = lines[from_idx]
      key_needle = /(?:["']#{Regex.escape(key)}["']|#{Regex.escape(key)})[ \t]*:/
      if pos = locate_param_key_module_line(lines, from_idx, key, key_needle)
        return pos
      end
      # k=v args folded onto the line(s) after an EMPTY module value
      # (`user:\n    name={{ delete_user }}`): YAML folds everything after
      # the colon into ONE plain scalar, so ansible's string-args layer
      # sees a single string and - like the same-line k=v case above (issue
      # 237) - every key inside it carries the STRING's origin: the first
      # non-space char of the first following non-blank line (issue #311,
      # s2ansible.deluser: with `delete_user` undefined, ansible-core
      # 2.19.11 puts the innermost Origin at 4:5 with the caret under
      # `name=`, not at the module key's 3:3). A `key:` first line opens a
      # block-style mapping, which is a different shape: that scan below
      # must keep winning and pointing at the mapping's own value.
      scan = param_key_scan(lines, from_idx)
      if (folded_colon = module_line.index(':')) && module_line[(folded_colon + 1)..].strip.empty?
        module_indent = module_line.size - module_line.lstrip.size
        if (first_idx = scan[:first_nonblank_idx]) && (line = lines[first_idx])
          block_here = (bm = key_needle.match(line)) && (bk = bm.begin(0)) &&
                       (bk == 0 || line[bk - 1].whitespace?) &&
                       (line.size - line.lstrip.size) > module_indent
          if !block_here && index_key_equals(line, key)
            return {first_idx, line.size - line.lstrip.size + 1}
          end
        end
      end
      # k=v args that START on the module line and fold onto deeper lines
      # beneath it (`get_url: url=http://h/x.tgz` / `               dest=` /
      # `               sha256sum={{ ruby_checksum }}`): YAML folds those
      # lines into the same ONE plain scalar, so the string-args layer sees
      # a single string anchored on the module line and, exactly like the
      # same-line k=v case above (issue #237) and the empty-module-value
      # fold above (issue #311), the string carries the Origin: real 2.19
      # names the innermost Origin at the string's start ON the module line
      # even for a key that lives two lines lower (issue #336,
      # live-captured: sha256sum undefined reports the column just after
      # `get_url: `, not the module key's column, not the `sha256sum=` line).
      # The scan ends where the fold can end: a task marker, a blank line,
      # or a line at or above the module key's own column (dash list
      # markers included, which is YAML's own plain-scalar fold boundary).
      # A value opening a flow map (`{`) is a dict shape the `key=` string
      # never folds onto, so those stay with the block-style scans below.
      unless scan[:fold_indices].empty?
        if (fold_colon = module_line.index(':'))
          value_col = value_column(module_line, fold_colon + 1)
          scan[:fold_indices].each do |fold_idx|
            line = lines[fold_idx]
            if index_key_equals(line, key)
              return {from_idx, value_col}
            end
          end
        end
      end
      scan[:block_positions][key]?
    end

    private def param_key_scan(lines : Array(String), from_idx : Int32) : ParamKeyScan
      cache_key = {lines.object_id, from_idx}
      if cached = @param_key_scan_cache[cache_key]?
        return cached[1]
      end
      scan = build_param_key_scan(lines, from_idx)
      @param_key_scan_cache[cache_key] = {lines, scan}
      scan
    end

    private def build_param_key_scan(lines : Array(String), from_idx : Int32) : ParamKeyScan
      module_line = lines[from_idx]
      first_nonblank_idx : Int32? = nil
      fold_indices = [] of Int32
      fold_active = false
      module_key_indent = 0
      if (fold_colon = module_line.index(':'))
        rest = module_line[(fold_colon + 1)..]
        if !rest.strip.empty? && !rest.lstrip.starts_with?('{')
          fold_active = true
          module_key_indent = module_line.index(/[^- \t]/) || 0
        end
      end

      block_positions = {} of String => {Int32, Int32}
      j = from_idx + 1
      while j < lines.size
        line = lines[j]
        break if next_task_marker?(lines, from_idx, line)
        if first_nonblank_idx.nil? && !line.strip.empty?
          first_nonblank_idx = j
        end
        if fold_active
          if line.strip.empty? || (line.size - line.lstrip.size) <= module_key_indent
            fold_active = false
          else
            fold_indices << j
          end
        end
        blocked = Set(String).new
        colon_key_hits(line).each do |(key_text, start_idx, match_end)|
          next if block_positions.has_key?(key_text) || blocked.includes?(key_text)
          if earlier_key_needle_match?(line, key_text, start_idx)
            blocked.add(key_text)
            next
          end
          rest = line[match_end..]
          column = value_column(line, match_end)
          stripped = rest.strip
          pos = {j, column}
          if stripped.empty? || stripped.starts_with?('#')
            key_indent = line.size - line.lstrip.size
            nidx = j + 1
            while nidx < lines.size
              nline = lines[nidx]
              break if next_task_marker?(lines, from_idx, nline)
              if nline.strip.empty? || nline.lstrip.starts_with?('#')
                nidx += 1
                next
              end
              break unless (nline.size - nline.lstrip.size) > key_indent
              pos = {nidx, (nline.size - nline.lstrip.size) + 1}
              break
            end
          end
          block_positions[key_text] = pos
        end
        j += 1
      end

      {first_nonblank_idx: first_nonblank_idx, fold_indices: fold_indices, block_positions: block_positions}
    end

    private def colon_key_hits(line : String) : Array({String, Int32, Int32})
      hits = [] of {String, Int32, Int32}
      search_from = 0
      while (colon = line.index(':', search_from))
        search_from = colon + 1
        p = colon
        while p > 0 && (line[p - 1] == ' ' || line[p - 1] == '\t')
          p -= 1
        end
        if p >= 2 && (line[p - 1] == '"' || line[p - 1] == '\'')
          open = p - 2
          while open >= 0 && line[open] != '"' && line[open] != '\''
            open -= 1
          end
          if open >= 0 && (open == 0 || line[open - 1].whitespace?)
            hits << {line[(open + 1)...(p - 1)], open, colon + 1}
          end
        end
        if p > 0
          start = p
          while start > 0 && !line[start - 1].whitespace?
            start -= 1
          end
          if start < p
            hits << {line[start...p], start, colon + 1}
          end
        end
      end
      hits.sort_by! { |hit| hit[1] }
      hits
    end

    private def earlier_key_needle_match?(line : String, key : String, before : Int32) : Bool
      klen = key.size
      return false if klen == 0 || before <= 0
      i = 0
      while i < before
        if i + klen <= line.size && line[i, klen] == key
          j = i + klen
          while j < line.size && (line[j] == ' ' || line[j] == '\t')
            j += 1
          end
          return true if j < line.size && line[j] == ':'
        end
        ch = line[i]
        if (ch == '"' || ch == '\'') && i + klen + 1 < line.size && line[i + 1, klen] == key
          close = i + 1 + klen
          cq = line[close]
          if cq == '"' || cq == '\''
            j = close + 1
            while j < line.size && (line[j] == ' ' || line[j] == '\t')
              j += 1
            end
            return true if j < line.size && line[j] == ':'
          end
        end
        i += 1
      end
      false
    end

    # One of locate_param_key_position's stacked scans (issue #3295):
    # the module-line strategies, tried in order. Extracted verbatim;
    # the scan ORDER is behavior (see the caller's comments).
    private def locate_param_key_module_line(lines : Array(String), from_idx : Int32, key : String, key_needle : Regex) : {Int32, Int32}?
      module_line = lines[from_idx]
      # A param key that is the module's own name (`ovirt_auth:` under
      # `ovirt_auth:`, issue #599) matches this needle ON the module line
      # itself, but ansible-core 2.19.11 still points the innermost Origin
      # at that param's VALUE token on its own line there - so a same-line
      # hit only counts after the module key's colon, i.e. only for real
      # flow-style args on the module line, not the module key echoing its
      # own name. A same-line `key:` hit is a flow-map entry (`- debug:
      # {msg: "{{ x }}"}`), and real points the innermost Origin at the
      # entry's VALUE token - its first character, quote included (issue
      # 3108, live-verified vs 2.21.6: `- debug: {msg: "{{ novar1 }}"}`
      # -> column 20, the value's quote; `- debug: {verbosity: 0, msg:
      # "{{ novar2 }}"}` -> column 34, the second entry's OWN value; `-
      # copy: {src: ..., dest: ..., force: "{{ x }}"}` -> column 71, the
      # third entry's value - never the key's column and never the module
      # key). The entry boundary is `{`, `,` or whitespace before the key,
      # so `xclient_id:` is not matched as `client_id` and a free-form
      # string's own `key: x` text keeps the older key-start rule.
      if (m = module_line.match(key_needle)) && (colon_idx = module_line.index(':')) &&
         (key_idx = m.begin(0)) > colon_idx &&
         (boundary = module_line[key_idx - 1]) && (boundary.whitespace? || boundary == '{' || boundary == ',')
        return {from_idx, value_column(module_line, m.end(0))}
      end
      if (key_idx = index_key_equals(module_line, key)) && key_idx > 0 && (colon_idx = module_line.index(':'))
        return {from_idx, value_column(module_line, colon_idx + 1)}
      end
      # k=v args that START on the module line and fold onto deeper lines
      # (strategy 4) is tried BEFORE the empty-module-value fold
      # (strategy 3): that relative order is load-bearing - see the
      # retained strategy-3 comment in locate_param_key_position.
      # k=v args that START on the module line and fold onto deeper lines
      # beneath it (`get_url: url=http://h/x.tgz` / `               dest=` /
      # `               sha256sum={{ ruby_checksum }}`): YAML folds those
      # lines into the same ONE plain scalar, so the string-args layer sees
      # a single string anchored on the module line and, exactly like the
      # same-line k=v case above (issue #237) and the empty-module-value
      # fold above (issue #311), the string carries the Origin: real 2.19
      # names the innermost Origin at the string's start ON the module line
      # even for a key that lives two lines lower (issue #336,
      # live-captured: sha256sum undefined reports the column just after
      # `get_url: `, not the module key's column, not the `sha256sum=` line).
      # The scan ends where the fold can end: a task marker, a blank line,
      # or a line at or above the module key's own column (dash list
      # markers included, which is YAML's own plain-scalar fold boundary).
      # A value opening a flow map (`{`) is a dict shape the `key=` string
      # never folds onto, so those stay with the block-style scans below.
      if fold_colon = module_line.index(':')
        rest = module_line[(fold_colon + 1)..]
        if !rest.strip.empty? && !rest.lstrip.starts_with?('{')
          module_key_indent = module_line.index(/[^- \t]/) || 0
          ((from_idx + 1)...lines.size).each do |idx|
            line = lines[idx]
            break if next_task_marker?(lines, from_idx, line)
            break if line.strip.empty?
            break if (line.size - line.lstrip.size) <= module_key_indent
            if index_key_equals(line, key)
              return {from_idx, value_column(module_line, fold_colon + 1)}
            end
          end
        end
      end
      nil
    end

    # ansible-core 2.19's conditional-as-template deprecation (_engine.py
    # _normalize_and_evaluate_conditional): a conditional whose stripped
    # value starts AND ends with Jinja delimiters is first templated AS A
    # WHOLE; when that whole-template result is a non-string, Ansible emits
    # one [DEPRECATION WARNING] ... Origin block naming the conditional's
    # own YAML origin (live-captured 2.19.11). A string result is instead
    # used as an expression with NO warning (the `{{ cexpr }}` indirection
    # case), and a value that merely starts/ends with delimiters while
    # carrying operator text between spans (`{{ a }} and {{ b }}`)
    # templates to a string, so it never warns either - hence the
    # single-span restriction here. Display-only: krikri's own conditional
    # evaluation is untouched, this side channel fires at the same sites
    # real evaluates a conditional. Deduped by full text (warning line +
    # Origin) exactly like Ansible's Display._deduplicate - the same
    # conditional evaluated per host / per loop item displays once, while
    # two different tasks with the same text but different origins each
    # display. The one-time "Deprecation warnings can be disabled" hint
    # Ansible prints before the first deprecation (Display._deprecated's
    # warning() call, itself deduped) is shared via Krikri::DeprecationHint
    # (all deprecation kinds print it once per run, not once per emitter).
    @@conditional_deprecation_seen = Set(String).new
    @@when_error_chain_seen = Set(String).new
    # Same Display dedup for the arg-finalization chain: a looped task's
    # failing items all raise through execute_task_once's finalization
    # rescue, and real (whose Display dedups by full formatted message)
    # shows the chain once for the whole loop (round 5460184's looped
    # ucs_timezone items).
    @@finalization_error_chain_seen = Set(String).new
    @@error_chain_seen = Set(String).new

    # Owned by ConditionalEvaluator, which also prints this block for
    # inventory plugins' constructed `groups:` clauses (issue #2812).
    DELIMITERS_DEPRECATION_HEADER = ConditionalEvaluator::DELIMITERS_DEPRECATION_HEADER
    # Real 2.19's delimiters deprecation ends with a blank line after the
    # Origin block's caret line, the same trailing-blank shape the #722
    # constant-template warning's footer carries (byte-compared vs
    # 2.19.11, issue #786 - antmelekhin.mysqld_exporter's 1-byte recap
    # diff).
    DELIMITERS_DEPRECATION_FOOTER = "\n"
    # Real 2.19's constant-template warning on conditionals is a plain
    # [WARNING], not a deprecation: no disable-hint line, and after the
    # Origin block it carries an inline-expression hint and a trailing
    # blank line (byte-compared vs 2.19.11, issue #722).
    JINJA_CONST_TEMPLATE_WARNING_HEADER = "[WARNING]: Jinja constant strings should not contain embedded templates. This feature will be disabled by default in ansible-core 2.23.\n"
    JINJA_CONST_TEMPLATE_WARNING_FOOTER = "\nUse inline expressions, for example: `when: \"{{ a_var }}\" == 42` becomes `when: a_var == 42`\n\n"

    # Emits an already-computed whole-span block through the same funnel as
    # the [WARNING] constant-template branch below (the ENV kill-switch and
    # the one-time hint are the funnel's own), and holds it wherever the
    # fact/vars-dict reads around it are held so the block keeps its place
    # right after them: an early when: evaluation - the batch build's, the
    # pre-upload probe's - holds the whole sequence instead of printing part
    # of it ahead of the task's banner.
    private def emit_conditional_delimiters_deprecation(text : String?) : Nil
      return unless text
      lines = text.chomp.split('\n')
      ResultDisplay.emit_or_hold_deprecation(@@conditional_deprecation_seen, text, lines)
    end

    # Keeps a `block:`'s pre-evaluated delimiters block until the block's
    # skip path reaches the clause that raised it (issue #2344). Real
    # evaluates the condition on the children, so the pre-evaluation is the
    # only place that can probe the clause's rendered value while having no
    # right to print the block yet.
    private def record_block_when_delimiters_deprecation(task : Task, clause : String, text : String?) : Nil
      return unless text
      (task.block_when_delimiters_deprecations ||= Hash(String, String).new)[clause] = text
    end

    # The whole-span block's text, or nil when the conditional is not one.
    # Split from the emission because real TEMPLATES the conditional first
    # (a fact read inside it deprecates at the conditional's Origin during
    # that render) and only then deprecates its delimiters, so callers
    # probe before the render and emit after it (live-verified vs 2.21.6,
    # issue #1800: the INJECT_FACTS_AS_VARS block comes out first, the
    # delimiters block second, both at the same Origin).
    # *origin_pos*, when given, is the Origin the block must name instead of
    # one found by scanning *task*'s own file: a child of a `block:` evaluates
    # the block's clause, and real pins that warning at the BLOCK's `when:`
    # value token (issue #2344).
    private def conditional_delimiters_deprecation_text(task : Task, raw : String, key : String, vars_context : Hash(String, JSON::Any), that_index : Int32? = nil, origin_pos : {String, Int32, Int32}? = nil) : String?
      conditional = raw.strip
      # Real 2.19 renders a conditional as a template before compiling it
      # as an expression, and its constant detection runs on that render:
      # a quoted string literal whose own value embeds `{{ }}` warns here
      # (`when: out.stdout.strip() == "{{ fp }}"`), a shape the whole-span
      # delimiters deprecation below never sees because the delimiters sit
      # inside a string literal, not at the conditional's edges. Real fires
      # it wherever the conditional is evaluated - when:, until:,
      # changed_when:/failed_when: and each evaluated assert `that:` item -
      # with the same Origin the delimiters deprecation uses, lookup
      # arguments included (the warning's Origin is the conditional's own
      # position, not the lookup's).
      whole_delimiters_span = conditional.size > 4 &&
                              conditional.starts_with?("{{") && conditional.ends_with?("}}") &&
                              !conditional[2...-2].includes?("{{")
      # With ALLOW_EMBEDDED_TEMPLATES off real neither re-renders the
      # constant nor warns about it (issue #2948).
      if !whole_delimiters_span && ConditionalEvaluator.render_embedded_constants?(conditional) &&
         ConditionalEvaluator.quoted_template_constant?(conditional) &&
         ConditionalEvaluator.reaches_embedded_template_constant?(conditional, vars_context)
        # Real's constant warning fires from the Jinja RENDER of the
        # conditional, so an expression Jinja rejects while COMPILING it
        # (an unresolvable filter/test name) fails the task before any
        # constant is accessed and prints no warning at all - the issue
        # 1907 clause `mysqld_exporter_check|failed ... "version {{ v }}"`
        # warned here but not in real 2.21.6.
        return if ConditionalEvaluator.uncompilable_clause?(conditional, vars_context)
        text = conditional_deprecation_text(task, key, raw, that_index,
          header: JINJA_CONST_TEMPLATE_WARNING_HEADER, footer: JINJA_CONST_TEMPLATE_WARNING_FOOTER)
        return unless text
        # Through the display's claim funnel, but NOT through
        # emit_or_defer_deprecation: that one is the deprecation funnel (its
        # one-time disable hint, its DEPRECATION_WARNINGS gate), which a
        # plain [WARNING] must not inherit (issue #1746).
        ResultDisplay.claim_dedupe(@@conditional_deprecation_seen, text) do
          # Through the stderr funnel like every other warning block: a
          # batch build evaluates its members' when: up front, and so does
          # run_task_batch's pre-upload probe (issue #1707), so a plain
          # STDERR.puts here would place the block ahead of the task's own
          # banner - and spend the dedupe key the task's real evaluation
          # needs.
          text.chomp.split('\n').each { |line| ResultDisplay.emit_warning_stderr(line) }
        end
      end
      return unless whole_delimiters_span
      inner = VarSubstitutor.whole_span_expression(conditional)
      # The value probe re-evaluates the expression a second time; skip
      # side-effectful lookups so they never run twice.
      return if inner.includes?("lookup(") || inner.includes?("query(")
      value = begin
        VariableSubstitutor::JinjaRenderer.new(vars_context, decode: true).evaluate_value!(inner)
      rescue ex
        raise ex unless structured_evaluate_failure?(ex)
        return
      end
      return unless value
      return if value.as_s?

      text = if pos = origin_pos
               lines = begin
                 cached_file_lines(pos[0])
               rescue File::Error | ArgumentError
                 return
               end
               DELIMITERS_DEPRECATION_HEADER + origin_context_block(pos[0], lines, pos[1], pos[2]) + DELIMITERS_DEPRECATION_FOOTER
             else
               conditional_deprecation_text(task, key, raw, that_index,
                 footer: DELIMITERS_DEPRECATION_FOOTER)
             end
      (text.nil? || text.empty? ? nil : text)
    end

    # Ansible warns for every `that:` item it EVALUATED - all of them on
    # a passing assert, only the prefix up to the first false/erroring
    # item on a failing one (later items are never evaluated and never
    # warned). AssertActionPlugin records that count as
    # _ansible_that_evaluated (absent when every item ran), which is
    # what bounds this scan. Only assert: itself: its `that:` reaches
    # the action call as raw JSON (the arg-finalization guard leaves it
    # unsubstituted), so the per-item raw condition is parseable here.
    private def emit_assert_that_deprecations(task : Task, substituted_params : Hash(String, String), action_result : ActionResult, vars_context : Hash(String, JSON::Any)) : Nil
      return unless task.module_name == "ansible.builtin.assert"
      raw = substituted_params["that"]?
      return unless raw
      conditions = begin
        Array(String).from_json(raw)
      rescue JSON::ParseException | TypeCastError | ArgumentError
        return
      end
      evaluated = action_result.final_result.try(&.as_h["_ansible_that_evaluated"]?.try(&.as_i?)) || conditions.size
      (0...Math.min(evaluated, conditions.size)).each do |idx|
        # An !unsafe-tagged item is refused by the trust check before it
        # renders, so real prints no delimiter deprecation for it (issue
        # 2949).
        next if ConditionalEvaluator.untrusted_conditional?("that", conditions[idx], vars_context)
        # Same compile gate as a when: clause's (see
        # VarSubstitutor#without_uncompilable_clause_reads): assert: evaluates
        # each item as its own expression, so an item naming a filter nothing
        # implements fails before its names resolve and real prints no block
        # for it, while the EARLIER items it already rendered keep theirs
        # (issue #2399, live-verified vs 2.21.6: `that:` = ['ansible_os_family
        # == "Debian"', 'ansible_distribution_version | nogone(...)'] prints
        # the first item's block only).
        VarSubstitutor.without_uncompilable_clause_reads(conditions[idx], vars_context) do
          # Real templates the item first (its fact read deprecates there) and
          # deprecates the delimiters only afterwards (issue #1800).
          pending_delimiters_deprecation = conditional_delimiters_deprecation_text(task, conditions[idx], "that", vars_context, idx)
          emit_assert_that_fact_deprecation(task, conditions[idx], vars_context, idx)
          emit_conditional_delimiters_deprecation(pending_delimiters_deprecation)
        end
      end
    end

    # assert:'s `that:` items are evaluated inside the action plugin, so no
    # templated-param site is on the fiber while they resolve a name - the
    # top-level fact alias read is detected on the (still raw) item text
    # instead, and Origin'd at the item's own scalar position, which is
    # what real 2.21.6 reports for it (live-verified: `- ansible_os_family
    # == 'Debian'` under `that:` reports the item value's column).
    private def emit_assert_that_fact_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any), that_index : Int32) : Nil
      reads_fact = raw.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| VarSubstitutor.top_level_fact_name?(match[0], vars_context) }
      # The internal `vars`-dict read (issue #1028) is its own deprecate
      # tag in ansible-core, so an item reading both classes prints one
      # block per class at the same item Origin.
      reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(raw)
      return unless reads_fact || reads_vars_dict
      text = conditional_deprecation_text(task, "that", raw, that_index, header: "", footer: "")
      return unless text
      origin = text.chomp
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
      ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
    end

    # A skipped block:'s `when:` is still a real evaluation in ansible -
    # every child task evaluates the inherited condition for its own
    # "skipping" line - so a top-level fact alias it reads deprecates
    # after the first child's banner. krikri's skip path only prints the
    # skip lines, so the warning is emitted from there, Origin'd at the
    # BLOCK's own `when:` value token (the block task is the one that
    # owns the clause; the child's own mapping has none when the
    # condition was inherited). Deduplicated per Origin by the display
    # side, so calling it for every child warns once.
    # `when: ansible_os_family is defined` reads a top-level fact alias, but the
    # is-defined test is answered leniently without resolving the name, so the read
    # never reaches the substitutor and no deprecation printed at all - real 2.21.6
    # prints the INJECT_FACTS_AS_VARS block, Origin'd at the when: value token
    # (live-verified: `ansible_os_family is defined` in a playbook's only task).
    private def maybe_fact_alias_defined_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any)) : Nil
      # A block:'s when: is only PRE-evaluated here, to decide whether the
      # block runs at all; real evaluates the chain on the CHILDREN, so the
      # block of a skipped one belongs after the first child's banner (the
      # skip path emits it, see emit_skipped_block_when_deprecation).
      # Emitting from the pre-evaluation printed it ahead of that banner,
      # before the task the warning belongs to (oatakan.rhn's
      # `include rhn subscription tasks` block, issue #2236).
      return if task.block?
      return unless ConditionalEvaluator.whole_condition_is_defined_test?(raw)
      # Any injected spelling counts, not just the `ansible_`-prefixed one:
      # opendevshop.users' `when: getent_passwd is defined` reads the bare
      # getent fact, and real warns for it the same way (issue #1599,
      # live-verified against 2.21.6).
      reads_fact = VarSubstitutor.fact_alias_named_in_expression?(raw, vars_context)
      # Same lenient-is-defined gap for the internal `vars` dict read
      # (`when: vars is defined`, `when: vars.x is defined` - issue #1028,
      # live-verified against 2.21.6): real prints its own block, Origin'd
      # at the same when: value token.
      reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(raw)
      return unless reads_fact || reads_vars_dict
      origin = inherited_clause_origin(task, raw) ||
               conditional_deprecation_text(task, "when", raw, header: "", footer: "").try(&.chomp)
      return unless origin
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
      ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
    end

    # ansible tags the VALUE a deprecated fact read produced, so a `when:`
    # clause that subscripts a stored value - a `set_fact:`-compiled dict, a
    # registered result - renders the member it reads and warns for it, the
    # block Origin'd at the clause's own value token (live-verified against
    # 2.21.6, issue #2451's pure_ftpd warm phase:
    # `when: pureftpd_config_compiled[item] is not defined` warns for an item
    # that subscripts a tagged member and stays silent for one that does
    # not). An unbraced clause is evaluated as an EXPRESSION and never
    # reaches the renderer, so no per-read hook fires for it - its reads are
    # scanned here and decided by the one predicate every other read site
    # uses (see VarSubstitutor#tagged_read_at?). A `{{ }}`-wrapped clause
    # does render, and its read is emitted by the resolver at this same
    # Origin.
    private def maybe_tagged_value_read_deprecation(task : Task, raw : String, vars_context : Hash(String, JSON::Any)) : Nil
      return if task.block?
      return if raw.includes?("{{")
      return unless VarSubstitutor.stored_tagged_name_in_text?(raw, vars_context)
      return unless VarSubstitutor.tagged_value_read_in_expression?(raw, vars_context)
      origin = inherited_clause_origin(task, raw) ||
               conditional_deprecation_text(task, "when", raw, header: "", footer: "").try(&.chomp)
      return unless origin
      return if origin.empty?
      VarSubstitutor.emit_fact_deprecation(origin)
    end

    # The recorded position of a `when:` clause *task* INHERITED rather than
    # wrote itself - from an import_tasks: line or an enclosing block: - or
    # nil for a clause of its own. Real labels such a read at the site that
    # WROTE the clause, while the task's own file holds no such text: the
    # locator then falls back to whichever `when:` the task happens to have
    # (oatakan.rhn's imported children warned at their own when: token
    # instead of the import line's clause, issue #2236), and a child with
    # none printed nothing at all. Same chain evaluate_when pushes as the
    # rendering site (see its exact_pos), so the two agree on one Origin.
    private def inherited_clause_origin(task : Task, clause : String) : String?
      pos = inherited_clause_position(task, clause) || task.inherited_when_origin
      return nil unless pos
      ErrorBlock.origin_context(pos[0], pos[1], pos[2])
    end

    # The condition a skipped block evaluates can be a CHAIN - a block inside
    # another block, or inside a file a block's dynamic include loads, merges
    # the enclosing clause in front of its own - and real reports each clause
    # at its own Origin: the inherited one at the block that wrote it, never
    # at this block's `when:` line (issue #990 caught the chain pinned at the
    # inner keyword). Each clause is therefore resolved on its own, an
    # inherited clause through the chain's recorded positions.
    #
    # A STATIC import splices a block: in from its own file, so the block also
    # evaluates the import line's clauses, which prefix the merged list - and
    # in real each clause is its own templating operation. A fact read in an
    # import clause therefore deprecates at the IMPORT's `when:` token in the
    # importing file, a position the block's own-file scan can never find (the
    # merged condition text exists nowhere in the block's file), which is why
    # roxxers.certbot's `import_tasks: setup-RedHat.yml` gated on
    # `ansible_os_family == 'RedHat'` printed no block at all (issue #995).
    private def emit_skipped_block_when_deprecation(block_task : Task, raw : String, host : Host) : Nil
      scope = {"ansible_facts" => JSON::Any.new(facts_dict_for(host.name))}
      inherited = block_task.block_inherited_when.try(&.origins)
      (block_task.when_condition_list || [raw]).each do |clause|
        reads_fact = clause.scan(/ansible_[A-Za-z0-9_]+/).any? { |match| VarSubstitutor.top_level_fact_name?(match[0], scope) }
        reads_vars_dict = VarSubstitutor.vars_dict_named_in_text?(clause)
        if reads_fact || reads_vars_dict
          origin = if pos = inherited.try(&.[clause]?)
                     ErrorBlock.origin_context(pos[0], pos[1], pos[2])
                   elsif pos = import_line_clause_origin(block_task, clause)
                     ErrorBlock.origin_context(pos[0], pos[1], pos[2])
                   else
                     conditional_deprecation_text(block_task, "when", clause, header: "", footer: "").try(&.chomp)
                   end
          if origin && !origin.empty?
            VarSubstitutor.emit_fact_deprecation(origin) if reads_fact
            ResultDisplay.emit_vars_dict_deprecation(origin) if reads_vars_dict
          end
        end
        # Real templates the clause first and deprecates its delimiters only
        # afterwards (issue #1800), so the block the pre-evaluation recorded
        # for it goes out right here, behind that clause's fact block.
        emit_conditional_delimiters_deprecation(block_task.block_when_delimiters_deprecations.try(&.[clause]?))
        # Python's `and` short-circuits, so a clause past the first False one
        # is never templated and a fact read in it warns about nothing.
        break if clause == @last_false_condition
      end
    end

    # A task inside a when:-false block never reaches its own execution, but
    # real still post-validates its play context (become: included) before
    # deciding to skip it - so a fact read the become: template trips prints
    # itself right after that child's banner, ahead of the block's own
    # conditional block (live-verified vs 2.21.6: geerlingguy.homebrew's
    # `become: "{{ (homebrew_user != ansible_user_id) | bool }}"` block
    # reports its warning at the first child's banner, issue #1845). The
    # render's own failure is dropped here the way real drops it for a
    # skipped task; only its deprecation side effect is observable.
    private def emit_skipped_task_become_deprecation(task : Task, host : Host) : Nil
      # Only a templated value can read a fact, and building the child's
      # vars context is not free - a literal `become_user: root` has no
      # block to print.
      become_user_templated = task.become_kw.user.try { |raw| template_marker?(raw) } || false
      return unless task.become_kw.expr || become_user_templated

      vars_context = begin
        build_vars_context(task, host)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
        return
      end
      substitutor = VarSubstitutor.new(vars: vars_context, host_name: host.name)
      begin
        resolve_task_become_flag(task, host, vars_context, substitutor)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
      end
      # PlayContext templates become_user: as its own operation right
      # after become:, so a skipped block's child prints that keyword's
      # reads too - ansible keeps both blocks even though the block's
      # when: never let the child run (issue #2107: Comcast.sdkman's
      # when:-gated download block lost only its become_user: block).
      return unless become_user_templated
      begin
        resolve_task_become_user(task, host, vars_context, substitutor)
      rescue
        # Best-effort deprecation probe: any failure means no block to print.
      end
    end

    # The parse-time position of an import_tasks: line's own clause that a
    # static import merged onto *task* - the IMPORTING file, which is where
    # real's Origin points (live-verified vs 2.21.6: the excerpt shows the
    # `- import_tasks:` line and its `when:`). nil for a clause the task, or
    # the block it belongs to, wrote itself.
    private def import_line_clause_origin(task : Task, clause : String) : {String, Int32, Int32}?
      task.imported_when_origins.try { |origins| origins[clause]? } ||
        task.inherited_when_origin
    end

    # The YAML token position of every `key:` clause in *clauses*, keyed by
    # the clause string itself - the shape Ansible's parent chain needs for
    # a `block:`'s when: (each clause keeps the BLOCK's Origin even after
    # inheriting onto the children that evaluate it, see
    # Task#block_inherited_when). Best-effort: an unlocatable clause simply
    # gets no entry, leaving the child's Origin undecorated rather than
    # pinned at the child's own file.
    private def conditional_clause_origins(task : Task, key : String, clauses : Array(String)) : Hash(String, {String, Int32, Int32})?
      path = task.source_file
      return nil unless path && File.file?(path) && task.source_line > 0

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]

      origins = nil
      clauses.each do |clause|
        next unless pos = locate_conditional_origin(lines, name_idx, key, clause)
        (origins ||= Hash(String, {String, Int32, Int32}).new)[clause] = {File.expand_path(path), pos[0] + 1, pos[1]}
      end
      origins
    end

    private def conditional_deprecation_text(task : Task, key : String, raw : String, that_index : Int32? = nil, header : String = DELIMITERS_DEPRECATION_HEADER, footer : String = "") : String?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]

      # assert's `that:` items point their Origin at the item's own
      # scalar line:column, found by the item-position scan, not at the
      # `key:` line's value token the way when:/until: do. A task with
      # DUPLICATE `that:` keys collapses to a single surviving condition
      # ("Using last defined value only"), so the item index no longer
      # counts YAML occurrences and the positional scan would label the
      # FIRST key's line where real pins the Origin on the value that
      # survived - the LAST one (fogartyp.ora-host's double `that:`,
      # issue #1136). Matching the condition's own text first lands on
      # the surviving line; shapes the text can't be found in (folded
      # list form, escaped scalars) fall back to the positional scan,
      # which is exact for every single-`that:` task.
      located_key = if that_index
                      if pos = (that_inline_value_position(lines, name_idx, raw) ||
                                ResultDisplay.assert_that_position(lines, name_idx, that_index))
                        {pos[0] - 1, pos[1]}
                      end
                    else
                      locate_conditional_origin(lines, name_idx, key, raw)
                    end
      return nil unless located_key
      key_idx, column = located_key

      String.build do |io|
        io << header
        io << origin_context_block(path, lines, key_idx + 1, column)
        io << footer
      end
    end

    # The inline `that: <value>` line whose value IS the given condition
    # text (1-based line, 1-based value column) - the surviving value's
    # own position under duplicate `that:` keys. Only inline scalar
    # values match; a folded list form has its items on "- " lines and
    # returns nil for the positional fallback to handle.
    private def that_inline_value_position(lines : Array(String), name_idx : Int32, raw : String) : {Int32, Int32}?
      needle = raw.strip
      return nil if needle.empty?
      return nil if name_idx < 0 || name_idx >= lines.size
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      that_indent = task_key_indent + 2
      key_needle = /\A[ \t]*that[ \t]*:/
      ((name_idx)...lines.size).each do |idx|
        line = lines[idx]
        break if idx > name_idx && next_task_marker?(lines, name_idx, line)
        next unless (line.size - line.lstrip.size) == that_indent
        key_match = line.match(key_needle)
        next unless key_match
        rest = line[key_match.end(0)..]
        next if rest.strip.empty?
        value = rest.lstrip
        # A YAML scalar wrapped in ONE matching quote pair loses its
        # quotes before the comparison - the parsed condition has none
        # (same tolerance locate_conditional_origin's item branch uses).
        text = unquote_matching_quotes(value) || value
        next unless text.strip == needle
        column = value_column(line, key_match.end(0))
        return {idx + 1, column}
      end
      nil
    end

    # YAML node properties (an anchor `&first` or a tag `!!str`) stand in
    # FRONT of a scalar's value in the source while the parsed value the
    # engine matches against has none - real 2.21.6 still labels such a
    # clause's Origin at the node's own column, so the comparison has to
    # see the bare value (tecnativa.docker's swarm/present.yml anchors a
    # when: list item `- &first inventory_hostname == ...|first`).
    private def strip_yaml_node_properties(text : String) : String
      rest = text.lstrip
      loop do
        match = rest.match(/\A(?:&[^\s]+|!!?[A-Za-z_][\w.\/:-]*)/)
        break unless match
        rest = rest[match[0].size..].lstrip
      end
      rest
    end

    # The conditional's own YAML origin: the `key:` line's value token
    # (column at the value's first character, quote included), or - for
    # the folded list form - the list ITEM line whose content matches the
    # raw conditional (real points each list item's origin at its own
    # line). Best-effort: the parser doesn't track per-task source
    # positions, so the task is located by its `- name:` line (same
    # approach as locate_name_line's callers).
    private def locate_conditional_origin(lines : Array(String), name_idx : Int32, key : String, raw : String) : {Int32, Int32}?
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      # The task's keywords ("when:"/"when" callers pass) stand at the
      # task entry's own indent; a named task's anchor is its "- name:"
      # dash line (keys = dash indent + 2), a nameless fallback's anchor
      # already IS a key line.
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      # A NAMELESS task's mapping can open with the clause key ON its own
      # dash line (`- when: ...`, dubzland.nginx's tasks/packages.yml:8):
      # real pins the Origin at that line's value token, but the scan
      # below walks the keys after the anchor line. The anchor's own key
      # therefore reads as an ordinary key line first, with the `- `
      # counted as two indent columns - the same width as two spaces, so
      # every value column stays unchanged.
      scan_anchor = if anchor.strip.starts_with?("- ")
                      "#{anchor[0...anchor_indent]}  #{anchor[(anchor_indent + 2)..]}"
                    else
                      anchor
                    end
      ((name_idx)...lines.size).each do |idx|
        line = idx == name_idx ? scan_anchor : lines[idx]
        stripped = line.strip
        # The scan runs "to the next task", and Ansible's own display
        # locates the conditional at the task's own keyword regardless
        # of what the task map happens to hold before it: a DEEPER
        # "- " line is a nested list still belonging to this task (the
        # real-role shape of issue #247 - lotusnoir.apps_consul_exporter's
        # `vars:` first_found list before its `when:`), while the next
        # task's dash sits at the anchor's own dash indent.
        break if stripped.starts_with?("- ") && (line.size - line.lstrip.size) <= task_key_indent - 2
        # Equally, a nested entry's own deeper-indented `when:` (a
        # subtask's or a nested mapping's) is not this task's keyword -
        # accepting it would mislabel the Origin.
        # assert:'s `that:` is an action-plugin ARGUMENT, nested one level
        # under the module key (`ansible.builtin.assert:`), so its callers
        # locate it one indent deeper than a task-level keyword - a
        # `when:`/`until:` at that depth is a nested entry's own and stays
        # rejected (the mislabel guard below).
        key_indent = key == "that" ? task_key_indent + 2 : task_key_indent
        next unless stripped.starts_with?("#{key}:") && (line.size - line.lstrip.size) == key_indent
        after_key = line.index!("#{key}:") + key.size + 1
        rest = line[after_key..]
        if rest.lstrip.empty?
          # Folded list form: scan the item lines for the raw conditional.
          item_dash_indent : Int32? = nil
          ((idx + 1)...lines.size).each do |item_idx|
            item_line = lines[item_idx]
            item_stripped = item_line.strip
            item_indent = item_line.size - item_line.lstrip.size
            unless item_stripped.starts_with?("- ")
              # A wrapped YAML scalar continues the PREVIOUS item one
              # indent deeper than that item's own dash and stays part
              # of the same list. Only a line indented DEEPER than the
              # current item's dash is a continuation; anything at or
              # above the dash indent ends the list.
              break unless item_dash_indent && item_indent > item_dash_indent
              next
            end
            item_dash_indent ||= item_indent
            item = strip_yaml_node_properties(ResultDisplay.folded_list_item_text(lines, item_idx, item_indent)).strip
            # ansible pins the Origin on the clause's own text, and a
            # clause can legitimately END in a quote character (e.g.
            # `user_setup_group != "root"`): stripping quotes from both
            # ends unconditionally removes that trailing quote, the item
            # no longer matches the raw clause, and the Origin lookup
            # silently fails. Only a YAML scalar wrapped in ONE matching
            # quote pair may lose its quotes.
            # A whitespace-only clause reaches here stripped to "", while its
            # YAML item keeps those spaces inside the quotes (`- '   '`), so
            # the quote-stripped text has to be compared ignoring surrounding
            # whitespace too - an exact-only match dropped the whole Origin
            # chain for that item where real prints it (issue #2171).
            unquoted = unquote_matching_quotes(item) || item
            next unless item == raw.strip || unquoted.strip == raw.strip
            dash_idx = item_line.index!("- ")
            column = value_column(item_line, dash_idx + 2)
            return {item_idx, column}
          end
          # A `when:` value can also be a multi-line PLAIN scalar
          # ("need_update.changed\nor need_update | failed", AAbouZaid.yourls
          # issue #817): no "- " item lines exist, so the item scan above
          # returns without a match and the whole [ERROR] chain used to be
          # silently skipped. Real 2.19.11 still prints the chain there,
          # pinning the caused-by Origin on the scalar's FIRST line at its
          # own indent (the folded expression's start column), so collect
          # the continuation lines (deeper than the key, still inside this
          # task), fold them the way YAML does and only label on an exact
          # match - an unmatched scan stays silent like every other
          # locator miss here.
          key_line_indent = line.size - line.lstrip.size
          cont_idx = idx + 1
          pieces = [] of String
          first_cont : {Int32, Int32}? = nil
          while cont_idx < lines.size
            cont_line = lines[cont_idx]
            cont_indent = cont_line.size - cont_line.lstrip.size
            break unless cont_indent > key_line_indent
            cont_stripped = cont_line.strip
            break if cont_stripped.starts_with?("- ") && cont_indent <= task_key_indent - 2
            unless cont_stripped.empty?
              first_cont ||= {cont_idx, cont_indent + 1}
              pieces << cont_stripped
            end
            cont_idx += 1
          end
          if first = first_cont
            # The sequence can also OPEN on a continuation line (`when:`
            # then `  ["a", false]`) - real still labels the failing item's
            # own token there (live-verified vs 2.21.6).
            first_line = lines[first[0]]
            first_offset = first[1] - 1
            if first_line[first_offset]? == '['
              if item_pos = locate_flow_sequence_item(lines, first[0], first_offset, raw)
                return item_pos
              end
            end
            folded = strip_yaml_node_properties(pieces.join(" "))
            # A quoted multi-line scalar keeps its quote characters in the
            # source lines while the parsed clause has none - the same
            # single-matching-quote-pair tolerance the item branch above
            # applies.
            return first if folded == raw.strip || unquote_matching_quotes(folded) == raw.strip
          end
          return nil
        end
        value_start = value_column(line, after_key) - 1
        # A FLOW-sequence value (`when: ["nope", false]`) is ONE node in
        # the source while real labels the failing clause's own item token
        # - the value token this scan returns is the `[`, one column left
        # of it (live-verified vs 2.21.6, issue #2901). An unreadable or
        # unmatched flow sequence keeps the value token.
        if rest.lstrip.starts_with?('[')
          if item_pos = locate_flow_sequence_item(lines, idx, value_start, raw)
            return item_pos
          end
        end
        return {idx, value_start + 1}
      end
      nil
    end

    # The item token real reports for a failing clause of a FLOW-sequence
    # conditional (`when: ["nope", false]`): the sequence's text runs from
    # the value token to its closing bracket (YAML folds item line breaks
    # to single spaces, so it can span lines) and the clause belongs to the
    # first top-level item whose text matches it the way the folded-list
    # branch matches its item lines - quote pairing and node properties
    # included. nil when the text is unreadable or no item matches, so the
    # caller keeps the value token.
    private def locate_flow_sequence_item(lines : Array(String), key_idx : Int32, value_start : Int32, raw : String) : {Int32, Int32}?
      target = raw.strip
      FlowSequenceSource.items(lines, key_idx, value_start).each do |(line_idx, column, text)|
        return {line_idx, column} if flow_conditional_clause_matches?(text, target)
      end
      nil
    end

    # Whether a flow item's source text is the failing clause: the parsed
    # clause has already lost its YAML quote pairing, node properties and
    # folded line breaks, so compare the item in that shape (only ONE
    # matching quote pair may lose its quotes - a clause can legitimately
    # END in a quote character, as the folded-list item scan notes).
    private def flow_conditional_clause_matches?(item : String, target : String) : Bool
      folded = strip_yaml_node_properties(item.strip.gsub(/\s+/, " ")).strip
      return true if folded == target
      unquote_matching_quotes(folded) == target
    end

    # ansible-core 2.19 tracks each templated value's source origin
    # ("data lineage") and labels a non-boolean conditional error with
    # where the tested value was DEFINED:
    #   "Conditional result (True) was derived from value of type 'str'
    #   at '/path/playbook.yml:5:12'. Conditionals must have a boolean
    #   result."
    # With a host in scope the position comes from var_origin_for - the
    # same layer-resolution the template-error warning block already
    # uses, so a role defaults/vars definition (round 5210000,
    # ktechmidas.openvpn's `when:` on a role default) is labeled just
    # like a play-var one, and a value whose winning layer has no file
    # origin (registered result, fact, set_fact, CLI -e, inventory line)
    # stays undecorated rather than mislabeled with a file position real
    # wouldn't print. The host-less fallback keeps the original narrow
    # shape (the playbook file's own play vars, via YamlSourceMap).
    # Full lineage (deeper chains) is still not tracked; when the
    # variable isn't found the message is returned unchanged, never
    # guessed at. A compound when: expression has no single defining
    # var, so real's lineage there labels the when: token itself -
    # handled below for the one captured shape ('int', issue #21).
    # `clause_key`/`clause_raw` name the conditional clause whose strict
    # result is being decorated ("when" by default): the RUNTIME-sourced
    # and compound-expression branches below locate the ORIGINATING
    # clause's value token, so changed_when:/failed_when: and until:
    # callers pass their own clause key and raw text, not the when: shape.
    private def decorate_conditional_value_origin(task : Task, msg : String, host : Host? = nil, operand : String? = nil, clause_key : String = "when", clause_raw : String? = nil, loop_item : JSON::Any? = nil, loop_index : Int32? = nil, vars : Hash(String, JSON::Any)? = nil) : String
      return msg unless msg.includes?("Conditionals must have a boolean result")
      return msg if msg.includes?(" at '") || msg.includes?(" at \"")
      # A YAML null's strict check reports no origin: real 2.19 has no
      # datatag on a NoneType value, so `vars: {nullvar: }` behind
      # `when: nullvar` (or a compound `users_group is defined and
      # users_group` with a null `users_group:`) is labeled
      # `at '<unknown>'` - no file position, unlike every other tested
      # type (issue #342, live-verified 2.19).
      if msg.includes?("was derived from value of type 'NoneType'")
        return with_origin_clause(msg, "'<unknown>'")
      end
      context : Hash(String, JSON::Any)? = vars
      context_for = ->(h : Host) : Hash(String, JSON::Any) do
        if existing = context
          existing
        else
          built = build_vars_context(task, h)
          context = built
          built
        end
      end
      # A when: LIST (and a merged import_tasks: when:, issue #325) is
      # strict-checked per CLAUSE in evaluate_when_items, so the raised
      # failure belongs to the remembered failing clause and real's
      # lineage labels that clause's tested value's defining site -
      # a bare child `when: packages_accept` behind a truthy import
      # when: is labeled defaults/main.yml:3:18, not the child task's
      # when: token the joined string produced. A compound failing
      # clause has no single defining var and keeps the when-token
      # labeling the compound branch below already gives the joined
      # condition.
      raw = if operand
              operand
            elsif task.when_condition_list
              @last_failed_when_clause || task.when_condition.to_s.strip
            else
              task.when_condition.to_s.strip
            end
      # A looped task's when: reading the item (`when: item.when`) tests the
      # ITEM FIELD's own value, so ansible 2.19's data lineage labels the
      # strict failure with where THAT value was defined: the item's
      # `<key>:` value token inside the task's literal inline loop: list
      # (live-verified vs 2.19.11: two failing items report their OWN
      # item's `when:` value token - play.yml:20:17 and 23:17 - not the
      # task's when: token the compound branch below gives). Only a
      # literal inline list has per-item source positions to locate; a
      # templated loop: (or an unlocatable item) keeps the existing
      # fallback rather than guessing.
      if host && loop_index &&
         (m = raw.match(/\A\s*item(?:\.([A-Za-z_][A-Za-z0-9_]*)|\[\s*(?:'([^']+)'|"([^"]+)")\s*\])\s*\z/)) &&
         (key = m[1]? || m[2]? || m[3]?) &&
         (pos = loop_item_value_position(task, key, loop_index))
        return with_origin_clause(msg, "'#{pos[0]}:#{pos[1]}:#{pos[2]}'")
      end
      # A value a runtime YAML parse produced keeps the position of its own
      # node INSIDE the parsed document, and the parse has no path to name
      # (from_yaml parses a string, never a file), so real prints
      # `'<unknown>:<line>:<col>'` for a conditional testing it (issue
      # 2195, live-verified vs 2.21.6).
      if (h = host) && (parsed = parsed_document_origin(task, h, raw, context_for))
        return with_origin_clause(msg, "'#{parsed}'")
      end
      # Real templates a conditional written as one whole `{{ }}` span
      # before compiling the rendered text as an expression, and a bare
      # name (or a pass-through chain over one) keeps the value's own data
      # lineage through that render: `when: "{{ n }}"` labels the `n: 0`
      # token exactly as `when: n` does. Resolve the inner expression so
      # the same origin branch runs; clause-token fallbacks below still
      # scan for the original wrapper text.
      source_raw = raw
      if (inner = whole_span_template_expression(raw))
        raw = inner
      end
      # Real's data lineage looks through balanced outer parens: a bare
      # variable spelled `when: (x)` still tests x's own value and is
      # labeled with its defining site (live-verified vs 2.21.6, issue
      # 2980 tomhesse.traefik).
      raw = strip_chain_operand(raw)
      unless raw.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        return decorate_compound_conditional_origin(task, msg, host, raw, source_raw, clause_key, clause_raw, context_for)
      end
      if h = host
        origin = template_chain_origin(task, h, raw, context_for.call(h))[:origin]
        case origin
        when FileVarOrigin
          # Inventory host/group vars are stored line-only (no column), and
          # real's lineage for an inventory-defined value also names just the
          # file and line (` at '<inv.ini>:1'`), so a columnless origin is
          # still a usable one - only the column is dropped, not the clause.
          return with_origin_clause(msg, "'#{origin.path}:#{origin.line}'") if origin.column <= 0
          return with_origin_clause(msg, "'#{origin.path}:#{origin.line}:#{origin.column}'")
        when TextVarOrigin
          # Real's CLI-extra-var lineage: `at "<CLI option '-e'>"` -
          # double quotes, no position (live-verified 2.19.11).
          return msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
            "was derived from value of type '#{$1}' at \"#{origin.label}\""
          end
        when RuntimeVarOrigin
          # Registered result or gathered fact: real's lineage labels
          # the conditional's own when: token position (live-verified
          # 2.19.11). Same failing-clause fallback as the compound branch
          # above: a when: LIST caller passes no clause_raw, and the
          # joined when_condition string matches no list item (issue
          # 547).
          return msg unless (tok = when_token_position(task, clause_key, clause_raw || source_raw))
          return msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
            "was derived from value of type '#{$1}' at '#{tok[0]}:#{tok[1]}:#{tok[2]}'"
          end
        else
          return msg
        end
      end
      path = @playbook_file
      return msg unless path && File.file?(path)
      return msg unless pos = bare_var_definition_pos(path, task, raw)
      msg.sub(/was derived from value of type '([a-zA-Z]+)'/) do
        "was derived from value of type '#{$1}' at '#{path}:#{pos[0]}:#{pos[1]}'"
      end
    end

    # decorate_conditional_value_origin's compound-operand branch
    # (issue #3295): extracted verbatim - the pass-through checks
    # keep their exact order (default-filter ident, subscripted
    # default leaf, deciding bare operand, imported when: token,
    # plain dotted/subscripted leaf, then the when:-token fallback).
    private def decorate_compound_conditional_origin(task : Task, msg : String, host : Host?, raw : String, source_raw : String, clause_key : String, clause_raw : String?, context_for : Proc(Host, Hash(String, JSON::Any))) : String
      # ansible's `default` filter is a pass-through for a defined
      # variable, so the conditional's tested value keeps that
      # variable's own lineage: real 2.19 labels its strict-conditional
      # error with the variable's DEFINING position, not the when: token
      # (issue #251, HUIT-AcademicTechnology-Ops.ansible-role-splunk-
      # universal-forwarder: role-defaults `splunk_uf_inputs_conf_
      # template: inputs.conf.j2` behind `var | default(false)` was
      # labeled defaults/main.yml:21:33 by real and tasks/main.yml:54:9
      # by us). An EMPTY-string value keeps that lineage too: real
      # 2.19.11 labels `gitlab_version: ""` (role default) behind
      # `when: gitlab_version | default(false)` with the default's own
      # value position, not the when: token (issue #877, JonasPammer.
      # gitlab - we printed tasks/main.yml:38:9 where real printed
      # defaults/main.yml:10:17). The ONE-argument spelling passes a
      # defined value through whatever its type, so a tested container
      # keeps its lineage too: `when: ntpd_provider_defaults |
      # default(false)` over an include_vars:-loaded dict is labeled with
      # the dict's own value position in the included file, not the
      # when: token (issue #1600, stafwag.ntpd - live-verified vs
      # 2.21.6). The filter's boolean form (`d(fallback, true)`) only
      # substitutes for a FALSY value, so a tested container's lineage
      # still isn't followed (only a string was, as before). An
      # undefined variable, or a fresh fallback value, has no lineage to
      # follow, and when even a pass-through value's origin can't be
      # found, the compound when:-token labeling below stays in charge
      # rather than guessing. The chain walk below reaches the same
      # helper for a `NAME | d(...)` operand that DECIDES an and/or
      # chain, so both spellings resolve one way only.
      if (h = host) && (ident = default_pass_through_variable(task, h, raw, context_for))
        return decorate_conditional_value_origin(task, msg, h, ident, clause_key, clause_raw, vars: context_for.call(h))
      end
      # The same pass-through rule reaches a subscripted/dotted operand
      # (`repositories['ubuntu'] | default(false)`): the tested value is
      # the subscripted leaf's own, so real labels the leaf's DEFINING
      # site - the sequence start of the `ubuntu:` list
      # (issue #627, arillso.repositories' looped "include subtasks
      # repository"), not the when: token the compound branch below
      # gives. A leaf the context can't resolve (or a non-file base
      # origin) has no definable site and stays with the compound
      # branch rather than guessing.
      if (h = host) && (parts = subscripted_default_operand_parts(raw)) &&
         defined_subscripted_leaf?(task, h, parts, context_for) &&
         (leaf = dotted_leaf_origin(task, h, parts, context_for.call(h))).is_a?(FileVarOrigin) && leaf.column > 0
        return with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
      end
      # An and/or chain returns one operand's own value, so real labels
      # the error with that operand variable's defining origin
      # (`nvm_dir and not nvm_profile` with both "" -> nvm_dir's play-var
      # position, live-verified 2.19.11).
      if (h = host) && (deciding = deciding_bare_operand(task, h, raw, context_for))
        return decorate_conditional_value_origin(task, msg, h, deciding, clause_key, clause_raw, vars: context_for.call(h))
      end
      # A block: child a static import inlined needs no own-file scan:
      # the failing compound clause's token lives in the IMPORTING file
      # (the parser stamps every block descendant with the import's
      # clause positions, issue #333, ivansible.lin_rclone's install.yml
      # block child behind main.yml's
      # `when: lin_rclone_mounts |d([],true)` - real prints
      # ` at '<main.yml>:5:9'`). The failing clause text is exactly a
      # recorded import clause's key, so the lookup pins real's
      # importing-file position where the own-file scan below finds
      # nothing (no such text exists in the child's file at all). Only
      # when: callers consult it: the map holds import when: clauses
      # only, and an until:/changed_when:/failed_when: query must not
      # borrow a coincident when: text's position.
      if clause_key == "when" &&
         (clause_origin = task.imported_when_origins.try { |origins| origins[source_raw]? }) &&
         File.file?(clause_origin[0])
        return with_origin_clause(msg, "'#{clause_origin[0]}:#{clause_origin[1]}:#{clause_origin[2]}'")
      end
      # An unfiltered dotted/subscripted operand (`aws_ec2_hostname.
      # tag_based`) tests that LEAF's own stored value, so real's
      # lineage labels where the leaf was written, not the when: token
      # the compound branch below gives: mateothegreat.aws_ec2_hostname's
      # role-default mapping `aws_ec2_hostname: {tag_based: "true"}`
      # behind `when: aws_ec2_hostname.tag_based` is labeled
      # defaults/main.yaml:2:14 by real (issue #1395). A leaf whose base
      # variable has no file origin (registered result, fact, loop item)
      # or whose position can't be located keeps the when-token labeling
      # rather than guessing.
      if (h = host) && (parts = plain_path_operand_parts(raw)) &&
         (leaf = dotted_leaf_origin(task, h, parts, context_for.call(h))).is_a?(FileVarOrigin) && leaf.column > 0
        return with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
      end
      # Any other compound when: (`x is defined and x|length`,
      # `lst | d([], true)`): the tested value is created by the
      # expression itself, and real reports the when: value token's
      # position - the same position as the second Origin: block,
      # whatever the value's type (int, str, list, ... live-verified).
      # A when: LIST caller passes no clause_raw, so the locator must
      # get the remembered FAILING clause's text: the joined
      # when_condition string matches no list item, the locate fails,
      # and the `at '...'` lineage clause silently drops out of the
      # message (issue #547, lean_delivery.gitlab_runner's
      # `gitlab_ci_token | length` clause).
      if (tok = when_token_position(task, clause_key, clause_raw || source_raw))
        return with_origin_clause(msg, "'#{tok[0]}:#{tok[1]}:#{tok[2]}'")
      end
      return msg
    end

    # The inner expression of a conditional written as one whole `{{ }}`
    # template span, or nil for any other operand. Nested template markers
    # mean the delimiters belong to several spans (or a statement), not one
    # whole-span template.
    private def whole_span_template_expression(raw : String) : String?
      text = raw.strip
      return nil unless text.size > 4 && text.starts_with?("{{") && text.ends_with?("}}")
      inner = VarSubstitutor.whole_span_expression(text)
      return nil if inner.empty?
      return nil if inner.includes?("{{") || inner.includes?("}}") ||
                    inner.includes?("{%") || inner.includes?("%}") ||
                    inner.includes?("{#") || inner.includes?("#}")
      inner
    end

    # `msg` with " at <location>" appended to its "was derived from value
    # of type 'T'" clause (location already quoted).
    private def with_origin_clause(msg : String, location : String) : String
      return msg unless (type_match = msg.match(/was derived from value of type '([a-zA-Z]+)'/))
      clause = "was derived from value of type '#{type_match[1]}'"
      msg.sub(clause, "#{clause} at #{location}")
    end

    # The innermost variable a stored single-variable template chain leads
    # to, with that variable's own origin. ansible's data lineage follows a
    # stored value that is itself a single-variable template: with
    # `gitlab_cond: "{{ gitlab_flag }}"` and `when: gitlab_cond`, real
    # labels the error with the INNERMOST source value's defining position
    # (where gitlab_flag's literal was written), not the templated var's
    # own line - live-verified vs 2.19.11 (issue #151). The `| default(...)`
    # spelling chains the same way, and a test of a LEAF of such a value
    # (`rsync_server_paths.dirs.log.path` behind a role default
    # `rsync_server_paths: "{{ _rsync_server_paths }}"`, issue #2445) lands
    # on the innermost source's own leaf token too.
    #
    # Every origin reader - the bare `when: name` arm and the dotted
    # `name.leaf` path arm alike - follows the chain through here, so one
    # value is labelled the same site whichever spelling tested it. When
    # the chain cannot be followed further the current name keeps its own
    # origin: an inner var with no defined origin is left in place rather
    # than guessed at.
    private def template_chain_origin(task : Task, host : Host, name : String, vars : Hash(String, JSON::Any)) : NamedTuple(name: String, origin: VarOrigin?)
      origin = var_origin_for(task, host, name, runtime_marker: true)
      TEMPLATE_CHAIN_MAX_DEPTH.times do
        # A set_fact's stored context value is already rendered, so a
        # chain rooted at a set_fact (`repo_url: "{{ __repo_url }}"`)
        # never followed past it through the context value alone -
        # and real 2.19's lineage for such a value still names the
        # INNERMOST source, the line the template finally reads
        # (issue #508: `repo_url | default(false)` behind one set_fact
        # was labeled with the set_fact value token where real points
        # at the vars file's own `__repo_url` line). When the current
        # var's winning origin is its recorded set_fact one, read the
        # value token's own source text instead: a token that is a
        # single-variable template continues the chain, anything else
        # keeps the set_fact origin (an inner var with no origin does
        # the same). Identity comparison, not value equality: only the
        # recorded set_fact entry proves the value really came from
        # the set_fact task, not from a higher-precedence layer
        # shadowing the same name.
        sf_origin = @set_fact_origins[host.name]?.try(&.[name]?)
        set_fact_token : String? = nil
        if sf_origin.is_a?(FileVarOrigin) && sf_origin.column > 0 &&
           origin.is_a?(FileVarOrigin) && origin.same?(sf_origin) &&
           File.file?(sf_origin.path) &&
           (line_text = cached_file_lines(sf_origin.path)[sf_origin.line - 1]?) &&
           sf_origin.column - 1 < line_text.size
          token = line_text[sf_origin.column - 1..].strip
          # a trailing comment is not part of the value token
          token = token.sub(/\s+#.*\z/, "")
          # a quoted scalar keeps its quoting out of the template check
          token = unquote_matching_quotes(token) || token
          set_fact_token = token
        end
        value = set_fact_token || vars[name]?.try(&.raw)
        break unless value.is_a?(String)
        m = value.match(/\A\s*\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:\|\s*default\([^)]*\)\s*)?\}\}\s*\z/)
        break if m.nil?
        inner = var_origin_for(task, host, m[1], runtime_marker: true)
        break if inner.nil?
        name = m[1]
        origin = inner
      end
      {name: name, origin: origin}
    end

    # The origin real reports for a conditional whose tested value came out
    # of a YAML document parsed AT RUNTIME, or nil when this operand is not
    # such a value.
    #
    # ansible-core tags every node a YAML parse builds with its position
    # inside the parsed text, and `from_yaml` parses a string rather than a
    # file, so that tag has no path to name - an Origin that prints as
    # `<unknown>:<line>:<column>`. A conditional testing the node then
    # reports where the node sits in the document (live-verified vs 2.21.6:
    # the `auth_token` value at line 4 column 15 of a teleport config is
    # labelled `at '<unknown>:4:15'`, a mapping at `<unknown>:4:3`, a flow
    # sequence at its own `[`).
    #
    # The tag survives only while the tested value IS that node: a filter
    # that builds a new value drops it, so the caller keeps the when-token
    # labelling for those (see #parsed_document_preserving_filter?).
    private def parsed_document_origin(task : Task, host : Host, raw : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (operand = document_path_operand(raw))
      parts, filters = operand
      leaf = path_leaf_value(context_for.call(host)[parts[0]]?, parts[1..])
      return nil unless leaf
      return nil unless filters.all? { |filter| parsed_document_preserving_filter?(filter, leaf.as_s?) }
      return nil unless (document = parsed_document_text(task, host, parts[0], context_for))
      return nil unless (pos = YamlSourceMap.scan(document).at?(parts[1..].join("/")))
      "<unknown>:#{pos[0]}:#{pos[1]}"
    end

    # A conditional operand's base variable, its `.key`/`['key']` access
    # chain and the filters applied to it (`old_conf.teleport.auth_token |
    # string` -> {["old_conf", "teleport", "auth_token"], ["string"]}; a
    # bare `old_conf` -> {["old_conf"], []}), nil for any other shape: a
    # compound expression, an access whose key is itself an expression, or
    # nothing this decoration can follow.
    private def document_path_operand(raw : String) : {Array(String), Array(String)}?
      chain = VariableSubstitutor::FilterEngine.split_chain(raw.strip)
      return nil if chain.empty?
      return nil unless (m = chain[0].match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)*)\z/))
      {path_access_parts(m[1], m[2]), chain[1..]}
    end

    # The value *keys* reach below the container *node*, nil when the path
    # does not resolve in this scope (an undefined name, a missed key).
    private def path_leaf_value(node : JSON::Any?, keys : Array(String)) : JSON::Any?
      keys.each do |key|
        node = node.try(&.as_h?).try(&.[key]?)
        return nil unless node
      end
      node
    end

    # Whether *filter* hands its argument through unchanged, keeping the
    # parse tag on it. `default`/`d` (`default(...)` passes a defined value
    # through) and `mandatory` are pass-throughs whatever the value;
    # `string` re-renders a str as itself but builds a NEW str from
    # anything else, so it preserves the tag only over a string
    # (live-verified vs 2.21.6: `...auth_token | string` over a str keeps
    # `<unknown>:4:15`, `old_conf.teleport | string` over a dict and
    # `...auth_token | trim` print the when token).
    private def parsed_document_preserving_filter?(filter : String, leaf_string : String?) : Bool
      return true if filter == "mandatory" || filter.matches?(/\A(?:default|d)\s*\(.*\)\z/m)
      !leaf_string.nil? && filter == "string"
    end

    # The YAML text whose parse produced *name*'s value, or nil when the
    # value did not come from one. Only a `{{ ... | from_yaml }}` set_fact:
    # write records the text it parsed (a YAML file loaded by
    # include_vars: keeps its own file origin instead, and a literal
    # container never went through a parser at all).
    #
    # The text is recovered by re-READING the filter chain's input half -
    # `old_conf_raw['content'] | b64decode` in the role that raised this -
    # in the same scope a re-render would use. Only a plain variable path
    # feeding argument-free filters is re-read: a call in the chain can run
    # a command or reach outside the variables (`pipe`, `lookup`), and
    # recovering the text must never repeat such a side effect.
    private def parsed_document_text(task : Task, host : Host, name : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (write = VarSubstitutor.set_fact_value_text(host.name, name))
      stripped = write.strip
      return nil unless stripped.size > 4 && stripped.starts_with?("{{") && stripped.ends_with?("}}")
      inner = VarSubstitutor.whole_span_expression(stripped)
      return nil if inner.includes?("{{")
      chain = VariableSubstitutor::FilterEngine.split_chain(inner)
      return nil if chain.size < 2
      return nil unless chain[-1].matches?(/\A(?:ansible\.builtin\.)?from_yaml(?:_all)?\z/)
      return nil unless chain[0].matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)*\z/)
      return nil unless chain[1...-1].all? { |segment| segment.matches?(/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?\z/) }
      value = begin
        VariableSubstitutor::JinjaRenderer.new(context_for.call(host).dup, decode: true).evaluate_value!(chain[0...-1].join(" | "))
      rescue
        # Best-effort probe: any failure means no recorded document text.
        return
      end
      value.try(&.as_s?)
    end

    # The variable whose own stored value a `default`-pass-through operand
    # tests, or nil when *operand* is not that shape.
    #
    # ansible's `default`/`d` filter hands a DEFINED value back unchanged, so
    # an operand spelled `NAME | d(...)` tests NAME's own value and real
    # labels the strict non-boolean failure with NAME's DEFINING site, exactly
    # as a bare `NAME` would (issue #2418, debops-contrib.etckeeper: the
    # deciding operand of `(vcs == 'git' and vcs_user|d() and vcs_email|d())`
    # is the empty role-default string, which real labels
    # defaults/main.yml:98:22 and we labelled with the when: token). Both the
    # whole-expression spelling and the and/or chain's deciding operand
    # resolve through this one helper, so the two can never disagree.
    #
    # An undefined variable, or the boolean `d(fallback, true)` form over a
    # falsy non-string, yields the FILTER's fresh fallback value - no lineage
    # to follow - so those stay nil.
    private def default_pass_through_variable(task : Task, host : Host, operand : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return nil unless (m = operand.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s*\|\s*d(?:efault)?\s*\((.*)\)\s*\z/m))
      ident = m[1]
      value = context_for.call(host)[ident]? || return nil
      return nil unless default_arg_count(m[2]) == 1 || value.raw.is_a?(String)
      var_origin_for(task, host, ident, runtime_marker: true) ? ident : nil
    end

    # The number of top-level (quote/bracket aware) arguments in a
    # `default(...)` filter's text - 0 for an empty text, 1 for the plain
    # `default(fallback)` spelling this decoration follows as a pass-through.
    private def default_arg_count(args : String) : Int32
      text = args.strip
      return 0 if text.empty?
      depth = 0
      quote : Char? = nil
      count = 1
      text.each_char do |char|
        if open = quote
          quote = nil if char == open
        elsif char == '\'' || char == '"'
          quote = char
        elsif char == '(' || char == '[' || char == '{'
          depth += 1
        elsif char == ')' || char == ']' || char == '}'
          depth -= 1
        elsif char == ',' && depth == 0
          count += 1
        end
      end
      count
    end

    # The path parts of a subscripted/dotted `default`-pass-through operand
    # (`repositories['ubuntu'] | default(false)` -> ["repositories",
    # "ubuntu"], `n.a | d(false)` -> ["n", "a"]), nil for any other shape -
    # only the pass-through spelling this decoration mirrors is matched,
    # so a subscript key that is itself an expression falls through.
    private def subscripted_default_operand_parts(raw : String) : Array(String)?
      return nil unless (m = raw.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)+)\s*\|\s*d(?:efault)?\s*\(.*\)\s*\z/))
      path_access_parts(m[1], m[2])
    end

    # The path parts of an UNFILTERED dotted/subscripted operand
    # (`aws_ec2_hostname.tag_based` -> ["aws_ec2_hostname", "tag_based"],
    # `roles['db'].port` -> ["roles", "db", "port"]), nil for any other
    # shape: a filter chain, a compound expression, or a subscript key
    # that is itself an expression (no single key to look up).
    private def plain_path_operand_parts(raw : String) : Array(String)?
      return nil unless (m = raw.strip.match(/\A([A-Za-z_][A-Za-z0-9_]*)((?:(?:\[\s*(?:'[^']+'|"[^"]+")\s*\])|\.[A-Za-z_][A-Za-z0-9_]*)+)\s*\z/))
      path_access_parts(m[1], m[2])
    end

    # A base variable name plus its rendered `.key`/`['key']` access
    # chain, as the nested-key path YamlSourceMap keys positions by.
    private def path_access_parts(base : String, access : String) : Array(String)
      parts = [base]
      access.scan(/(?:\[\s*(?:'([^']+)'|"([^"]+)")\s*\])|\.([A-Za-z_][A-Za-z0-9_]*)/) do |access_match|
        # A dot access leaves the bracket alternatives' groups unmatched,
        # so every group must be read optionally.
        key = access_match[1]? || access_match[2]? || access_match[3]?
        parts << key if key
      end
      parts
    end

    # Whether the subscripted leaf actually resolves in the host's context:
    # `default(...)` only passes through a DEFINED value, so an unresolvable
    # path means the tested value was the fallback (no lineage to follow).
    # The base name is resolved through the same single-variable template
    # chain the leaf's origin lookup follows (template_chain_origin), so a
    # `repos: "{{ _repos }}"` indirection over an include_vars:-loaded dict
    # still counts as defined - the caller's origin lookup would otherwise
    # be skipped and the leaf's file position lost (issue #2445).
    private def defined_subscripted_leaf?(task : Task, host : Host, parts : Array(String), context_for : Proc(Host, Hash(String, JSON::Any))) : Bool
      context = context_for.call(host)
      node = context[template_chain_origin(task, host, parts[0], context)[:name]]?
      return false unless node
      parts[1..].each do |key|
        node = node.as_h?.try(&.[key]?)
        return false unless node
      end
      true
    end

    # assert:'s non-bool that: failure carries the same " at '...'"
    # lineage clause real 2.19 labels the fatal msg with for when: - the
    # tested value's defining site - but the action plugin has no route
    # to var_origin_for, so the result carries the failing item's raw
    # text (_ansible_that_raw) and the executor adds the clause here, on
    # the way through apply_changed_failed_when. A bare identifier goes
    # through the same decoration the when: path applies (play var, role
    # default, CLI -e, runtime values); a dotted/subscripted
    # `name.key.more` reference points at the nested key's VALUE token in
    # the file that supplies `name` (dotted_leaf_origin's own rule,
    # reached through the same single-variable template chain the when:
    # path follows); a `x | default(...)`
    # pass-through keeps the operand var's own lineage whatever its
    # type. When nothing can be located reliably, the msg is returned
    # undecorated - never guessed at.
    private def decorate_assert_that_origin(task : Task, result : JSON::Any, host : Host) : JSON::Any
      return result unless (raw = result["_ansible_that_raw"]?.try(&.as_s?)) &&
                           (msg = result["msg"]?.try(&.as_s?)) &&
                           msg.starts_with?("Task failed: Conditional result") &&
                           !msg.includes?(" at '") && !msg.includes?(" at \"")

      item = raw.strip.gsub(/\A["']|["']\z/, "")
      context : Hash(String, JSON::Any)? = nil
      context_for = ->(h : Host) : Hash(String, JSON::Any) do
        if existing = context
          existing
        else
          built = build_vars_context(task, h)
          context = built
          built
        end
      end
      decorated : String? = nil
      if (parts = plain_path_operand_parts(item)) &&
         (leaf = dotted_leaf_origin(task, host, parts, context_for.call(host))) &&
         leaf.is_a?(FileVarOrigin) && leaf.column > 0
        decorated = with_origin_clause(msg, "'#{leaf.path}:#{leaf.line}:#{leaf.column}'")
      elsif (name = default_pass_through_variable(task, host, item, context_for)) &&
            (origin = var_origin_for(task, host, name, runtime_marker: true)) &&
            (clause_body = assert_that_origin_clause(task, origin, item))
        decorated = with_origin_clause(msg, clause_body)
      elsif (deciding = deciding_bare_operand(task, host, item, context_for)) &&
            (origin = var_origin_for(task, host, deciding, runtime_marker: true)) &&
            (clause_body = assert_that_origin_clause(task, origin, item))
        decorated = with_origin_clause(msg, clause_body)
      elsif item.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
        # A bare identifier (and its single-template lineage chain):
        # decorate_conditional_value_origin's bare branch already renders
        # every origin shape, the runtime fallback included.
        candidate = decorate_conditional_value_origin(task, msg, host,
          operand: item, clause_key: "that", clause_raw: item, vars: context_for.call(host))
        decorated = candidate != msg ? candidate : nil
      elsif (tok = when_token_position(task, "that", item))
        # Any other compound has no single defining var: real labels the
        # failing that: item's own token (live-verified vs 2.19.11:
        # `that: [flag ~ 'suffix']` with play var flag: '' reports the
        # item line, exactly like when:'s own compound rule).
        decorated = with_origin_clause(msg, "'#{tok[0]}:#{tok[1]}:#{tok[2]}'")
      end
      return result unless decorated && decorated != msg

      hash = result.as_h.dup
      hash["msg"] = JSON::Any.new(decorated)
      JSON::Any.new(hash)
    end

    # assert:'s that: chain prints the same bare missing-name record a when:
    # clause does when the name was reached through a failing variable VALUE
    # (ConditionalUndefinedCause), pinned at that value's defining site. The
    # display path is a static class with no var layers, so the resolved
    # Origin is rendered here and rides the result (a stripped _ansible_ key
    # the chain builder picks up), resolved through the same
    # conditional_undefined_cause_origin the when: chain uses (issue #2417).
    private def attach_assert_that_cause_origin(task : Task, result : JSON::Any) : JSON::Any
      index = result["_ansible_that_index"]?.try(&.as_i64?) || return result
      msg = result["msg"]?.try(&.as_s?) || return result
      inner = strip_task_failed_prefix(msg)
      raw = ResultDisplay.assert_that_raw_text(task, index.to_i) || return result
      missing = ConditionalUndefinedCause.missing_name(inner, raw) || return result
      origin = conditional_undefined_cause_origin(task, missing, raw) || return result
      hash = result.as_h.dup
      hash["_ansible_that_cause_origin"] = JSON::Any.new(
        ErrorBlock.origin_context(origin.path, origin.line, origin.column))
      JSON::Any.new(hash)
    end

    # The quoted " at ..." clause body for a resolved VarOrigin on the
    # assert that: path - the same shapes decorate_conditional_value_
    # origin's bare branch renders, with a runtime-sourced value (no
    # defining site) falling back to the failing that: item's own token,
    # exactly as the when: path labels its own clause token there.
    private def assert_that_origin_clause(task : Task, origin : VarOrigin, raw : String) : String?
      case origin
      when FileVarOrigin
        origin.column <= 0 ? "'#{origin.path}:#{origin.line}'" : "'#{origin.path}:#{origin.line}:#{origin.column}'"
      when TextVarOrigin
        "\"#{origin.label}\""
      else
        return nil unless (tok = when_token_position(task, "that", raw))
        "'#{tok[0]}:#{tok[1]}:#{tok[2]}'"
      end
    end

    # The variable operand whose own value an `a and b` / `a or b` chain
    # returned (first falsy for `and`, first truthy for `or`), or nil when the
    # chain mixes operators, the deciding operand is a fresh value of its own
    # (a comparison's bool, a filter/call result) or the variable is
    # unresolvable. A `NAME is defined` operand is transparent to the chain's
    # result value (it evaluates to a real boolean that `and`/`or` passes
    # through), so real attributes the non-boolean result to the next deciding
    # operand's own value.
    private def deciding_bare_operand(task : Task, host : Host, expr : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      # A `when:` clause spelled `(a and b and c)` wraps the whole chain, so
      # the outer pair has to come off before the split - otherwise it lands
      # on the first/last operand and hides every operand in between.
      expr = strip_chain_operand(expr)
      # Operands after the deciding one are never evaluated (short-circuit),
      # so they may be comparisons (`nvm_dir and nvm_profile == '.bashrc'`
      # with nvm_dir "" is labeled by nvm_dir).
      chain = ConditionalEvaluator.split_boolean_chain(expr) || return nil
      is_or, operands = chain
      vars = context_for.call(host).dup
      operands.each do |operand|
        operand = strip_chain_operand(operand)
        # `NAME is defined` is a real boolean, which Jinja's `and`/`or`
        # passes through untouched: a passing test is skipped so the chain
        # reaches the bare variable whose own value is returned (and labeled
        # by ansible's lineage). Only a test that itself decides the chain
        # (undefined under `and`, defined under `or`) leaves a bool result.
        if (defined_test = operand.match(/\A([A-Za-z_][A-Za-z0-9_]*)\s+is\s+defined\z/))
          return nil if vars.has_key?(defined_test[1]) == is_or
          next
        end
        # `not NAME` is a real boolean too, but its truthiness still
        # decides whether the walk reaches the operand whose OWN value the
        # chain ends up returning: idealista.php_role's
        # `php_reinstall or not php_is_installed or php_new_version` with
        # php_is_installed = "False" (a genuine str, so truthy) has the
        # `not` operand False under `or`, and real labels the failure with
        # php_new_version's defining site - the third operand - not the
        # when: token (issue #1349). An operand that decides here has a
        # bool value of its own, so there is no variable value to
        # attribute.
        if (negated = operand.match(/\Anot\s+([A-Za-z_][A-Za-z0-9_]*)\z/))
          value = vars[negated[1]]? || (return nil)
          return nil if (!python_truthy_value?(value.raw)) == is_or
          next
        end
        # A bare variable, or a `NAME | d(...)` pass-through operand whose
        # own stored value is exactly what the chain returns: that value is
        # the one real labels, so report the NAME whose origin the caller
        # resolves.
        if (name = operand_variable(task, host, operand, context_for))
          value = vars[name]? || (return nil)
          return name if python_truthy_value?(value.raw) == is_or
          next
        end
        # Any other operand (a comparison, an `is` test, a filter call) has
        # no variable of its own to attribute: judge its truthiness exactly
        # as Jinja would and keep walking while it agrees with the operator.
        # When it DECIDES the chain its own value is the result - a fresh
        # value real labels with the clause token - and when it cannot be
        # judged at all, the caller's clause-token labeling stays in charge.
        truthy = chain_operand_truthy?(operand, vars)
        return nil if truthy.nil?
        # A parenthesized and/or operand returns its own deciding operand's
        # value when it decides the outer chain, so trace the lineage into
        # that variable rather than treating the sub-chain as a fresh
        # value: `(a or b) and c` over empty defaults returns b's value from
        # the inner `or` (issue #2998, steamulo.restic).
        if ConditionalEvaluator.split_boolean_chain(operand)
          return deciding_bare_operand(task, host, operand, context_for) if truthy == is_or
          next
        end
        return nil if truthy == is_or
      end
      # No operand decided the chain, so every operand's truthiness matched
      # the operator: Jinja keeps evaluating and the chain returns the LAST
      # operand's own value (`True and "x"` is "x"), which is exactly the
      # non-boolean result the strict check rejected.
      last = strip_chain_operand(operands.last)
      operand_variable(task, host, last, context_for) || deciding_bare_operand(task, host, last, context_for)
    end

    # The variable whose own stored value *operand* tests: a bare name, or
    # the `NAME | d(...)` spelling whose default filter passes a defined
    # value through untouched. nil for every other shape (a comparison, a
    # filter call, a literal).
    private def operand_variable(task : Task, host : Host, operand : String, context_for : Proc(Host, Hash(String, JSON::Any))) : String?
      return operand if operand.matches?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      default_pass_through_variable(task, host, operand, context_for)
    end

    # Python/Jinja truthiness of a chain operand that is neither a bare
    # variable nor a `default(...)` pass-through, judged by the same lenient
    # evaluator the condition itself went through. nil when the shape cannot
    # be evaluated, which keeps the caller's clause-token labeling rather
    # than guessing which operand decided.
    private def chain_operand_truthy?(operand : String, vars : Hash(String, JSON::Any)) : Bool?
      ConditionalEvaluator.evaluate(operand, vars, python_truthiness: true)
    rescue ex
      raise ex unless conditional_failure?(ex)
      nil
    end

    # Real Python/Jinja truthiness of a stored variable value: every
    # non-empty STRING is truthy, the literal text "False" included - a
    # block-tag `set_fact` template's rendered text stays a str in
    # ansible, and its bare truthiness is never a bool (issue #1349).
    private def python_truthy_value?(raw : JSON::Any::Type) : Bool
      case raw
      when Nil     then false
      when Bool    then raw
      when Int64   then raw != 0
      when Float64 then raw != 0.0
      else              !raw.empty?
      end
    end

    # Parenthesized operands are invisible to which variable decided an
    # and/or chain: real 2.19 still traces `(x is defined ) and (x)` to x's
    # own defining site (issue #390), so each operand loses balanced,
    # fully-enclosing outer parens one pair at a time before matching -
    # only when the first '(' matches the very last ')' (a split like
    # `(a) and (b)` keeps its parens and stays non-bare).
    private def strip_chain_operand(operand : String) : String
      s = operand.strip
      while s.size >= 2 && s[0] == '(' && s[-1] == ')'
        depth = 0
        quote : Char? = nil
        escaped = false
        enclosing = false
        s.each_char_with_index do |char, index|
          if quote
            if escaped
              escaped = false
            elsif char == '\\'
              escaped = true
            elsif char == quote
              quote = nil
            end
          else
            case char
            when '\'', '"'
              quote = char
            when '('
              depth += 1
            when ')'
              depth -= 1
              if depth == 0
                enclosing = index == s.size - 1
                break
              end
            end
          end
        end
        # An unterminated quote or unbalanced parens never enclose: the
        # depth walk above only proves enclosure when it closes exactly
        # at the last char with no quote left open.
        break unless enclosing && depth == 0 && quote.nil?
        s = s[1...s.size - 1].strip
      end
      s
    end

    # Locates `name`'s value position in the playbook file: the play
    # whose YAML mapping spans the task's own source line, then that
    # play's `vars:` entry for the name.
    private def bare_var_definition_pos(path : String, task : Task, name : String) : {Int32, Int32}?
      return nil unless task.source_line > 0
      # The play-range lookup below matches on the task's line within the
      # playbook file itself - an include/role-sourced task's line refers
      # to a different file, so its vars can't be located this way.
      return nil unless task.source_file.try { |file| File.expand_path(file) == File.expand_path(path) }
      map = cached_yaml_source_map(path)
      play_starts = map.plays
      play_idx = nil
      play_starts.each_with_index do |(idx, start_line), i|
        next unless start_line <= task.source_line
        next_line = i + 1 < play_starts.size ? play_starts[i + 1][1] : Int32::MAX
        play_idx = idx if task.source_line < next_line
      end
      return nil unless play_idx
      map.at?("#{play_idx}/vars/#{name}")
    end

    # The when: value token's own position in the task's source file -
    # the position real's data lineage reports for a RUNTIME-sourced
    # value (registered result, gathered fact; live-verified 2.19.11).
    # Same best-effort name-line location emit_when_error_chain uses.
    # changed_when:/failed_when: reuse this same locator (issue #262):
    # their strict non-boolean errors are lineage-labeled with the
    # clause's own value token too (jgkim.atom's
    # `failed_when: return_value.rc` -> tasks/main.yml:6:16).
    private def when_token_position(task : Task, key : String = "when", raw : String? = nil) : {String, Int32, Int32}?
      clause = raw || task.when_condition.to_s
      if inherited = block_inherited_clause_origin(task, key, clause)
        return inherited
      end
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]
      locate_conditional_origin(lines, name_idx, key, clause)
        .try { |(idx, col)| {File.expand_path(path), idx + 1, col} }
    end

    # Where the enclosing `block:`'s own clause `clause` sits, or nil when
    # this task inherited no such clause. Real evaluates a block's when: on
    # each of its children BEFORE the child's own clauses, so a failure
    # there belongs to the BLOCK's value token - which sits above the child
    # in the file, out of reach of a forward scan from the child's own name
    # line, so the child's own `when:` line was reported in its place
    # (issue #2275, usegalaxy_eu.htcondor's block `when: <registered
    # stdout>` in front of a child carrying its own conditional; the
    # compound-clause shape of issue #2198 needs the same position). The
    # block records each handed-down clause's own 1-based line and column,
    # already expanded to an absolute path.
    private def block_inherited_clause_origin(task : Task, key : String, clause : String) : {String, Int32, Int32}?
      return nil unless key == "when"
      task.block_inherited_when.try(&.origins).try(&.[clause]?)
    end

    # The recorded position of a `when:` clause *task* INHERITED rather than
    # wrote itself - from an import_tasks: line, an enclosing `block:`, or a
    # roles:/meta/main.yml entry's `when:` - or nil for a clause of its own.
    # Real labels such a clause at the site that WROTE it, while the task's
    # own file holds no such text, so every locator that falls back to
    # scanning that file pins whichever `when:` the task happens to have
    # (oatakan.rhn's imported children, issue #2236; azavea.scala's
    # dependency clause reported at azavea.java's own task when:, issue
    # 2399) or finds nothing at all.
    #
    # One chain for the rendering site evaluate_when pushes and for the
    # deprecation Origin; the failure chain's caused-by lookup asks the same
    # role_when_origin_for, so all three name the same line.
    private def inherited_clause_position(task : Task, clause : String) : {String, Int32, Int32}?
      task.imported_when_origins.try { |origins| origins[clause]? } ||
        role_when_origin_for(task, clause) ||
        block_inherited_clause_origin(task, "when", clause)
    end

    # The failing loop item's `<key>:` value token position in the task's
    # own literal inline loop: list - the position ansible 2.19's data
    # lineage reports for a `when: item.<key>` strict-conditional failure
    # (the tested value's defining site, live-verified vs 2.19.11: the
    # item's `when: sslpath | dirname == ''` VALUE start, e.g. 20:17).
    # Best-effort like the other locators: only a literal inline list
    # (loop_literal_kind set by the parser) with the item entries in
    # block form ("- " lines) can be located; a templated loop:, a flow
    # list or an inline-mapping item returns nil and the caller keeps
    # its fallback labeling rather than guessing. with_items: flattens
    # one level, so its index only aligns while no entry is itself a
    # list - the check below bails out of the flattened shapes instead
    # of mislabeling.
    private def loop_item_value_position(task : Task, key : String, item_index : Int32) : {String, Int32, Int32}?
      return nil unless (loop_items = task.loop_kw.items) && item_index >= 0 && item_index < loop_items.size
      literal_kind = task.loop_kw.literal_kind
      return nil unless literal_kind == "loop" || literal_kind == "with_items"
      if literal_kind == "with_items" && loop_items.any?(&.as_a?)
        return nil
      end
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      name_idx = origin_line[0]
      anchor = lines[name_idx]
      anchor_indent = anchor.size - anchor.lstrip.size
      task_key_indent = anchor.strip.starts_with?("- ") ? anchor_indent + 2 : anchor_indent
      loop_idx = nil
      ((name_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        break if stripped.starts_with?("- ") && (line.size - line.lstrip.size) <= task_key_indent - 2
        next unless stripped.starts_with?("#{literal_kind}:") &&
                    (line.size - line.lstrip.size) == task_key_indent
        loop_idx = idx
        break
      end
      return nil unless loop_idx
      loop_indent = lines[loop_idx].size - lines[loop_idx].lstrip.size
      item_indent = nil
      item_start = nil
      item_seen = 0
      ((loop_idx + 1)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        next if stripped.empty? || stripped.starts_with?('#')
        indent = line.size - line.lstrip.size
        break if indent <= loop_indent
        next unless stripped.starts_with?("- ")
        next if item_indent && indent != item_indent
        item_indent ||= indent
        if item_seen == item_index
          item_start = idx
          break
        end
        item_seen += 1
      end
      return nil unless item_start && (dash_indent = item_indent)
      # The item's mapping keys sit one level deeper than its dash (or on
      # the dash line itself for the first key); the item block ends at
      # the next entry's dash or any dedent below the dash indent.
      ((item_start)...lines.size).each do |idx|
        line = lines[idx]
        stripped = line.strip
        indent = line.size - line.lstrip.size
        if idx > item_start && !stripped.empty? && indent <= dash_indent
          break
        end
        next if stripped.empty? || stripped.starts_with?('#')
        content_start_col = if idx == item_start && stripped.starts_with?("- ")
                              dash = line.index!("- ")
                              value_column(line, dash + 2)
                            else
                              indent + 1
                            end
        content = if idx == item_start && stripped.starts_with?("- ")
                    stripped[2..].lstrip
                  else
                    stripped
                  end
        colon = content.index(':')
        next unless colon
        next unless content[0...colon].strip == key
        value_col = content_start_col - 1 + value_column(content, colon + 1)
        return {File.expand_path(path), idx + 1, value_col}
      end
      nil
    end

    # Split ansible-core 2.21's clause label ("A 'when' expression failed: ")
    # off a conditional failure's detail text. The wording-class matchers
    # below key on the bare detail and re-attach the label when printing, so
    # they all strip it through this one helper: the label set (when:/until:)
    # and its wording live in ConditionalEvaluator.conditional_clause_label.
    private def split_conditional_clause_label(text : String) : {String, String}
      [WHEN_EXPRESSION_FAILED_PREFIX, UNTIL_EXPRESSION_FAILED_PREFIX].each do |prefix|
        return {prefix, text[prefix.size..]} if text.starts_with?(prefix)
      end
      {"", text}
    end

    # Whether a WhenEvaluationError message is a conditional-EVALUATION
    # failure (the only shape ansible-core 2.19.11 decorates with
    # the two-level [ERROR] chain block and the "Task failed: "-prefixed
    # {"msg": ...} fatal JSON). Var-render failures ("Failed to render
    # task vars") keep their pre-existing display shape.
    private def conditional_evaluation_failure?(msg : String) : Bool
      conditional_evaluation_failure_inner?(conditional_failure_inner(msg))
    end

    # The bare detail of a conditional-failure message: the "Task failed: "
    # wrapper and the clause label are stripped here once for callers that
    # only have the raw message; callers that already split the label use
    # the inner-test helpers directly below.
    private def conditional_failure_inner(msg : String) : String
      inner = strip_task_failed_prefix(msg)
      split_conditional_clause_label(inner)[1]
    end

    private def conditional_evaluation_failure_inner?(inner : String) : Bool
      CONDITIONAL_EVALUATION_FAILURE_PREFIXES.any? { |prefix| inner.starts_with?(prefix) } ||
        TemplateSyntaxErrorText.prefixed?(inner)
    end

    # Real prints the ALLOW_BROKEN_CONDITIONALS hint after a conditional
    # failure's block for every wording class EXCEPT the compile/runtime
    # ones that end the block at the Origin (live-verified vs 2.19.11).
    # The suppressed set is DERIVED from the evaluation-failure prefixes
    # above (CONDITIONAL_HINT_SUPPRESSED_PREFIXES), so a new wording
    # class joins both lists by construction. *inner* is the bare detail
    # the callers already stripped the wrapper/label from.
    private def conditional_hint_suppressed?(inner : String) : Bool
      CONDITIONAL_HINT_SUPPRESSED_PREFIXES.any? { |prefix| inner.starts_with?(prefix) } ||
        TemplateSyntaxErrorText.prefixed?(inner)
    end

    # A source position in a playbook file: the path, its lines (already
    # read, for the block renderers), the 0-based line index and the
    # 1-based column.
    alias SourcePosition = NamedTuple(path: String, lines: Array(String), idx: Int32, col: Int32)

    # A failing conditional clause: the clause's own TEXT plus where its
    # value token sits (see conditional_cause_position).
    alias ConditionalCausePosition = NamedTuple(raw: String, path: String, lines: Array(String), idx: Int32, col: Int32)

    # The position real labels a task's own failures with: its `- name:`
    # key (Ansible's Origin points at the key, e.g. column 7 for
    # `    - name:`), or - for a nameless task - the module key line, the
    # same fallback emit_finalization_error_block uses. nil when the task
    # has no usable source file.
    private def task_origin_position(task : Task) : SourcePosition?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      {path: path, lines: lines, idx: origin_line[0], col: origin_line[1]}
    end

    # The clause real pins a failing conditional's Origin at: the clause
    # TEXT to match (a when: LIST fails strict per CLAUSE, and real labels
    # that failing clause's ITEM line - the " and "-joined when_condition
    # string matches no item in the folded-list scan, so the whole block
    # used to be dropped; issue #330, constrict0r.desktop) plus the file
    # line its VALUE token sits on. nil when there is no source position
    # for it (a role/include-sourced task whose clause lives elsewhere).
    private def conditional_cause_position(task : Task, clause_key : String, clause_raw : String?, task_pos : SourcePosition) : ConditionalCausePosition?
      # Same failing-clause labeling decorate_conditional_value_origin
      # already uses (#325); the until: caller's clause_raw and every other
      # shape stay as they were.
      raw = if clause_raw
              clause_raw
            elsif clause_key == "when" && task.when_condition_list &&
                  (failing = @last_failed_when_clause)
              failing
            else
              task.when_condition.to_s
            end
      # A merged import_tasks: when:'s failing clause can be one of the
      # IMPORT line's own items - ansible evaluates the import's clauses
      # first (they prefix the merged list), so its Origin belongs at that
      # clause's recorded position in the IMPORTING file (issue #328,
      # daixijun.mysql). The own-file locate below MUST be skipped then:
      # the inlined child commonly carries an identically-worded own when:,
      # whose line the scan would find and pin the Origin at the child's
      # file instead - a different file from real's output. The remembered
      # failing clause is the strict list item evaluate_when_items raised
      # on (import-inlined tasks always evaluate per-clause); a lookup miss
      # means the failing clause is the child's own, and the branches below
      # behave as before.
      imported_clause_origin = nil
      if clause_key == "when" && (clause = @last_failed_when_clause) &&
         (imported_map = task.imported_when_origins)
        imported_clause_origin = imported_map[clause]?
      end
      if imported_clause_origin && File.file?(imported_clause_origin[0])
        # The stored position is already 1-based (like
        # inherited_when_origin's); renderers re-add the 1 by using
        # idx + 1.
        {raw: raw, path: imported_clause_origin[0], lines: cached_file_lines(imported_clause_origin[0]),
         idx: imported_clause_origin[1] - 1, col: imported_clause_origin[2]}
      elsif (inherited_clause = block_inherited_clause_origin(task, clause_key, raw)) &&
            File.file?(inherited_clause[0])
        # An enclosing block:'s clause must win over the own-file scan: the
        # child's own when: line is the only one that scan can reach, and
        # real pins the failure at the block's token (see
        # block_inherited_clause_origin).
        {raw: raw, path: inherited_clause[0], lines: cached_file_lines(inherited_clause[0]),
         idx: inherited_clause[1] - 1, col: inherited_clause[2]}
      elsif (role_clause = role_when_origin_for(task, raw)) && File.file?(role_clause[0])
        # A roles:/meta/main.yml entry's `when:` (a dependency's own, or a
        # play's roles: entry) is merged onto every task the role expands to,
        # so the clause that failed is written THERE and the task's own file
        # holds no such text: real labels the failure at the declaring entry,
        # while the own-file scan below pins the task's unrelated own when:
        # instead (issue #2399: azavea.scala's dependency clause
        # `| version_compare(...)` reported at azavea.java's openjdk.yml
        # when: token). Same recorded position evaluate_when pushes as the
        # rendering site, so the chain agrees with the reads.
        {raw: raw, path: role_clause[0], lines: cached_file_lines(role_clause[0]),
         idx: role_clause[1] - 1, col: role_clause[2]}
      else
        key_line = locate_conditional_origin(task_pos[:lines], task_pos[:idx], clause_key, raw)
        # A statically-imported task's failing `when:` lives on the
        # IMPORTING file's import_tasks: line, not in the task's own file
        # (the parser ANDed it in), so the own-file scan finds nothing -
        # real still prints the block, with the Origin pinned at the import
        # line's when: VALUE token in the importing file (issue #252,
        # Jooho.okd_prerequisites: okd-host.yml's first task reports
        # tasks/main.yml's `when: node_type == 'okd-host'`).
        if key_line
          idx, col = key_line
          {raw: raw, path: task_pos[:path], lines: task_pos[:lines], idx: idx, col: col}
        elsif (inherited = task.inherited_when_origin) &&
              (cause_path = inherited[0]) && File.file?(cause_path)
          # The stored source-map position is already 1-based (unlike
          # locate_conditional_origin's 0-based line index).
          {raw: raw, path: cause_path, lines: cached_file_lines(cause_path), idx: inherited[1] - 1, col: inherited[2]}
        end
      end
    end

    # {path, lines, line index, column} of the `name: !unsafe` scalar a
    # whole-template clause reads by name, through filters, an inline if or
    # a variable that only forwards it. An operator builds a new string, which
    # keeps no origin.
    private def unsafe_declaration(path : String?, clause : String) : Tuple(String, Array(String), Int32, Int32)?
      return unless path && File.file?(path)
      lines = cached_file_lines(path)
      declarations = {} of String => {Int32, Int32, String}
      declaration_pattern = /\A(\s*([A-Za-z_]\w*):\s*)(\S.*?)\s*\z/
      lines.each_with_index do |line, idx|
        next unless match = line.match(declaration_pattern)
        name = match[2]
        next if declarations.has_key?(name)
        declarations[name] = {idx, match[1].size + 1, match[3]}
      end
      text = clause.strip
      clause_pattern = /\A\{\{\s*([A-Za-z_]\w*)\s*(?:(?:\||if\s)[^+~]*)?\}\}\z/
      UNSAFE_DECLARATION_MAX_DEPTH.times do
        match = text.match(clause_pattern)
        return unless match
        name = match[1]
        declaration = declarations[name]?
        return unless declaration
        index, column, value = declaration
        return {path, lines, index, column} if value.starts_with?("!unsafe")
        # Only a scalar wrapped in ONE matching quote pair loses its quotes;
        # stripping unconditionally eats the trailing quote of an expression
        # like `x == "y"` (the same one-pair invariant the conditional-origin
        # helpers keep).
        text = if value.size >= 2 && (value[0] == '"' || value[0] == '\'') && value[-1] == value[0]
                 value[1..-2]
               else
                 value
               end
      end
    end

    # The two-level [ERROR] chain Ansible prints on stdout BEFORE the fatal
    # line for a failing `when:` (live-captured 2.19.11):
    #
    #   [ERROR]: Task failed: <inner error>
    #
    #   Task failed.
    #   Origin: f.yml:4:7            <- the task's `name` key
    #
    #   <<< caused by >>>
    #
    #   <inner error>
    #   Origin: f.yml:7:13           <- the `when:` value token
    #
    # A non-boolean conditional result adds one help-text line after the
    # block (Ansible's ALLOW_BROKEN_CONDITIONALS hint). Best-effort origin:
    # the parser doesn't track per-task source positions, so the task is
    # located by its `- name:` line (same approach as
    # emit_finalization_error_block); when either origin can't be located
    # (role/include-sourced task, folded when: list), no block is printed.
    # clause_key/clause_raw name the conditional clause the chain's
    # caused-by Origin pins: the when: shape by default, and the until:
    # unknown-filter failure (issue #318) passes its own key/raw so the
    # Origin lands on the until: value token, the position real reports
    # for it there too.
    private def emit_when_error_chain(task : Task, msg : String, host : Host? = nil, clause_key : String = "when", clause_raw : String? = nil, loop_item : JSON::Any? = nil, loop_index : Int32? = nil, cause_text : String? = nil) : Nil
      msg = decorate_conditional_value_origin(task, msg, host, clause_key: clause_key, clause_raw: clause_raw, loop_item: loop_item, loop_index: loop_index)
      inner = strip_task_failed_prefix(msg)
      # 2.21's clause label ("A 'when' expression failed: " / "An 'until'
      # expression failed: ") prefixes every stanza of the block, but the
      # wording-class pattern matches below key on the bare detail - so
      # split the label off here and re-attach it when printing.
      clause_label, inner = split_conditional_clause_label(inner)
      return unless conditional_evaluation_failure_inner?(inner)
      return unless (task_pos = task_origin_position(task))
      path = task_pos[:path]
      lines = task_pos[:lines]
      name_idx = task_pos[:idx]
      name_col = task_pos[:col]

      return unless (cause = conditional_cause_position(task, clause_key, clause_raw, task_pos))
      raw = cause[:raw]
      cause_path = cause[:path]
      cause_lines = cause[:lines]
      key_idx = cause[:idx]
      key_col = cause[:col]

      # A failed variable RENDER pins this record at the failing value's own
      # declaration instead of the when: token: real reports the template
      # that died (`yapkg_names:` in vars/main.yml, issue #1822,
      # live-verified vs 2.21.6). The scan's exactly-one-match rule keeps the
      # clause token in charge whenever no single value explains the message.
      if inner.starts_with?("Error rendering template: ") &&
         (origin = value_failure_var_origin(task, inner["Error rendering template: ".size..],
           reachable_from: raw, host: host)).is_a?(FileVarOrigin) &&
         File.file?(origin.path)
        cause_path = origin.path
        cause_lines = cached_file_lines(origin.path)
        key_idx = origin.line - 1
        key_col = origin.column
      end

      # A refused string that came out of a `!unsafe` variable still carries
      # that value's own tag, so both records point at its declaration.
      if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE &&
         (declared = unsafe_declaration(task.source_file, raw))
        cause_path = declared[0]
        cause_lines = declared[1]
        key_idx = declared[2]
        key_col = declared[3]
      end

      # The THIRD chain record real 2.19.11 adds when the conditional's
      # missing reference was reached through a failing VAR VALUE (a
      # lazily-stored list's item, issue #218: `docker_users: ["{{
      # sudoer }}"]` under `when: docker_users`): the middle link shortens
      # to the bare "Error while evaluating conditional." and the bare
      # missing-name cause follows with its own Origin at the failing
      # value's defining site. A direct undefined reference in the when:
      # text itself has no failing value to point at - the two-record
      # block stays as it is.
      mid, cause_stanza = when_error_cause_stanza(task, host, inner, clause_label, cause_path, cause_lines, key_idx, key_col, raw, cause_text)

      text = String.build do |io|
        io << "[ERROR]: Task failed: " << clause_label << inner << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << (mid || (clause_label + inner)) << "\n"
        io << origin_context_block(cause_path, cause_lines, key_idx + 1, key_col)
        if cause_stanza
          io << "\n<<< caused by >>>\n\n"
          io << cause_stanza
          io << "\n"
        else
          io << "\n"
        end
        # Real prints the ALLOW_BROKEN_CONDITIONALS hint after the chain
        # for every conditional failure EXCEPT the compile/runtime
        # wording classes that don't get it (live-verified vs 2.19.11: an
        # undefined reference, a "Syntax error in expression:"
        # filter/test-name failure, and a filter/test plugin's runtime
        # failure (issue #247) all end the block at the Origin; the
        # non-bool "Conditional result" failure carries the hint).
        if inner.starts_with?(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE)
          io << ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP << "\n"
          io << "\n"
        elsif !conditional_hint_suppressed?(inner)
          io << "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option.\n"
          io << "\n"
        end
      end
      # Ansible's Display dedups by full formatted message; the Origin's
      # file:line makes the text task-unique, so a looped task's failing
      # items display the chain once.
      return unless @@when_error_chain_seen.add?(text)
      puts text
    end

    # emit_when_error_chain's cause-stanza branch (issue #3295):
    # extracted verbatim - the elsif ORDER is the behavior (plugin
    # cause_text, then the non-boolean/empty/type/trust shortening,
    # then the undefined-through-var-value record, then the two
    # dict-subscript miss shapes). Returns {mid, cause_stanza}.
    private def when_error_cause_stanza(task : Task, host : Host?, inner : String, clause_label : String, cause_path : String, cause_lines : Array(String), key_idx : Int32, key_col : Int32, raw : String, cause_text : String?) : {String?, String?}
      mid : String? = nil
      cause_stanza : String? = nil
      if cause_text
        # A filter/test PLUGIN's failure whose own error summary carries a
        # cause: 2.21 renders the plugin wrapper as the middle link and the
        # cause as its own record (live-verified vs 2.21.6 - the version
        # test's "Version comparison failed: ...").
        wrapper = inner.sub(/ failed: .*\z/m, " failed.")
        mid = "#{clause_label}#{wrapper}"
        # The cause record carries no Origin of its own (live-verified vs
        # 2.21.6: the block ends at the cause text, then a blank line).
        cause_stanza = cause_text + "\n"
      elsif !clause_label.empty? &&
            (inner.starts_with?("Conditional result (") ||
            inner.starts_with?(ConditionalEvaluator::EMPTY_CONDITIONAL_MESSAGE) ||
            inner.starts_with?(ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE) ||
            inner.starts_with?(ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE))
        # ansible-core 2.21 shortens the middle link of a NON-BOOLEAN
        # conditional failure to its bare clause label and adds the detail
        # as a third record pinned at the same clause token (live-verified
        # vs 2.21.6 for when:, until: and changed_when:/failed_when: alike;
        # 2.19 printed the detail in the middle link and no third record).
        # The empty-clause wording (`when: ''`) gets the same shape, with
        # the empty message as the third record (issue #2171), and so does
        # the by-TYPE refusal (`when: 0`, issue #2900):
        #
        #   <<< caused by >>>
        #   A 'when' expression failed.
        #   Origin: <clause value>
        #   <<< caused by >>>
        #   Conditional result (...) ... Conditionals must have a boolean result.
        #   Origin: <clause value>
        mid = "#{clause_label.rstrip(": ")}."
        cause_stanza = inner + "\n" + origin_context_block(cause_path, cause_lines, key_idx + 1, key_col)
      elsif (missing = ConditionalUndefinedCause.missing_name(inner, raw)) &&
            # Real 2.19 only adds the third record when the missing name was
            # reached THROUGH a var value; when the name appears as a whole
            # identifier directly in the when: text (nodejs_version_short's
            # `when: - nodejs_version == _nodejs_version_short`), ansible
            # fails on that direct reference and keeps the two-record block
            # (missing_name's own gate).
            (origin = conditional_undefined_cause_origin(task, missing, raw))
        # 2.21's clause label rides EVERY stanza of the block, the shortened
        # middle link included (ansible-core 2.21.6 prints "A 'when'
        # expression failed: Error while evaluating conditional." before the
        # bare cause; live-verified, issue #2350).
        mid = "#{clause_label}#{ConditionalUndefinedCause::BARE_MIDDLE}"
        cause_stanza = ConditionalUndefinedCause.record(missing) + "\n" +
                       origin_context_for_file(origin)
      elsif (m = inner.match(/\AError while evaluating conditional: ('#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object' has no attribute '')\z/)) &&
            (origin = value_failure_var_origin(task, m[1], reachable_from: raw, host: host))
        # Empty-key `groups[...]` miss inside a var the when: reads: the
        # same shortened middle link and var-definition cause (live-verified
        # 2.19.11, issue #319) - clause-labelled as above.
        mid = "#{clause_label}Error while evaluating conditional."
        cause_stanza = "#{m[1]}\n" +
                       origin_context_for_file(origin)
      elsif (m = inner.match(/\AError while evaluating conditional: (object of type '[^']+' has no attribute '[^']+')\z/)) &&
            (origin = value_failure_var_origin(task, m[1], reachable_from: raw, host: host))
        # A non-empty dict-subscript miss inside a var the when: reads gets
        # the SAME third record real 2.19.11 adds for the empty-key miss
        # above - live-verified 2.19.11 on a role default
        # `galera_mysql_first_node: "{{ groups[galera_cluster_nodes_group][0] }}"`
        # under `when: inventory_hostname == galera_mysql_first_node` with
        # no such group: the templar's dict-typed rewording ("object of
        # type 'dict' has no attribute '...'") still chains through the
        # defining var's value. Clause-labelled as above. The host's facts
        # are needed for the re-render when the defining value reads a fact
        # (issue #3023: a literal dict subscripted by
        # `ansible_facts.os_family` must still reproduce the miss).
        mid = "#{clause_label}Error while evaluating conditional."
        cause_stanza = "#{m[1]}\n" +
                       origin_context_for_file(origin)
      end
      {mid, cause_stanza}
    end

    # The whole-run abort a raising `when:` on a meta: task produces.
    # Ansible's strategy evaluates those conditions itself
    # (strategy/__init__.py's _execute_meta -> task._resolve_conditional),
    # outside the task executor's clause-labelled wrapper, so the
    # exception is not a task failure at all: it reaches the CLI as a
    # plain AnsibleError and takes the run down with one `[ERROR]:` line,
    # the failing clause's Origin block, and rc=1 - no "Task failed."
    # chain, no fatal: line, no PLAY RECAP, and no rescue under
    # ignore_errors: true (live-verified vs ansible-core 2.21.6 for a
    # task-level `when:`, a block-inherited one, a non-boolean `when:`
    # and `ignore_errors: true`, issue #1007). Returns the exception for
    # the caller to raise; the block is rendered here, where the task's
    # source position lives.
    private def meta_when_fatal(task : Task, host : Host, ex : WhenEvaluationError) : MetaWhenFatalError
      msg = decorate_conditional_value_origin(task, ex.message || "Error while evaluating conditional", host)
      # No clause label: real's label comes from the task executor's
      # wrapper, which a meta: task's condition never passes through - and
      # "Task failed: " is that wrapper's own result prefix.
      inner = strip_task_failed_prefix(msg)
      inner = split_conditional_clause_label(inner)[1]

      source_context = nil
      if (task_pos = task_origin_position(task)) &&
         (cause = conditional_cause_position(task, "when", nil, task_pos))
        source_context = ErrorBlock.origin_context(cause[:path], cause[:idx] + 1, cause[:col])
      end
      help_text = if inner == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
                    ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP
                  elsif conditional_hint_suppressed?(inner)
                    nil
                  else
                    "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."
                  end
      render = "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new(inner, source_context: source_context, help_text: help_text))
      MetaWhenFatalError.new(inner, render)
    end

    # The clause-labelled text ansible-core 2.21 puts in a failing
    # changed_when:/failed_when: result's own msg (live-captured vs
    # 2.21.6):
    #
    #   Task failed: Action failed: A 'changed_when' expression failed: <detail>
    #
    # and "<...> Module failed: <...>" when the module itself had already
    # failed (that case's registered msg keeps the MODULE's own text - only
    # this display text carries the clause).
    private def conditional_clause_failure_text(clause_key : String, segment : String, detail : String) : String
      "Task failed: #{segment} failed: #{ConditionalEvaluator.conditional_clause_label(clause_key)}: #{detail}"
    end

    # The matching [ERROR] block: "Task failed:" + the Action/Module
    # segment on one line, then the clause-labelled detail as the
    # caused-by stanza with the clause value's own Origin. The non-boolean
    # class ("Conditional result (...) ...") shortens the caused-by line to
    # its clause label and adds the detail as a third record - exactly the
    # shortening the when: chain applies (both live-verified vs 2.21.6).
    private def emit_conditional_clause_error_block(task : Task, clause_key : String, raw : String?, segment : String, detail : String) : Nil
      return unless text = conditional_clause_error_block_text(task, clause_key, raw, segment, detail)
      ErrorBlock.emit_rendered(text)
    end

    # Renders the clause block above WITHOUT printing it, so a batch member
    # whose changed_when:/failed_when: raises while the group is being
    # BUILT can defer the print to that member's own display (see
    # record_conditional_clause_failure's defer_block): every member is
    # prepared before any of the group's results display, and a member an
    # earlier member's failure halts the play before is never reached at
    # all - printing here put the chain ahead of the earlier member's own
    # result and invented one real never shows (jgkim.dotfiles, issue
    # 1764). Returns nil when the task's source can't be located - no
    # block either way, same as the inline path.
    private def conditional_clause_error_block_text(task : Task, clause_key : String, raw : String?, segment : String, detail : String) : String?
      path = task.source_file || @playbook_file
      return unless path && File.file?(path)

      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return unless origin_line
      name_idx, name_col = origin_line[0], origin_line[1]
      task_origin = ErrorBlock.origin_context(path, name_idx + 1, name_col)

      clause_origin = nil
      if (tok = when_token_position(task, clause_key, raw)) && File.file?(tok[0])
        clause_origin = ErrorBlock.origin_context(tok[0], tok[1], tok[2])
      end

      label = ConditionalEvaluator.conditional_clause_label(clause_key)
      trust_refusal = detail == ConditionalEvaluator::UNTRUSTED_EXPRESSION_MESSAGE
      short = detail.starts_with?("Conditional result (") || trust_refusal
      cause = ErrorBlock::Node.new(short ? "#{label}." : "#{label}: #{detail}", source_context: clause_origin)
      if trust_refusal
        # The trust refusal prints its own help paragraph instead of the
        # ALLOW_BROKEN_CONDITIONALS hint (live-verified vs 2.21.6,
        # issue #2949).
        cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(detail, source_context: clause_origin,
          help_text: ConditionalEvaluator::UNTRUSTED_EXPRESSION_HELP))
      elsif short
        # Real ends the non-boolean class with its ALLOW_BROKEN_CONDITIONALS
        # hint (live-verified vs 2.21.6, healthy and already-failed module
        # alike).
        cause.with_chain(ErrorBlock::DIRECT_CAUSE, true, ErrorBlock::Node.new(detail, source_context: clause_origin,
          help_text: "Broken conditionals can be temporarily allowed with the `ALLOW_BROKEN_CONDITIONALS` configuration option."))
      end
      mid = ErrorBlock::Node.new("#{segment} failed.")
      mid.with_chain(ErrorBlock::DIRECT_CAUSE, true, cause)
      "[ERROR]: " + ErrorBlock.format_event(ErrorBlock::Node.new("Task failed.", source_context: task_origin)
        .with_chain(ErrorBlock::DIRECT_CAUSE, true, mid))
    end

    # The task's source file, lines and Origin position, shared by the
    # loop/delegate error-chain emitters.
    private def task_chain_source(task : Task) : {String, Array(String), Int32, Int32}?
      path = task.source_file || @playbook_file
      return nil unless path && File.file?(path)
      lines = cached_file_lines(path)
      origin_line = task_origin_line(lines, task)
      return nil unless origin_line
      {path, lines, origin_line[0], origin_line[1]}
    end

    private def strip_task_failed_prefix(msg : String) : String
      msg.starts_with?("Task failed: ") ? msg["Task failed: ".size..] : msg
    end

    private def emit_loop_error_chain_text(path : String, lines : Array(String), name_idx : Int32,
                                           name_col : Int32, inner : String, cause_context : String?) : Nil
      text = String.build do |io|
        io << "[ERROR]: Task failed: " << inner << "\n"
        io << "\nTask failed.\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n<<< caused by >>>\n\n"
        io << inner << "\n"
        io << cause_context if cause_context
        io << "\n"
      end
      return unless @@error_chain_seen.add?(text)
      puts text
    end

    # The [ERROR] block for an empty delegate_to: - the message, the task
    # name's Origin excerpt, and nothing else. Ansible's own error for this
    # has no "Task failed." line and no "<<< caused by >>>" section, unlike
    # the templating chain above, and Display dedups identical blocks, so
    # the same dedup set as the loop-error chain is used.
    private def emit_empty_delegate_error_block(task : Task) : Nil
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      text = String.build do |io|
        io << "[ERROR]: Task failed: Empty hostname produced from delegate_to: \"" << task.delegate_to << "\"\n"
        io << origin_context_block(path, lines, name_idx + 1, name_col)
        io << "\n"
      end
      return unless @@error_chain_seen.add?(text)
      puts text
    end

    # The [ERROR]: chain block real 2.19.11 prints for a non-looped
    # delegate_to: templating failure (live-verified vs 2.19.11, issue
    # 661, wittdennis.kubernetes_node_uncordon): "Task failed." plus the
    # task name's Origin, then the raw inner message again with its
    # caused-by Origin at the defining var's value when the delegate_to:
    # template reaches a var whose own value fails (undefined name or
    # dict attribute miss, issue #3182), else the delegate_to: VALUE token
    # - real templates delegate_to: before when:, so the block appears
    # even behind `when: false`. The cause stanza pins the caret at the
    # value's first '{' (the quoted template's own opening brace, not the
    # quote). The caller marks the failed result
    # (_ansible_loop_error_emitted) so ResultDisplay does not print a
    # second, differently-shaped block, and the same dedup set as the
    # loop chain applies.
    private def emit_delegate_error_chain(task : Task, msg : String, host : Host? = nil) : Nil
      inner = strip_task_failed_prefix(msg)
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      cause_context = nil
      # When the failure is a plain "'<name>' is undefined" and the
      # delegate_to: template reaches a var whose own value references
      # that name, real ansible points the cause at that DEFINING var's
      # value (the line where the var is defined, caret at the value's
      # opening quote), not at the delegate_to: token (live-verified vs
      # 2.19.x, issue #609) - the same chain resolution the loop error
      # path uses. A bare `delegate_to: "{{ undefined_var }}"` has no
      # defining var to find, so the cause stays on the delegate_to:
      # value token itself, as for every other inner message.
      if m = inner.to_s.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
        if origin = undef_chain_var_origin(task, m[1], reachable_from: task.delegate_to.to_s, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task.delegate_to && (pos = locate_delegate_to_line(lines, name_idx, task.delegate_to.to_s))
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.matches?(/\A(object of type '[^']+'|'#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)} object') has no attribute .+\z/) &&
            (origin = value_failure_var_origin(task, inner.to_s, reachable_from: task.delegate_to.to_s, first_leaf: true, host: host))
        cause_context = origin_context_for_file(origin)
      elsif task.delegate_to && (pos = locate_delegate_to_line(lines, name_idx, task.delegate_to.to_s))
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      end

      emit_loop_error_chain_text(path, lines, name_idx, name_col, inner, cause_context)
    end

    # The delegate_to: value's own YAML origin, reusing
    # locate_conditional_origin's next-task-bounded scan for the keyword
    # line. The caret stays on the value token itself - the opening quote
    # of a quoted template - which is where real 2.19.11 points it
    # (live-verified vs 2.19.11, issue #661, delegate_to: "{{ ... }}").
    private def locate_delegate_to_line(lines : Array(String), name_idx : Int32, raw : String) : {Int32, Int32}?
      locate_conditional_origin(lines, name_idx, "delegate_to", raw)
    end

    # A literal `with_items:`/`loop:` list has no loop-source template to
    # seed undef_chain_var_origin's reachability scan from - but ansible
    # still templates the items in document order and stops at the FIRST
    # failing one, and that item's caused-by Origin is the defining value
    # of the var it references (live-verified vs 2.19.11, issue #592,
    # opencore.keystores). Seeding the scan with each template-bearing
    # item's own text makes the first non-nil origin the first failing
    # item's defining var; items without `{{` (plain literals) and items
    # that never reach the missing name yield nil and fall through to the
    # failing-element behaviour.
    # HOST: the failing task's host, threaded into the scan's merged vars.
    # Real resolves the defining value in the SAME context the task ran
    # (facts included), so a defining var whose nested template reads a
    # FACT - ansibleguy.infra_mariadb's
    # `StandardOutput: "{{ 'syslog' if ansible_distribution_version == '10' else 'journal' }}"`
    # under `MARIADB_CONFIG: "{{ default_mariadb | combine(mariadb) }}"`,
    # issue #421 - must not fail the probe render on the FACT name instead
    # of `mariadb`: the message-equality gate would then reject the true
    # defining site and mis-pin the cause stanza at the loop item.
    private def literal_loop_item_origin_via(task : Task, &find : String -> FileVarOrigin?) : FileVarOrigin?
      return nil unless task.loop_kw.literal_kind
      items = task.loop_kw.items || return nil
      items.each do |item|
        next unless (text = item.as_s?) && text.includes?("{{")
        if origin = find.call(text)
          return origin
        end
      end
      nil
    end

    private def literal_loop_item_origin(task : Task, missing : String, host : Host? = nil) : FileVarOrigin?
      literal_loop_item_origin_via(task) do |text|
        undef_chain_var_origin(task, missing, reachable_from: text, host: host)
      end
    end

    # The same per-item scan for a NON-undefined failure message (an
    # attribute miss): a literal with_items/loop entry that READS a
    # variable whose own definition carries the miss points real's cause
    # stanza at that definition's value token, exactly as a templated
    # loop source does (issue #1846: hostname.yml's
    # `- "{{ freeIPA_server_ip_address }}"` over a role default reading
    # `hostvars[inventory_hostname]['ansible_enp0s8']`).
    private def literal_loop_item_value_failure_origin(task : Task, message : String, host : Host? = nil) : FileVarOrigin?
      literal_loop_item_origin_via(task) do |text|
        value_failure_var_origin(task, message, reachable_from: text, host: host)
      end
    end

    # The `[ERROR]:` chain block real 2.19.11 prints on stdout for a
    # loop-source / loop-item templating failure (live-captured):
    #
    #   [ERROR]: Task failed: 'nosuch' is undefined
    #
    #   Task failed.
    #   Origin: <the task's name key>
    #
    #   <<< caused by >>>
    #
    #   'nosuch' is undefined
    #   Origin: <the defining site of the value that referenced it>
    #
    # The cause's Origin comes from the same value-failure scan the
    # arg-finalization chain uses (undef_chain_var_origin); when no unique
    # defining var qualifies, the cause stanza prints without an Origin
    # rather than a mislabeled one. The caller marks the failed result
    # (_ansible_loop_error_emitted) so ResultDisplay does not print a
    # second, differently-shaped block for the same failure.
    private def emit_loop_error_chain(task : Task, msg : String, host : Host? = nil, cause_origin : String? = nil,
                                      failing_item_index : Int32? = nil) : Nil
      inner = strip_task_failed_prefix(msg)
      source = task_chain_source(task) || return
      path, lines, name_idx, name_col = source

      cause_context = nil
      if m = inner.to_s.match(/\A'([A-Za-z_][A-Za-z0-9_]*)' is undefined\z/)
        # The loop source's raw text seeds the reachability scan and
        # first_leaf picks the first failing leaf: real templates the loop
        # source itself in document order and stops at its first failing
        # leaf, so when that source reaches a dict-of-lists var while an
        # unrelated var also references the same undefined name, the
        # caused-by Origin is that first leaf's position - not the first
        # textually-matching var elsewhere in the file (issue #359,
        # Rheinwerk.update_sshd_config).
        # A literal item list has no loop_template to seed from, so the
        # all-layers scan below sees every var that references the name
        # and stays ambiguous; the first failing item's chain decides it.
        # A lookup('template') miss already knows its own file, which
        # overrides every playbook-var heuristic here.
        if cause_origin
          cause_context = cause_origin
        elsif origin = literal_loop_item_origin(task, m[1], host)
          cause_context = origin_context_for_file(origin)
        elsif origin = undef_chain_var_origin(task, m[1], reachable_from: task.loop_kw.template, first_leaf: !task.loop_kw.template.nil?, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task_has_loop_source?(task) && (pos = locate_loop_source_line(lines, task, missing: m[1]))
          # An UNDEFINED loop source (`loop: "{{ wordpress_sites }}"`) has
          # no defining var for undef_chain_var_origin to find - but real
          # still pins the cause stanza's Origin at the loop keyword's
          # VALUE token, the reference site itself (live-verified vs
          # 2.19.11: `loop: "{{ wordpress_sites }}"` reports the loop
          # line/column with the usual excerpt+caret, issue #12,
          # armov.zabbix_agent2_lit_trellis_custom). Without this the
          # caused-by stanza printed with no Origin block at all. The
          # undefined name goes along so a literal list's Origin lands on
          # the failing ELEMENT rather than the first one (issue #228).
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object'") &&
            task_has_loop_source?(task) &&
            (origin = value_failure_var_origin(task, inner.to_s))
        # An empty-string subscript key fails inside the loop source's
        # variable (`zk_hosts_list: '{{ groups[zk_inventory_group] ... }}'`
        # consumed by `loop: '{{ zk_hosts_list }}'`); real 2.19.11 points
        # the cause stanza at that variable's defining value, not at the
        # loop keyword (live-verified, issue #319).
        cause_context = origin_context_for_file(origin)
      elsif inner.to_s.starts_with?("'#{Krikri::LAZY_TEMPLATE_DICT_TYPE} object' has no attribute") &&
            task_has_loop_source?(task) &&
            (pos = locate_loop_source_line(lines, task))
        # An empty-string subscript key evaluated DIRECTLY inside the loop
        # source (`with_items: "{{ groups[tinc_boot_entry_group] }}"` with
        # the group-name var defaulting to '' - reddec.tinc_boot, issue
        # 808) has no defining var for value_failure_var_origin to find,
        # so the #319 branch above declines; real 2.19.11 then pins the
        # cause stanza at the loop keyword's VALUE token like any other
        # unresolvable loop source (live-verified vs 2.19.11).
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      elsif inner.to_s.matches?(/\Aobject of type '[^']+' has no attribute .+\z/) &&
            task_has_loop_source?(task)
        # When the loop source reads a variable whose OWN value reproduces
        # the miss (`ssh_known_hosts: "{{ groups['servers'] }}"` in
        # defaults/main.yml, consumed by a `with_items: "{{ var }}"`), real
        # pins the cause at that definition's value token - the same chain
        # resolution the template action's attribute-miss uses (issue
        # 1824, jedimt.ssh). The loop keyword's VALUE token stays the
        # fallback for a source that carries the miss itself (`loop:
        # "{{ sensu_backend.namespaces }}"` over a dict-literal var, issue
        if origin = value_failure_var_origin(task, inner.to_s, reachable_from: task.loop_kw.template, first_leaf: !task.loop_kw.template.nil?, host: host)
          cause_context = origin_context_for_file(origin)
        elsif task.loop_kw.template.nil? &&
              (origin = literal_loop_item_value_failure_origin(task, inner.to_s, host))
          # A literal item list has no loop_template to seed the scan from,
          # so each entry's own text supplies the reachability seed in turn
          # (issue #1846). A source that carries the miss itself
          # (`loop: "{{ d.ns }}"` over a dict literal, issue #239) still
          # lands on the loop keyword's token below.
          cause_context = origin_context_for_file(origin)
        elsif (pos = locate_loop_source_line(lines, task, element_index: failing_item_index)) ||
              (pos = locate_loop_source_line(lines, task))
          # A literal item list whose element's OWN template carries the
          # miss (`- "{{ etcd_config['data-dir'] }}"` over a `{}` default) has
          # no defining var to name, so real pins the cause stanza at that
          # element's value token - the position of the Templar call that
          # raised (igor_nikiforov.etcd, issue #2001).
          cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
        end
      elsif inner.to_s.matches?(/\A(#{Regex.escape(Krikri::LAZY_TEMPLATE_DICT_TYPE)}|#{Regex.escape(Krikri::LAZY_TEMPLATE_LIST_TYPE)}) object has no element .+\z/) &&
            task_has_loop_source?(task) &&
            (pos = locate_loop_source_line(lines, task))
        # A loop source that IS defined but has the wrong shape (`loop:
        # "{{ sensu_backend.namespaces }}"` with sensu_backend a dict)
        # gets the same loop-VALUE-token Origin on its cause stanza as
        # the undefined case above - live-verified vs 2.19.11, issue
        # 239. No `missing:` name: there is no undefined variable for
        # the element-narrowing to key on.
        cause_context = origin_context_block(path, lines, pos[0] + 1, pos[1])
      end

      emit_loop_error_chain_text(path, lines, name_idx, name_col, inner, cause_context)
    end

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
              resolved_key, resolved_value = substitute_environment_entry(key, value, substitutor, origins.try(&.[key]?))
              merged[resolved_key] = resolved_value
            end
          elsif resolved = substitute_environment_raw(layer, substitutor, task)
            merged.merge!(resolved)
          end
        end

        if env = task.environment
          env.each do |key, value|
            resolved_key, resolved_value = substitute_environment_entry(
              key, value, substitutor, {task.source_file, task.source_line})
            merged[resolved_key] = resolved_value
          end
        elsif raw = task.environment_raw
          merged.merge!(substitute_environment_raw(raw, substitutor, task) || Hash(String, String).new)
        end
        merged
      rescue e : UndefinedVariableError
        # ansible-core 2.19 prefixes the fatal msg with "Task failed: "
        # (live-captured), the same wrapping the name:/become: keyword
        # failures above use - finalize_args_failure_message passes an
        # already-prefixed message through unchanged.
        raise TaskKeywordError.new("environment", e.message, blamed_name: e.blamed_name)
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
      repr = ResultDisplay.python_repr(JSON::Any.new(layers))
      ResultDisplay.emit_display_warning("could not parse environment value, skipping: #{repr}")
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
