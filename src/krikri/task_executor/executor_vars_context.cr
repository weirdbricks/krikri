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
      "The lookup plugin ",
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
        load_vars_files(host, task).each { |key, value| vars_context[key] = value }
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

      # Role vars sit above play/host vars, and registered vars are
      # applied later at their real nonpersistent/set_fact tier.
      apply_registered_and_role_vars(task, host, vars_context)

      apply_base_b_and_include_params(task, host, vars_context)

      # Magic vars are applied here so task vars/connection keywords can
      # reference them, then re-applied after extra vars so magic keeps
      # its real rank above -e (see #apply_connection_user_and_extra_vars).
      apply_host_magic_vars(vars_context, task, host)

      apply_literal_delegate_vars(task, host, vars_context, include_legacy_ssh_aliases)

      registered = publish_and_render_task_vars(task, host, vars_context, loop_lenient_vars)

      apply_connection_user_and_extra_vars(task, host, vars_context, include_legacy_ssh_aliases)

      apply_host_magic_vars(vars_context, task, host)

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
      # (see test/integration/role_scope_test.cr, which encodes every case), and the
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

      # Role params (roles: entry top-level params and meta dependency
      # params) sit above register/set_fact/include_vars/task vars and
      # below include params/extra vars/magic.
      task.role_params.try(&.each { |key, value| vars_context[key] = value })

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
    private def apply_connection_user_and_extra_vars(task : Task, host : Host, vars_context : Hash(String, JSON::Any), include_legacy_ssh_aliases : Bool) : Nil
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
      if connection = connection_keyword(task, host, vars_context)
        vars_context["ansible_connection"] = JSON::Any.new(connection)
      end

      # -e/--extra-vars outranks every other variable scope (magic vars
      # are re-applied by the caller after this, matching real's magic
      # merge sitting above extra vars).
      @extra_vars.each { |key, value| vars_context[key] = value }

      # remote_user: fills ansible_user only when no variable layer
      # already names a user - real variables win over the keyword
      # (including the legacy ansible_ssh_user spelling). The alias
      # synthesis later copies the winner to the other spelling.
      if user = task.remote_user || @remote_user
        unless vars_context.has_key?("ansible_user") || vars_context.has_key?("ansible_ssh_user")
          vars_context["ansible_user"] = JSON::Any.new(user)
        end
      end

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

    # The connection: a task asks for, or its enclosing block or play, or nil
    # when none does. An ansible_connection variable outranks all of them. A
    # value that renders to omit falls back to the inherited one as written:
    # real never templates that, so a template there names no plugin.
    private def connection_keyword(task : Task, host : Host, vars_context : Hash(String, JSON::Any)) : String?
      return nil if var_layer_defines?(task, host, "ansible_connection")
      own = task.connection
      return own if own && !omitted_keyword?(own, vars_context)
      return nil unless inherited = task.block_connection || @connection
      return inherited unless template_marker?(inherited) && (own || omitted_keyword?(inherited, vars_context))
      "{% raw %}#{inherited}{% endraw %}"
    end

    private def omitted_keyword?(text : String, vars_context : Hash(String, JSON::Any)) : Bool
      return false unless text.includes?("omit") && template_marker?(text)
      VarSubstitutor.new(vars: vars_context).substitute(text) == Krikri::OMIT_SENTINEL
    rescue
      # The keyword's own post-validation reports what failed here.
      false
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
        load_vars_files(host, task).each { |key, value| vars_context[key] = value }
      end
    end

    # build_vars_context's registered + role-vars + task.vars tiers
    # (issue #3295): formerly inline between the role-defaults tiers
    # and the base_context_b_for seeding; extracted verbatim with its
    # precedence order unchanged.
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
  end
end

require "./vars_context/keyword_resolvers"
require "./error_text/source_positions"
require "./error_text/var_origins"
require "./vars_context/magic_vars"
require "./vars_context/connection_vars"
require "./vars_context/host_views"
require "./vars_context/task_var_rendering"
require "./vars_context/loop_sources"
require "./vars_context/task_errors"
require "./vars_context/become_keywords"
require "./vars_context/no_log_keywords"
require "./vars_context/native_typing"
require "./vars_context/param_substitution"
require "./error_text/keyword_failures"
require "./error_text/finalization_errors"
require "./error_text/value_failure_origins"
require "./error_text/storage_warnings"
require "./error_text/conditional_deprecations"
require "./error_text/conditional_origins"
require "./error_text/conditional_error_chain"
require "./error_text/loop_error_chain"
require "./vars_context/environment_substitution"
